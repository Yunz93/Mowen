// SPDX-License-Identifier: MPL-2.0
import Foundation

package struct SetupError: LocalizedError {
    package let key: String
    package let keychainStatus: Int32?
    package init(_ key: String, keychainStatus: Int32? = nil) {
        self.key = key
        self.keychainStatus = keychainStatus
    }
    package var errorDescription: String? { tr(key) }
}

package enum Provider: String, CaseIterable, Identifiable {
    case deepSeek = "DeepSeek", openAI = "OpenAI", gemini = "Google Gemini", custom = "自定义服务"
    package var id: String { rawValue }

    package var service: Service {
        switch self {
        case .deepSeek: return Service.presets[0]
        case .openAI: return Service.presets[1]
        case .gemini: return Service.presets[2]
        case .custom: return Service(endpoint: "", model: "")
        }
    }

    package static func matching(_ service: Service) -> Provider {
        allCases.first { $0.service.endpoint == service.endpoint } ?? .custom
    }

    package var keyPage: URL? {
        switch self {
        case .deepSeek: return URL(string: "https://platform.deepseek.com/api_keys")
        case .openAI: return URL(string: "https://platform.openai.com/api-keys")
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")
        case .custom: return nil
        }
    }

    package static func needsWelcome(seen: Bool, locked: Bool, library: Library) -> Bool {
        !seen && !locked && library.chats.count == 1 && library.current.messages.isEmpty
            && library.current.service == Service.presets[0]
    }
}
