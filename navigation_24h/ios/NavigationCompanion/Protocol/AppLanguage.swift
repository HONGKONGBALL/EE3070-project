import Foundation

/// The language the app shows, listens in and speaks.
enum AppLanguage: String, CaseIterable, Sendable {
    case english = "en"
    case chinese = "zh"

    static let storedKey = "appLanguage"

    /// English unless the user picked Chinese in the app.
    static var current: AppLanguage {
        get {
            AppLanguage(rawValue: UserDefaults.standard.string(forKey: storedKey) ?? "") ?? .english
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: storedKey)
        }
    }

    /// The locale for speech recognition and for the voice.
    var speechLocale: String { self == .english ? "en-US" : "zh-CN" }

    /// What the system and Apple Maps are asked to answer in.
    var systemLanguage: String { self == .english ? "en" : "zh-Hans" }

    /// Makes the system side of the app (Apple Maps instructions and place names, system dialogs)
    /// use the app's language. The system reads this when the app starts.
    static func applyToSystem() {
        UserDefaults.standard.set([current.systemLanguage], forKey: "AppleLanguages")
    }

    /// False until the app has been started once with its language applied.
    static var systemMatches: Bool {
        let preferred = Locale.preferredLanguages.first ?? ""
        return preferred.hasPrefix(current == .english ? "en" : "zh")
    }

    func pick(_ chinese: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
        self == .english ? english() : chinese()
    }
}

/// One wording in Chinese and in English: the one of the app's language.
func L(_ chinese: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
    AppLanguage.current.pick(chinese(), english())
}
