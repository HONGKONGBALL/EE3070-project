import AVFoundation
import Foundation
import Speech

extension AppLanguage {
    func onDeviceRecognizer() -> SFSpeechRecognizer? {
        let locales = self == .english
            ? ["en-US", "en-GB", "en-HK", "en-AU", "en-IN", "en-SG", "en-CA"]
            : ["zh-CN"]
        return locales.lazy.compactMap { SFSpeechRecognizer(locale: Locale(identifier: $0)) }
            .first { $0.supportsOnDeviceRecognition }
    }
}

/// The audio thread appends to whichever recognition request is current.
private final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func set(_ value: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        request = value
        lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let current = request
        lock.unlock()
        current?.append(buffer)
    }
}

/// Keeps the microphone open and hands over each thing said once the speaker pauses.
///
/// Recognition runs on the phone itself: nothing that is heard leaves it. The microphone has to be
/// opened while the app is on screen; after that it keeps running in the background and with the
/// screen locked (the "audio" background mode).
@MainActor
final class VoiceListener {
    /// Silence after which what was heard counts as said.
    static let pause: TimeInterval = 1.0

    var onPartial: ((String) -> Void)?
    var onUtterance: ((String) -> Void)?
    var onProblem: ((String) -> Void)?
    private(set) var running = false

    private let box = RequestBox()
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var language = AppLanguage.current
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var taskID = UUID()
    private var transcript = ""
    private var changedAt = Date()
    private var startedAt = Date()
    private var muted = false
    private var failures = 0
    private var ticker: Task<Void, Never>?
    private var reopening: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    /// Asks for the two permissions and opens the microphone. Returns what is wrong, or nil.
    func start() async -> String? {
        guard !running else { return nil }
        let language = AppLanguage.current
        guard let recognizer = language.onDeviceRecognizer() else {
            return L("请在设置中开启中文听写后重试", "Check English dictation in Settings, then try listening again.")
        }
        self.language = language
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speech == .authorized else { return L("请在系统设置中允许语音识别", "Allow speech recognition for this app in Settings") }
        let microphone = await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
        guard microphone else { return L("请在系统设置中允许麦克风", "Allow the microphone for this app in Settings") }
        guard !running else { return nil }
        self.recognizer = recognizer
        do { try openMicrophone() } catch { return L("麦克风打不开，请回到 App 再试", "The microphone could not be opened. Return to the app and try again") }
        running = true
        watch()
        beginTask()
        return nil
    }

    func stop() {
        running = false
        ticker?.cancel()
        ticker = nil
        reopening?.cancel()
        reopening = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        endTask()
        closeMicrophone()
        recognizer = nil
        muted = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// While the phone itself speaks, so that it does not hear its own voice.
    func mute() {
        guard !muted else { return }
        muted = true
        endTask()
    }

    func unmute() {
        guard muted else { return }
        muted = false
        if running { beginTask() }
    }

    private func openMicrophone() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP])
        try session.setActive(true)
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "VoiceListener", code: 1)
        }
        let box = self.box
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in box.append(buffer) }
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    private func closeMicrophone() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    /// Headphones plugged in or taken out, a call, Siri: the microphone has to be opened afresh.
    private func watch() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [.AVAudioEngineConfigurationChange,
                                          AVAudioSession.interruptionNotification,
                                          AVAudioSession.mediaServicesWereResetNotification]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                    == AVAudioSession.InterruptionType.began.rawValue
                Task { @MainActor [weak self] in
                    if !began { self?.reopen() }
                }
            }
        }
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                self?.tick()
            }
        }
    }

    private func reopen() {
        guard running, reopening == nil else { return }
        reopening = Task { @MainActor [weak self] in
            defer { self?.reopening = nil }
            for attempt in 0..<8 {
                try? await Task.sleep(for: .milliseconds(attempt == 0 ? 500 : 2_000))
                guard let self, self.running, !Task.isCancelled else { return }
                self.endTask()
                self.closeMicrophone()
                do {
                    try self.openMicrophone()
                    if !self.muted { self.beginTask() }
                    return
                } catch {
                    continue
                }
            }
            self?.onProblem?(L("麦克风被占用，请回到 App 重新开启", "The microphone is in use. Return to the app and turn listening on again"))
        }
    }

    private func beginTask() {
        guard running, !muted, let recognizer, engine != nil, recognizer.isAvailable else { return }
        endTask()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.contextualStrings = WakePhrase.hints(language)
        request.addsPunctuation = false
        let id = UUID()
        taskID = id
        transcript = ""
        startedAt = Date()
        self.request = request
        box.set(request)
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let ended = result?.isFinal == true || error != nil
            Task { @MainActor [weak self] in self?.received(text, ended: ended, id: id) }
        }
    }

    private func endTask() {
        box.set(nil)
        taskID = UUID()
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        transcript = ""
    }

    private func received(_ text: String?, ended: Bool, id: UUID) {
        guard id == taskID else { return }
        if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text != transcript {
            transcript = text
            changedAt = Date()
            failures = 0
            onPartial?(text)
        }
        if ended { finish() }
    }

    private func tick() {
        guard running, !muted else { return }
        if task == nil {
            // The recognizer was not ready, or the last task failed: try again.
            if Date().timeIntervalSince(startedAt) > min(3, 0.3 * Double(failures + 1)) { beginTask() }
        } else if !transcript.isEmpty {
            if Date().timeIntervalSince(changedAt) >= Self.pause { finish() }
        } else if Date().timeIntervalSince(startedAt) > 40 {
            beginTask()  // a fresh task now and then keeps a long silence from going stale
        }
    }

    private func finish() {
        let said = transcript
        endTask()
        startedAt = Date()
        if said.isEmpty {
            failures += 1
        } else {
            onUtterance?(said)
        }
        // onUtterance may have muted the listener to answer.
        if running, !muted, !said.isEmpty { beginTask() }
    }
}
