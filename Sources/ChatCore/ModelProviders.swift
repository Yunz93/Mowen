// SPDX-License-Identifier: MPL-2.0
import Foundation

// Pi uses separate credentials and sometimes different price lists for these
// routes. Never transfer a credential between routes, even within one family.
package enum ModelProviders {
    package static let names = [
        "openai": "OpenAI", "openai-codex": "OpenAI Codex",
        "google": "Gemini", "google-ai-ultra": "Gemini · Google AI Ultra",
        "anthropic": "Claude", "deepseek": "DeepSeek",
        "moonshotai": "Kimi", "moonshotai-cn": "Kimi CN", "kimi-coding": "Kimi Code",
        "zai": "GLM", "zai-coding-cn": "GLM CN",
        "minimax": "MiniMax", "minimax-cn": "MiniMax CN"
    ]

    package static func supports(_ id: String) -> Bool { names[id] != nil }

    package static let deepSeekEndpoints = [Service.presets[0].endpoint, "https://api.deepseek.com/chat/completions"]

    package static func legacyID(_ endpoint: String) -> String? {
        if deepSeekEndpoints.contains(endpoint) { return "deepseek" }
        return switch endpoint {
        case Service.presets[1].endpoint: "openai"
        case Service.presets[2].endpoint: "google"
        default: nil
        }
    }
}

extension Service {
    package var supportedProvider: Bool {
        if let catalog { return ModelProviders.supports(catalog.provider) }
        return ModelProviders.legacyID(endpoint) != nil
    }
}
