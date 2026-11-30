import Combine
import CoreLocation
import CryptoKit
import Foundation
import Security

private struct MacPairing: Equatable {
    let endpoint: URL
    let host: String
    let fingerprint: String
    let token: String

    init?(_ url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "ee3070-cane", components.host == "mac-location",
              components.path.isEmpty, components.user == nil, components.password == nil,
              components.port == nil, components.fragment == nil,
              let items = components.queryItems, items.count == 4,
              let host = Self.value(named: "host", in: items), Self.isLocalIPv4(host),
              let portValue = Self.value(named: "port", in: items),
              let port = Int(portValue), (1024...65535).contains(port), String(port) == portValue,
              let suppliedPin = Self.value(named: "fingerprint", in: items),
              suppliedPin.utf8.count == 64, suppliedPin.utf8.allSatisfy(Self.isHexDigit),
              let token = Self.value(named: "token", in: items), (32...512).contains(token.utf8.count),
              token.utf8.allSatisfy(Self.isTokenCharacter)
        else { return nil }
        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = host
        endpoint.port = port
        endpoint.path = "/api/phone/location"
        guard let url = endpoint.url else { return nil }
        self.endpoint = url
        self.host = host
        self.fingerprint = suppliedPin.lowercased()
        self.token = token
    }

    private static func value(named name: String, in items: [URLQueryItem]) -> String? {
        let matches = items.filter { $0.name == name }
        return matches.count == 1 ? matches[0].value : nil
    }

    private static func isLocalIPv4(_ host: String) -> Bool {
        let pieces = host.split(separator: ".", omittingEmptySubsequences: false)
        let octets = pieces.compactMap { UInt8($0) }
        guard pieces.count == 4, octets.count == 4,
              octets.map(String.init).joined(separator: ".") == host,
              (1...254).contains(octets[3])
        else { return false }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) ||
            (octets[0] == 192 && octets[1] == 168)
    }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }

    private static func isTokenCharacter(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) ||
            byte == 45 || byte == 95
    }
}

private final class MacLocationTrust: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let pairing: MacPairing

    init(_ pairing: MacPairing) {
        self.pairing = pairing
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host == pairing.host, space.port == pairing.endpoint.port,
              let trust = space.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
        else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let digest = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
            .map { String(format: "%02x", $0) }.joined()
        guard digest == pairing.fingerprint,
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil)
        else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Keeps the pairing link in the Keychain so sharing can resume without scanning the code again.
