import SwiftUI

@main
struct NavigationCompanionApp: App {
    @StateObject private var session = SessionStore()
    @StateObject private var macLocation = MacLocationSharing()
    @StateObject private var voice = VoiceNavigator()
    @Environment(\.scenePhase) private var phase

    init() {
        AppLanguage.applyToSystem()
    }

    var body: some Scene {
        WindowGroup {
            SessionView(session: session, macLocation: macLocation, voice: voice)
                .onOpenURL { url in
                    macLocation.stage(url)
                    #if DEBUG
                    voice.open(url)
                    #endif
                }
                .task {
                    macLocation.resumeIfPaired()
                    voice.resume()
                }
                .onChange(of: phase) { _, value in
                    session.sceneChanged(String(describing: value))
                    macLocation.setForeground(value == .active)
                    if value == .active { voice.foregrounded() }
                }
        }
    }
}
