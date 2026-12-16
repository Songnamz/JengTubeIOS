import Foundation
import Observation

/// The app's language: English text in the code is looked up in th.json when Thai is on.
@Observable
final class I18n {
    static let shared = I18n()
    static let system = "system"

    private(set) var choice: String
    @ObservationIgnored private var isThai = false
    @ObservationIgnored private let table: [String: String]

    private init() {
        if let url = Bundle.main.url(forResource: "th", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let map = try? JSONDecoder().decode([String: String].self, from: data) {
            table = map
        } else {
            table = [:]
        }
        let saved = UserDefaults.standard.string(forKey: "lang") ?? I18n.system
        choice = saved
        isThai = I18n.resolve(saved)
    }

    /// "system", "en" or "th". Every screen redraws (the root view is keyed by `choice`).
    func set(_ value: String) {
        UserDefaults.standard.set(value, forKey: "lang")
        isThai = I18n.resolve(value)
        choice = value
    }

    var thai: Bool { isThai }

    func text(_ en: String) -> String { isThai ? (table[en] ?? en) : en }

    private static func resolve(_ choice: String) -> Bool {
        switch choice {
        case "th": return true
        case "en": return false
        default: return Locale.preferredLanguages.first?.hasPrefix("th") ?? false
        }
    }
}

func tr(_ en: String) -> String { I18n.shared.text(en) }

/// Placeholders are always %@; pass strings.
func tr(_ en: String, _ first: String, _ rest: String...) -> String {
    String(format: I18n.shared.text(en), arguments: ([first] + rest).map { $0 as CVarArg })
}
