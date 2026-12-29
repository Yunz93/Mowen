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

package enum CustomAPI: String, CaseIterable {
    case openAI = "mowen-openai"
    case anthropic = "mowen-anthropic"

    package var name: String { self == .openAI ? "OpenAI" : "Anthropic" }
    package var suffix: String { self == .openAI ? "/chat/completions" : "/v1/messages" }

    package func service(address: String, model: String, id: UUID) -> Service? {
        var address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.contains("\\"), !address.contains(where: { $0.isWhitespace }),
              let components = URLComponents(string: address), components.host?.isEmpty == false,
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil else { return nil }
        while address.hasSuffix("/") { address.removeLast() }
        if !address.hasSuffix(suffix) {
            if self == .anthropic, address.hasSuffix("/v1") { address.removeLast(3) }
            address += suffix
        }
        var service = Service(endpoint: address, model: model)
        service.catalog = Service.Catalog(provider: rawValue + ":" + id.uuidString.lowercased(),
                                          oauth: false, levels: [.off])
        return service.supportedProvider ? service : nil
    }
}

extension Service {
    package var customAPI: CustomAPI? {
        guard let catalog, !catalog.oauth, let separator = catalog.provider.firstIndex(of: ":"),
              UUID(uuidString: String(catalog.provider[catalog.provider.index(after: separator)...])) != nil
        else { return nil }
        return CustomAPI(rawValue: String(catalog.provider[..<separator]))
    }

    package var supportedProvider: Bool {
        if let api = customAPI {
            return url != nil && endpoint.hasSuffix(api.suffix) && !model.isEmpty && model.utf8.count <= 256
                && model.rangeOfCharacter(from: .controlCharacters) == nil
        }
        if let catalog { return ModelProviders.supports(catalog.provider) }
        return ModelProviders.legacyID(endpoint) != nil
    }
}
