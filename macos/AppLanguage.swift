import Foundation

enum AppLanguage: String, CaseIterable {
    case system, chinese, english

    static let preferenceKey = "interfaceLanguage"

    static var current: Self {
        UserDefaults.standard.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .system
    }

    private static let systemUsesEnglish = Bundle.preferredLocalizations(
        from: ["en", "zh-Hans"], forPreferences: Locale.preferredLanguages
    ).first != "zh-Hans"

    var isEnglish: Bool {
        switch self {
        case .chinese: return false
        case .english: return true
        case .system:
            return Self.systemUsesEnglish
        }
    }

    var locale: Locale {
        let region = Locale.autoupdatingCurrent.region?.identifier ?? (isEnglish ? "US" : "CN")
        return Locale(identifier: (isEnglish ? "en" : "zh_Hans") + "_" + region)
    }

    var title: String {
        switch self {
        case .system: return L("跟随系统", "System")
        case .chinese: return "简体中文"
        case .english: return "English"
        }
    }
}

func L(_ chinese: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
    AppLanguage.current.isEnglish ? english() : chinese()
}
