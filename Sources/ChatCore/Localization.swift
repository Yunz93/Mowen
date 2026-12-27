// SPDX-License-Identifier: MPL-2.0
import Foundation
import Observation

package enum AppLanguage: String, CaseIterable {
    case system, simplifiedChinese = "zh-Hans", english = "en"

    package func resolved(preferredLanguages: [String]) -> AppLanguage {
        guard self == .system else { return self }
        let first = preferredLanguages.first ?? "en"
        return Locale(identifier: first).language.languageCode == "zh" ? .simplifiedChinese : .english
    }

    package var label: String {
        switch self {
        case .system: tr("跟随系统")
        case .simplifiedChinese: "简体中文"
        case .english: "English"
        }
    }
}

@Observable
package final class LanguageSettings {
    package static let shared = LanguageSettings()
    private let defaults: UserDefaults
    private let key = "interfaceLanguage"

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // Background tasks also read the catalog. UserDefaults owns the synchronized value.
    package var selection: AppLanguage {
        get {
            access(keyPath: \.selection)
            return defaults.string(forKey: key).flatMap(AppLanguage.init(rawValue:)) ?? .system
        }
        set {
            withMutation(keyPath: \.selection) { defaults.set(newValue.rawValue, forKey: key) }
        }
    }

    package var resolved: AppLanguage {
        selection.resolved(preferredLanguages: Locale.preferredLanguages)
    }
}

package enum InterfaceText {
    // The packaged app ships the catalog directly. SwiftPM uses the ChatCore bundle.
    private static let english: Bundle? = {
        let host = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        return host.url(forResource: "en", withExtension: "lproj").flatMap(Bundle.init(url:))
    }()

    package static func translate(_ key: String, language: AppLanguage) -> String {
        guard language == .english else { return key }
        return english?.localizedString(forKey: key, value: key, table: "Interface") ?? key
    }
}

/// Only app-owned strings are keys. Interpolated values remain literal in both languages.
package func tr(_ key: String, _ arguments: String...) -> String {
    let format = InterfaceText.translate(key, language: LanguageSettings.shared.resolved)
    return arguments.isEmpty ? format : String(format: format, arguments: arguments)
}
