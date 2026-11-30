import AVFoundation
import Combine
import CoreLocation
import Foundation
import MapKit
import UIKit

/// What the hands-free guidance heard, said and did, one JSON object per line.
@MainActor
final class VoiceLog {
    let url: URL
    private let stamp = ISO8601DateFormatter()

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        url = documents.appendingPathComponent("voice-navigation.jsonl")
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        if size > 4 * 1024 * 1024 { try? FileManager.default.removeItem(at: url) }
    }

    func write(_ event: String, _ fields: [String: Any] = [:]) {
        var entry = fields
        entry["t"] = stamp.string(from: Date())
        entry["e"] = event
        guard var line = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return }
        line.append(0x0a)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: url, options: .atomic)
        }
    }
}

/// Walking guidance on the phone alone, started by voice: "嘿，阿帕次，我想去最近的地铁站".
///
/// The phone listens for the wake phrase, finds the place and the walking route with Apple Maps,
/// and speaks each turn as the user walks. Nothing here depends on the cane.
@MainActor
final class VoiceNavigator: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate,
                            @preconcurrency AVSpeechSynthesizerDelegate {
    @Published private(set) var enabled = false
    @Published private(set) var listening = false
    @Published private(set) var navigating = false
    @Published private(set) var status = L("未开启", "Off")
    @Published private(set) var heard = ""
    @Published private(set) var instruction = ""
    @Published private(set) var progress = ""

    private enum Expect: String { case wake, request, choice }
    private static let storedKey = "voiceNavigationEnabled"
    private static var listeningStatus: String {
        L("在听。请说「嘿，阿帕次」加上要去的地方", "Listening. Say \"Hey APT\" and where you want to go")
    }

    private let listener = VoiceListener()
    private let speaker = AVSpeechSynthesizer()
    private let log = VoiceLog()
    private lazy var manager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
        return manager
    }()
    private var locating = false
    private var fix: CLLocation?
    private var expect = Expect.wake
    private var expectUntil = Date.distantPast
    private var afterSpeech: Expect?
    private var speaking = 0
    private var spokeSinceWake = false
    private var acknowledge: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private var generation = 0
    private var candidates: [PortablePlace] = []
    private var chosen = 0
    private var destination: PortablePlace?
    private var guide: WalkGuide?
    /// True when the map's coordinates are in the mainland frame, about 500 m from satellite ones.
    private var shifted = false
    private var replanning = false
    private var lastGuidance = ""
    private var fixes = 0
    private var opening = false
    private var watchdog: Task<Void, Never>?

    override init() {
        super.init()
        speaker.delegate = self
        listener.onPartial = { [weak self] text in
            self?.heard = text
            self?.spokeSinceWake = true
        }
        listener.onUtterance = { [weak self] in self?.received($0) }
        listener.onProblem = { [weak self] problem in
            self?.listening = false
            self?.status = problem
            self?.log.write("listener_problem", ["text": problem])
        }
    }

    /// Turns listening back on when the app opens, if the user had it on.
    func resume() {
        if UserDefaults.standard.bool(forKey: Self.storedKey) { enable() }
        #if DEBUG
        watchInbox()
        #endif
    }

    #if DEBUG
    /// Test hook of development builds, for the simulator: each line written to
    /// Documents/voice-say.txt is taken as typed, or as heard by the microphone after "hear:".
    private func watchInbox() {
        let inbox = log.url.deletingLastPathComponent().appendingPathComponent("voice-say.txt")
        Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                guard let text = try? String(contentsOf: inbox, encoding: .utf8) else { continue }
                try? FileManager.default.removeItem(at: inbox)
                for line in text.split(separator: "\n").map(String.init) {
                    if line.hasPrefix("hear:") {
                        if !self.enabled { self.enable() }
                        self.received(String(line.dropFirst(5)))
                    } else {
                        self.submit(line)
                    }
                }
            }
        }
    }
    #endif

    func enable() {
        guard !enabled else { return }
        enabled = true
        UserDefaults.standard.set(true, forKey: Self.storedKey)
        status = L("正在准备", "Getting ready")
        startLocation()
        openListener()
        watchdog?.cancel()
        watchdog = Task { @MainActor [weak self] in
            // If the synthesizer never reports the end of a sentence, the microphone would stay shut.
            var stuck = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                stuck = self.speaking > 0 && !self.speaker.isSpeaking ? stuck + 1 : 0
                if stuck >= 3 {
                    stuck = 0
                    self.speaking = 1
                    self.spoken()
                }
            }
        }
    }

    /// The microphone can only be opened while the app is on screen: try again when it comes back.
    func foregrounded() {
        if enabled, !listening { openListener() }
    }

    private func openListener() {
        guard !opening else { return }
        opening = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.opening = false }
            let problem = await self.listener.start()
            guard self.enabled else {
                self.listener.stop()
                return
            }
            self.listening = problem == nil
            if let problem {
                self.status = L("\(problem)。可以用下面的文字输入。", "\(problem). You can type below instead.")
                // Without the microphone the phone can still speak, also in the background.
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers])
                try? session.setActive(true)
            } else if !self.navigating {
                self.status = Self.listeningStatus
            }
            self.log.write("enabled", ["listening": self.listening, "problem": problem ?? ""])
        }
    }

    func disable() {
        guard enabled else { return }
        UserDefaults.standard.set(false, forKey: Self.storedKey)
        endGuidance()
        acknowledge?.cancel()
        watchdog?.cancel()
        watchdog = nil
        _ = speaker.stopSpeaking(at: .immediate)
        speaking = 0
        afterSpeech = nil
        expect = .wake
        listener.stop()
        if locating {
            manager.stopUpdatingLocation()
            manager.allowsBackgroundLocationUpdates = false
            locating = false
        }
        enabled = false
        listening = false
        heard = ""
        status = L("未开启", "Off")
        log.write("disabled")
    }

    /// A request that was typed instead of spoken. No wake phrase is needed.
    func submit(_ typed: String) {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if !enabled { enable() }
        heard = text
        log.write("typed", ["text": text])
        let rest = WakePhrase.request(in: text) ?? text
        if expect != .wake, Date() > expectUntil { expect = .wake }
        handle(rest.isEmpty ? text : rest)
    }

    #if DEBUG
    /// Test hook of development builds: ee3070-cane://voice?say=去最近的地铁站 or ?enable=0.
    func open(_ url: URL) {
        guard url.scheme == "ee3070-cane", url.host == "voice",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return }
        for item in items {
            switch (item.name, item.value) {
            case ("enable", "1"): enable()
            case ("enable", "0"): disable()
            case ("say", let text?): submit(text)
            case ("hear", let text?): received(text)
            default: break
            }
        }
    }
    #endif

    // MARK: Listening

    private func received(_ text: String) {
        heard = text
        if expect != .wake, Date() > expectUntil { expect = .wake }
        // Speech that is not for the phone is not kept: only its first syllables, which show how
        // the recognizer wrote a wake phrase it missed.
        let meant = expect != .wake || WakePhrase.request(in: text) != nil
        log.write("heard", ["text": meant ? text : String(text.prefix(10)), "expect": expect.rawValue])
        switch expect {
        case .wake:
            guard let rest = WakePhrase.request(in: text) else { return }
            log.write("wake", ["rest": rest])
            if rest.isEmpty { awaitRequest() } else { handle(rest) }
        case .request, .choice:
            // The phrase may be said again in front of the answer.
            let rest = WakePhrase.request(in: text) ?? text
            if rest.isEmpty {
                expectUntil = Date().addingTimeInterval(8)
            } else {
                handle(rest)
            }
        }
    }

    /// The phrase alone was said. The request follows; "我在" is only spoken when the user waits
    /// for it, since speaking would cover the start of a request that is already being said.
    private func awaitRequest() {
        expect = .request
        expectUntil = Date().addingTimeInterval(8)
        spokeSinceWake = false
        acknowledge?.cancel()
        acknowledge = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, !Task.isCancelled, self.expect == .request, !self.spokeSinceWake else { return }
            self.say(L("我在。", "I'm here."), then: .request)
        }
    }

    private func handle(_ text: String) {
        acknowledge?.cancel()
        let offered = expect == .choice ? candidates.count : 0
        expect = .wake
        let request = VoiceRequest.parse(text, choices: offered)
        log.write("request", ["text": text, "kind": String(describing: request)])
        let idle = navigating ? L("正在等待定位。", "Waiting for a location fix.")
            : L("现在没有在导航。", "There is no navigation in progress.")
        switch request {
        case .stop:
            let active = navigating || work != nil
            endGuidance()
            say(active ? L("已停止导航。", "Navigation stopped.") : L("现在没有在导航。", "There is no navigation in progress."))
            if enabled, listening { status = Self.listeningStatus }
        case .status:
            if let left = guide?.remaining {
                let minutes = max(1, Int((left / 1.2 / 60).rounded()))
                say(L("离目的地还有约\(WalkGeometry.spoken(left))，大约\(minutes)分钟。",
                      "About \(WalkGeometry.spoken(left, .english)) to go, around \(minutes) "
                        + (minutes == 1 ? "minute." : "minutes.")))
            } else {
                say(idle)
            }
        case .next:
            say(guide?.upcoming() ?? idle)
        case .again:
            say(lastGuidance.isEmpty ? L("还没有导航提示。", "There is no guidance yet.") : lastGuidance)
        case .another:
            guard candidates.count > 1 else {
                say(L("没有其他地点了。", "There are no other places."))
                return
            }
            chosen = (chosen + 1) % candidates.count
            start(candidates[chosen])
        case .choice(let number):
            chosen = number - 1
            start(candidates[chosen])
        case .cancel:
            candidates = []
            say(L("好的，已取消。", "All right, cancelled."))
        case .destination(let place):
            search(place, nearest: VoiceRequest.asksForNearest(text))
        case .unclear:
            say(L("没听清，请再说一次。", "Sorry, I didn't catch that. Please say it again."), then: .request)
        }
    }

    // MARK: Finding the place and the route

    private func search(_ query: String, nearest: Bool) {
        generation += 1
        let token = generation
        work?.cancel()
        status = L("正在查找：\(query)", "Searching for \(query)")
        say(L("正在查找。", "Searching."))
        work = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if token == self.generation { self.work = nil } }
            guard let origin = await self.currentFix(), token == self.generation else {
                if token == self.generation { self.say(L("还没有取得定位，请到开阔的地方再试。",
                                                           "I don't have your location yet. Please try again in the open.")) }
                return
            }
            let found = await PortablePlaceSearch.lookup(query, near: origin)
            guard token == self.generation else { return }
            guard let found else {
                self.say(L("地图暂时不可用，请稍后再试。", "The map is unavailable right now. Please try again later."))
                return
            }
            let places = Array(found.prefix(3))
            self.log.write("places", ["query": query, "names": places.map(\.name),
                                      "metres": places.map { Int($0.distanceMeters ?? -1) }])
            guard !places.isEmpty else {
                self.status = L("没有找到：\(query)", "Nothing found for \(query)")
                self.say(L("没有找到这个地点，请换个说法。", "I couldn't find that place. Please try other words."),
                         then: .request)
                return
            }
            self.candidates = places
            self.chosen = 0
            if places.count == 1 || nearest {
                self.start(places[0])
            } else {
                let ordinals = AppLanguage.current == .english ? ["First", "Second", "Third"] : ["第一个", "第二个", "第三个"]
                let list = places.enumerated().map { index, place in
                    L("\(ordinals[index])，", "\(ordinals[index]), ") + "\(place.name)\(Self.away(place))"
                }.joined(separator: L("；", "; "))
                self.status = L("请选择：", "Choose: ") + places.map(\.name).joined(separator: L("、", ", "))
                self.say(L("找到\(places.count)个地点。\(list)。要去第几个？",
                           "I found \(places.count) places. \(list). Which one?"), then: .choice)
            }
        }
    }

    private static func away(_ place: PortablePlace) -> String {
        guard let metres = place.distanceMeters, metres.isFinite, metres >= 0 else { return "" }
        return L("，约\(WalkGeometry.spoken(metres))", ", about \(WalkGeometry.spoken(metres, .english))")
    }

    private func currentFix() async -> CLLocation? {
        for _ in 0..<50 {
            if let fix, Date().timeIntervalSince(fix.timestamp) < 20 { return fix }
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return nil }
        }
        return nil
    }

    private func start(_ place: PortablePlace) {
        generation += 1
        let token = generation
        work?.cancel()
        guide = nil
        navigating = false
        destination = place
        status = L("正在规划去\(place.name)的步行路线", "Planning a walking route to \(place.name)")
        work = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if token == self.generation { self.work = nil } }
            let planned = await self.plan(to: place, travel: WalkGuide.Travel())
            guard token == self.generation else { return }
            guard var planned else {
                self.status = L("没有找到去\(place.name)的步行路线", "No walking route to \(place.name)")
                self.say(L("没有找到去\(place.name)的步行路线。", "I couldn't find a walking route to \(place.name)."))
                return
            }
            let prompts = planned.opening(destination: place.name, rerouted: false)
            self.guide = planned
            self.navigating = true
            self.fixes = 0
            self.status = L("正在导航去\(place.name)", "Navigating to \(place.name)")
            self.progress = WalkGeometry.spoken(planned.length, AppLanguage.current)
            prompts.forEach { self.say($0.text, guidance: true) }
        }
    }

    private static func points(_ line: MKPolyline) -> [WalkPoint] {
        var raw = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: line.pointCount)
        line.getCoordinates(&raw, range: NSRange(location: 0, length: line.pointCount))
        return raw.filter(CLLocationCoordinate2DIsValid).map { WalkPoint(lng: $0.longitude, lat: $0.latitude) }
    }

    /// A walking route from where the user is. Also settles which frame the map answers in.
    private func plan(to place: PortablePlace, travel: WalkGuide.Travel) async -> WalkGuide? {
        guard let here = await currentFix() else { return nil }
        let plain = WalkPoint(lng: here.coordinate.longitude, lat: here.coordinate.latitude)
        let moved = WalkGeometry.shifted(plain)
        let target = CLLocationCoordinate2D(latitude: place.mapLatitude ?? place.latitude,
                                            longitude: place.mapLongitude ?? place.longitude)
        func ask(_ source: MKMapItem) async -> MKRoute? {
            let request = MKDirections.Request()
            request.source = source
            request.destination = MKMapItem(placemark: MKPlacemark(coordinate: target))
            request.transportType = .walking
            return try? await MKDirections(request: request).calculate().routes.first
        }
        // Asked from "the current location", the route starts where the map itself puts the
        // user. Whichever of the two frames that start lies in is the frame of the route.
        var route = await ask(MKMapItem.forCurrentLocation())
        var frameShifted = place.mapIsShifted
        if let start = route.map({ Self.points($0.polyline) })?.first {
            let asShifted = WalkGeometry.distance(moved, start), asPlain = WalkGeometry.distance(plain, start)
            if abs(asShifted - asPlain) > 100 { frameShifted = asShifted < asPlain }
        } else {
            let source = frameShifted ? moved : plain
            route = await ask(MKMapItem(placemark: MKPlacemark(
                coordinate: CLLocationCoordinate2D(latitude: source.lat, longitude: source.lng))))
        }
        guard let route else { return nil }
        let steps = route.steps.map { WalkStep(instruction: $0.instructions, points: Self.points($0.polyline)) }
        guard let planned = WalkGuide(steps: steps, travel: travel) else { return nil }
        shifted = frameShifted
        let line = planned.steps.flatMap(\.points).map { point -> [Double] in
            let satellite = frameShifted ? WalkGeometry.unshifted(point) : point
            return [satellite.lat, satellite.lng]
        }
        log.write("route", ["to": place.name, "metres": Int(planned.length), "shifted": frameShifted,
                            "steps": planned.steps.map { ["say": $0.instruction,
                                                          "metres": Int(WalkGeometry.length($0.points))] },
                            "line": line])
        return planned
    }

    private func replan() {
        guard !replanning, let place = destination, let travel = guide?.travel else { return }
        replanning = true
        let token = generation
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.replanning = false }
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(for: .seconds(4)) }
                guard token == self.generation, self.navigating else { return }
                guard var planned = await self.plan(to: place, travel: travel) else { continue }
                guard token == self.generation, self.navigating else { return }
                let prompts = planned.opening(destination: place.name, rerouted: true)
                self.guide = planned
                self.log.write("replanned", ["metres": Int(planned.length)])
                prompts.forEach { self.say($0.text, guidance: true) }
                return
            }
            guard token == self.generation else { return }
            self.endGuidance()
            self.say(L("重新规划没有成功，导航已停止。", "Replanning failed. Navigation has stopped."))
        }
    }

    private func endGuidance() {
        generation += 1
        work?.cancel()
        work = nil
        guide = nil
        candidates = []
        destination = nil
        navigating = false
        instruction = ""
        progress = ""
    }

    // MARK: Position

    private func startLocation() {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            guard !locating else { return }
            locating = true
            manager.allowsBackgroundLocationUpdates = true
            manager.startUpdatingLocation()
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        default:
            status = L("请在 iPhone 设置中允许步行导航定位", "Allow location access for this app in iPhone Settings")
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if enabled { startLocation() }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last(where: {
            CLLocationCoordinate2DIsValid($0.coordinate) && (0...200).contains($0.horizontalAccuracy)
                && abs(Date().timeIntervalSince($0.timestamp)) < 10
        }) else { return }
        fix = latest
        guard navigating, var current = guide else { return }
        let plain = WalkPoint(lng: latest.coordinate.longitude, lat: latest.coordinate.latitude)
        let prompts = current.update(shifted ? WalkGeometry.shifted(plain) : plain,
                                     accuracy: latest.horizontalAccuracy)
        guide = current
        fixes += 1
        if let position = current.position {
            progress = WalkGeometry.spoken(max(0, current.length - position.along), AppLanguage.current)
            if fixes % 5 == 0 || !prompts.isEmpty {
                log.write("fix", ["lat": plain.lat, "lng": plain.lng, "acc": Int(latest.horizontalAccuracy),
                                  "step": position.step, "to_turn": Int(position.toStepEnd),
                                  "off": Int(position.off), "along": Int(position.along)])
            }
        }
        for prompt in prompts {
            log.write("prompt", ["kind": prompt.kind.rawValue, "step": prompt.step ?? -1, "text": prompt.text])
            say(prompt.text, guidance: true)
            switch prompt.kind {
            case .arrived:
                let name = destination?.name ?? L("目的地", "your destination")
                endGuidance()
                status = L("已到达\(name)", "Arrived at \(name)")
            case .offRoute:
                replan()
            default:
                break
            }
        }
    }

    // MARK: Speaking

    private func say(_ text: String, then next: Expect? = nil, guidance: Bool = false) {
        guard !text.isEmpty else { return }
        if guidance {
            lastGuidance = text
            instruction = text
        }
        if let next { afterSpeech = next }
        log.write("say", ["text": text])
        listener.mute()
        speaking += 1
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: AppLanguage.current.speechLocale)
        utterance.rate = 0.52
        speaker.speak(utterance)
    }

    private func spoken() {
        speaking = max(0, speaking - 1)
        guard speaking == 0 else { return }
        if let next = afterSpeech {
            afterSpeech = nil
            expect = next
            expectUntil = Date().addingTimeInterval(10)
        }
        Task { @MainActor [weak self] in
            // A moment for the loudspeaker to fall silent before the microphone counts again.
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, self.speaking == 0 else { return }
            self.listener.unmute()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        spoken()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        spoken()
    }
}