private enum PairingStore {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "hk.ee3070.NavigationCompanion.cane-pairing",
         kSecAttrAccount as String: "pairing-link"]
    }

    static func save(_ link: String) {
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(link.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    static func load() -> String? {
        var item = query
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Shares the iPhone position with the paired cane host (the Pi 5, or the Mac host during development).
/// Sharing starts in the foreground and then keeps running in the background and with the screen locked.
/// The pairing is remembered, so opening the app is enough to start sharing again.
@MainActor
final class MacLocationSharing: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published var pairingLink = ""
    @Published private(set) var status = L("等待配对", "Waiting for pairing")
    @Published private(set) var sharing = false
    @Published private(set) var pairedHost: String?

    private struct Coordinates: Encodable {
        let lng: Double
        let lat: Double
        let accuracy: Double
        let token: String
    }

    /// Minimum spacing between uploads. Core Location delivers about one fix a second.
    private static let uploadInterval: TimeInterval = 2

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
    private var pairing: MacPairing?
    private var session: URLSession?
    private var requestTask: Task<Void, Never>?
    private var foreground = true
    private var updating = false
    private var lastUpload = Date.distantPast
    private var userStopped = false

    override init() {
        super.init()
        if let link = PairingStore.load(), let url = URL(string: link), let stored = MacPairing(url) {
            pairing = stored
            pairedHost = stored.host
            status = L("已配对", "Paired")
        }
    }

    /// Starts sharing with the remembered host. Called when the app opens or returns to the foreground.
    func resumeIfPaired() {
        guard !sharing, !userStopped, pairing != nil else { return }
        start()
    }

    func stage(_ url: URL) {
        guard url.scheme == "ee3070-cane", url.host == "mac-location" else { return }
        guard let received = MacPairing(url) else {
            status = L("请重新打开配对链接", "Open the pairing link again")
            return
        }
        if sharing { halt() }
        pairing = received
        pairedHost = received.host
        pairingLink = ""
        PairingStore.save(url.absoluteString)
        status = L("配对信息已收到", "Pairing received")
        // Opening the pairing link is the user's request to share with that host.
        start()
    }

    func start() {
        guard !sharing else { return }
        let input = pairingLink.trimmingCharacters(in: .whitespacesAndNewlines)
        if !input.isEmpty {
            guard let url = URL(string: input), let received = MacPairing(url) else {
                status = L("请粘贴配对链接", "Paste the pairing link")
                return
            }
            pairing = received
            pairedHost = received.host
            pairingLink = ""
            PairingStore.save(input)
        }
        guard let pairing else { return }
        userStopped = false
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 7
        config.timeoutIntervalForResource = 8
        session = URLSession(configuration: config, delegate: MacLocationTrust(pairing), delegateQueue: nil)
        sharing = true
        lastUpload = .distantPast
        status = L("正在获取 iPhone 位置", "Getting the iPhone's position")
        manager.requestWhenInUseAuthorization()
        beginUpdates()
    }

    /// The user's own stop. Sharing stays off until they start it again or reopen the app.
    func stop() {
        userStopped = true
        halt()
        status = L("定位共享已停止", "Location sharing stopped")
    }

    private func halt() {
        sharing = false
        endUpdates()
        session?.invalidateAndCancel()
        session = nil
    }

    func setForeground(_ foreground: Bool) {
        // Sharing continues in the background. Only the wording of the status changes.
        self.foreground = foreground
        if sharing { beginUpdates() } else if foreground { resumeIfPaired() }
    }

    private func beginUpdates() {
        guard sharing else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            guard !updating else { return }
            updating = true
            // Requires the "location" background mode in Info.plist.
            manager.allowsBackgroundLocationUpdates = true
            manager.startUpdatingLocation()
        case .denied, .restricted:
            status = L("请在 iPhone 设置中允许步行导航定位", "Allow location access for this app in iPhone Settings")
        case .notDetermined:
            status = L("等待 iPhone 定位授权", "Waiting for location permission")
        @unknown default:
            status = L("等待 iPhone 定位", "Waiting for the iPhone's position")
        }
    }

    private func endUpdates() {
        if updating {
            manager.stopUpdatingLocation()
            manager.allowsBackgroundLocationUpdates = false
            updating = false
        }
        requestTask?.cancel()
        requestTask = nil
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if updating, manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
            manager.stopUpdatingLocation()
            manager.allowsBackgroundLocationUpdates = false
            updating = false
        }
        beginUpdates()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard sharing else { return }
        status = L("正在重试定位", "Retrying the location")
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard sharing, requestTask == nil, let pairing, let session,
              Date().timeIntervalSince(lastUpload) >= Self.uploadInterval,
              let fix = locations.reversed().first(where: Self.isFresh) else { return }
        let body = Coordinates(lng: fix.coordinate.longitude, lat: fix.coordinate.latitude,
                               accuracy: fix.horizontalAccuracy, token: pairing.token)
        var request = URLRequest(url: pairing.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let data = try? JSONEncoder().encode(body) else { return }
        request.httpBody = data
        lastUpload = Date()
        requestTask = Task { [weak self] in
            let message: String
            do {
                let (_, response) = try await session.data(for: request)
                if (response as? HTTPURLResponse)?.statusCode == 200 {
                    let place = (self?.foreground ?? true) ? L("已共享", "Shared") : L("后台共享中", "Sharing in the background")
                    message = L("\(place) · 精度约 \(Int(fix.horizontalAccuracy.rounded())) 米", "\(place) · accuracy about \(Int(fix.horizontalAccuracy.rounded())) m")
                } else {
                    message = L("配对已失效，请重新获取配对链接", "The pairing is no longer valid. Get a new pairing link")
                }
            } catch {
                message = L("连接手杖主机失败，正在重试", "Could not reach the cane host, retrying")
            }
            guard !Task.isCancelled, let self else { return }
            self.requestTask = nil
            self.status = message
        }
    }

    private static func isFresh(_ fix: CLLocation) -> Bool {
        let age = Date().timeIntervalSince(fix.timestamp)
        return (-1...8).contains(age) && (0...10000).contains(fix.horizontalAccuracy) &&
            CLLocationCoordinate2DIsValid(fix.coordinate)
    }
}
