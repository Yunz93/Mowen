// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import Security
import ChatCore

enum Keychain {
    private static func query(_ endpoint: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.yunz93.mowen.chat",
         kSecAttrAccount as String: endpoint]
    }

    static func contains(_ endpoint: String) -> Bool {
        !endpoint.isEmpty && SecItemCopyMatching(query(endpoint) as CFDictionary, nil) == errSecSuccess
    }

    static func read(_ endpoint: String) throws -> String {
        var parameters = query(endpoint)
        parameters[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(parameters as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return value
    }

    static func save(_ key: String, for endpoint: String) throws {
        let parameters = query(endpoint)
        let values = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(parameters as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            let item = parameters.merging(values) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func remove(_ endpoint: String) throws {
        let status = SecItemDelete(query(endpoint) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

enum ConnectionMethod: Hashable {
    case oauth, apiKey, compatible
    var title: String {
        switch self {
        case .oauth: return "OAuth"
        case .apiKey: return tr("API 密钥")
        case .compatible: return tr("兼容接口")
        }
    }
}

extension Service {
    var compatibleName: String {
        let preset = Provider.matching(self)
        guard preset == .custom else { return preset.rawValue }
        var label = String(endpoint.dropFirst("https://".count))
        if label.hasSuffix("/chat/completions") { label.removeLast("/chat/completions".count) }
        return label
    }

    var providerID: String {
        if let catalog { return catalog.provider }
        switch Provider.matching(self) {
        case .deepSeek: return "deepseek"
        case .openAI: return "openai"
        case .gemini: return "google"
        case .custom: return endpoint
        }
    }
}

struct ConnectionProvider: Identifiable {
    let id: String
    let name: String
    let vendor: PiCatalog.Vendor?
    let preset: Provider?
    let endpoint: String?

    var methods: [ConnectionMethod] {
        var result: [ConnectionMethod] = []
        if vendor?.oauth == true { result.append(.oauth) }
        if vendor?.apiKey == true { result.append(.apiKey) }
        if endpoint != nil { result.append(.compatible) }
        return result
    }

    func preferred(for service: Service, hasKey: Bool = false) -> ConnectionMethod {
        if id == service.providerID {
            let current: ConnectionMethod = service.catalog == nil ? .compatible : (service.oauth ? .oauth : .apiKey)
            if methods.contains(current) { return current }
        }
        if vendor?.signed == true { return .oauth }
        if hasKey && methods.contains(.apiKey) { return .apiKey }
        return methods.first ?? .compatible
    }

    static func suggested(_ choices: [Self], current: String, imported: String?, onboarding: Bool) -> String {
        if onboarding {
            if let imported, choices.contains(where: { $0.id == imported }) { return imported }
            if let signed = choices.first(where: { $0.vendor?.signed == true }) { return signed.id }
            if let login = choices.first(where: { $0.id == "openai-codex" && $0.methods.contains(.oauth) }) {
                return login.id
            }
        }
        return choices.first(where: { $0.id == current })?.id ?? choices.first?.id ?? "custom-https"
    }

    static func list(_ catalog: PiCatalog, saved: [Service]) -> [ConnectionProvider] {
        var providers = catalog.providers.filter { $0.apiKey || $0.oauth }.map { vendor in
            ConnectionProvider(id: vendor.id, name: vendor.name, vendor: vendor,
                               preset: Provider.allCases.first { $0.service.providerID == vendor.id }, endpoint: nil)
        }
        // Keep existing Chat Completions credentials scoped to the original URL.
        // They must never be silently transferred to a Pi provider.
        var endpoints = Set<String>()
        for service in saved where service.catalog == nil && service.url != nil && endpoints.insert(service.endpoint).inserted {
            let preset = Provider.matching(service)
            if let index = providers.firstIndex(where: { $0.id == service.providerID }) {
                let item = providers[index]
                providers[index] = ConnectionProvider(id: item.id, name: item.name, vendor: item.vendor,
                                                      preset: preset, endpoint: service.endpoint)
            } else {
                providers.append(ConnectionProvider(id: service.providerID, name: service.compatibleName, vendor: nil,
                                                    preset: preset, endpoint: service.endpoint))
            }
        }
        providers.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        providers.append(ConnectionProvider(id: "custom-https", name: tr("自定义服务"), vendor: nil,
                                            preset: .custom, endpoint: ""))
        return providers
    }
}

@MainActor
struct ModelSettings: View {
    let store: ChatStore
    let compact: Bool
    let welcome: Bool
    let resume: Bool
    var source: Service? = nil
    let finish: (Bool) -> Void
    @State private var showingPi = false

    var body: some View {
        Group {
            if showingPi {
                PiSetup(store: store, compact: compact, done: { showingPi = false })
            } else {
                PiCatalogView(store: store, compact: compact, welcome: welcome, resume: resume,
                              source: source ?? store.library.current.service, showPi: { showingPi = true }, finish: finish)
            }
        }.interactiveDismissDisabled()
    }
}
