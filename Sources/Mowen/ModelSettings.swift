// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import Security
import LocalAuthentication
import ChatCore

enum Keychain {
    private static func query(_ endpoint: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.yunz93.mowen.chat",
         kSecAttrAccount as String: endpoint]
    }

    // A separate namespace prevents model credentials from being used as vault keys.
    private static func unlockQuery(_ account: String) -> [String: Any] {
        var item = query(account)
        item[kSecAttrService as String] = "com.yunz93.mowen.vault-unlock"
        return item
    }

    static func silentUnlock(_ account: String) -> Data? {
        var item = unlockQuery(account)
        let context = LAContext()
        context.interactionNotAllowed = true
        item[kSecUseAuthenticationContext as String] = context
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func rememberUnlock(_ account: String, _ data: Data) throws {
        try requireDefault()
        let item = unlockQuery(account)
        let values = [kSecValueData as String: data]
        var record = item.merging(values) { _, new in new }
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var status = SecItemAdd(record as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(item as CFDictionary, values as CFDictionary)
        }
        guard status == errSecSuccess else { throw failure(status, operation: .save) }
    }

    static func forgetUnlock(_ account: String) throws {
        let status = SecItemDelete(unlockQuery(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status, operation: .remove) }
    }

    static func contains(_ endpoint: String) -> Bool {
        (try? check(endpoint)) == true
    }

    // SecItem reports "item not found" even when there is no default file
    // keychain. Check before adding so macOS doesn't start account setup.
    static func requireDefault(environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        probe.arguments = ["default-keychain"]
        probe.environment = environment.filter { $0.key == "HOME" || $0.key == "CFFIXED_USER_HOME" }
        probe.standardInput = FileHandle.nullDevice
        probe.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        probe.standardError = errors
        let finished = DispatchSemaphore(value: 0)
        probe.terminationHandler = { _ in finished.signal() }
        do { try probe.run() }
        catch { throw failure(errSecNotAvailable, operation: .check) }
        guard finished.wait(timeout: .now() + .milliseconds(500)) == .success else {
            if probe.isRunning { probe.terminate() }
            throw failure(errSecNotAvailable, operation: .check)
        }
        guard probe.terminationReason == .exit else { throw failure(errSecNotAvailable, operation: .check) }
        if probe.terminationStatus == 0 { return }
        // The command can report English even when Security.framework is localized.
        // Unknown failures must not be misreported as a missing keychain.
        let diagnostic = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let missing = SecCopyErrorMessageString(errSecNoDefaultKeychain, nil) as String?
        if diagnostic.contains("A default keychain could not be found.") ||
            missing.map({ diagnostic.contains($0) }) == true {
            throw failure(errSecNoDefaultKeychain, operation: .check)
        }
        throw failure(errSecNotAvailable, operation: .check)
    }

    static func check(_ endpoint: String) throws -> Bool {
        guard !endpoint.isEmpty else { return false }
        let status = SecItemCopyMatching(query(endpoint) as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw failure(status, operation: .read) }
        return true
    }

    static func read(_ endpoint: String) throws -> String {
        var parameters = query(endpoint)
        parameters[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(parameters as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess else { throw failure(status, operation: .read) }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw failure(errSecDecode, operation: .read)
        }
        return value
    }

    static func save(_ key: String, for endpoint: String, replacing: Bool) throws {
        let parameters = query(endpoint)
        let values = [kSecValueData as String: Data(key.utf8)]
        // The caller already read this account. Never probe a new account with an
        // update, or overwrite a concurrent insert after a duplicate error.
        let status: OSStatus
        if replacing {
            status = SecItemUpdate(parameters as CFDictionary, values as CFDictionary)
        } else {
            try requireDefault()
            let item = parameters.merging(values) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw failure(status, operation: .save) }
    }

    static func remove(_ endpoint: String) throws {
        let status = SecItemDelete(query(endpoint) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw failure(status, operation: .remove)
        }
    }

    enum Operation { case check, read, save, remove }

    static func failure(_ status: OSStatus, operation: Operation) -> SetupError {
        let reason: String
        switch status {
        case errSecUserCanceled: reason = tr("已取消钥匙串授权。")
        case errSecInteractionNotAllowed, errSecInteractionRequired:
            reason = tr("请解锁 Mac 并在前台重试。")
        case errSecAuthFailed: reason = tr("钥匙串授权失败，请重试并允许访问。")
        case errSecNoDefaultKeychain, errSecNoSuchKeychain, errSecInvalidKeychain:
            reason = tr("请在「钥匙串访问」中检查默认钥匙串。")
        case errSecNotAvailable: reason = tr("钥匙串暂不可用，请稍后重试。")
        case errSecReadOnly: reason = tr("当前钥匙串只读，请检查默认钥匙串。")
        case errSecDuplicateItem, errSecItemNotFound: reason = tr("条目已变化，请重新加载。")
        case errSecMissingEntitlement: reason = tr("应用缺少钥匙串权限，请检查安装来源。")
        case errSecDecode: reason = tr("无法解析钥匙串条目。")
        default: reason = tr("请在「钥匙串访问」中检查此条目。")
        }
        let code = String(status)
        switch operation {
        case .check: return SetupError(tr("无法访问默认钥匙串（%@）。%@", code, reason), keychainStatus: status)
        case .read: return SetupError(tr("读取密钥失败（%@）。%@", code, reason), keychainStatus: status)
        case .save: return SetupError(tr("保存密钥失败（%@）。%@", code, reason), keychainStatus: status)
        case .remove: return SetupError(tr("删除密钥失败（%@）。%@", code, reason), keychainStatus: status)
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
        return ModelProviders.legacyID(endpoint) ?? endpoint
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
            if current == .apiKey && !hasKey && endpoint != nil { return .compatible }
            if methods.contains(current) { return current }
        }
        if vendor?.signed == true { return .oauth }
        if hasKey && methods.contains(.apiKey) { return .apiKey }
        if endpoint != nil { return .compatible }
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
        return choices.first(where: { $0.id == current })?.id ?? choices.first?.id ?? ""
    }

    static func list(_ catalog: PiCatalog, saved: [Service]) -> [ConnectionProvider] {
        var providers = catalog.providers.filter { ModelProviders.supports($0.id) && ($0.apiKey || $0.oauth) }.map { vendor in
            ConnectionProvider(id: vendor.id, name: ModelProviders.names[vendor.id] ?? vendor.name, vendor: vendor,
                               preset: Provider.allCases.first { $0.service.providerID == vendor.id }, endpoint: nil)
        }
        // Keep existing Chat Completions credentials scoped to the original URL.
        // They must never be silently transferred to a Pi provider.
        var seen = Set<String>()
        for service in saved where service.catalog == nil && service.supportedProvider && seen.insert(service.providerID).inserted {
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
    @State private var advanced = false

    var body: some View {
        Group {
            if advanced {
                AdvancedConnection(store: store, compact: compact, resume: resume, back: { advanced = false }, finish: finish)
            } else if showingPi {
                PiSetup(store: store, compact: compact, done: { showingPi = false })
            } else {
                PiCatalogView(store: store, compact: compact, welcome: welcome, resume: resume,
                              source: source ?? store.library.current.service, showPi: { showingPi = true },
                              advanced: { advanced = true }, finish: finish)
            }
        }.interactiveDismissDisabled()
    }
}
