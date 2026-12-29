// SPDX-License-Identifier: MPL-2.0
import ChatCore
import CryptoKit
import Foundation

private extension Service {
    // Thinking levels are catalog metadata, not part of an account's identity.
    func sameModel(as other: Service) -> Bool {
        endpoint == other.endpoint && model == other.model &&
            catalog?.provider == other.catalog?.provider && oauth == other.oauth
    }
}

// The chat history contains defaults and previous selections, not proof of access.
// A receipt belongs to one credential, one transport and one model.
@MainActor
struct VerifiedModels {
    struct Account: Hashable {
        let name: String
        let oauth: Bool

        init(_ service: Service) {
            name = service.account
            oauth = service.oauth
        }
    }

    private struct Receipt: Codable {
        let service: Service
        let providerName: String
        let fingerprint: Data
    }

    struct Group: Identifiable {
        let id: String
        let name: String
        let services: [Service]

        func selection(for current: Service) -> Service? {
            services.first { $0.sameModel(as: current) }
        }

        func modelTitle(_ model: Service) -> String {
            guard services.contains(where: { $0.oauth != model.oauth || $0.account != model.account }) else {
                return model.displayName
            }
            let method = model.oauth ? "OAuth" : (model.catalog == nil ? tr("兼容接口") : tr("API 密钥"))
            return model.displayName + " · " + method
        }
    }

    private let file: URL
    private let agent: URL
    private let vault: APIKeyVault?
    private let storage: KeyStorage?
    private let readKey: (String) throws -> String

    init(_ runtime: PiRuntime, readKey: @escaping (String) throws -> String = Keychain.read) {
        agent = runtime.agent
        file = runtime.parent.appendingPathComponent("verified-models.json")
        self.readKey = readKey
        vault = nil
        storage = nil
    }

    init(_ store: ChatStore, storage: KeyStorage? = nil) {
        agent = store.installer.agent
        file = store.installer.parent.appendingPathComponent("verified-models.json")
        vault = store.vault
        self.storage = storage
        self.readKey = { [vault = store.vault] in try vault.token($0, in: storage) }
    }

    private func temporary(_ service: Service) -> Bool {
        !service.oauth && (storage ?? vault?.storage(for: service.account)) == .session
    }

    private func sessionRecords(_ account: String) -> [Receipt] {
        guard let data = vault?.sessionReceipts[account] else { return [] }
        return (try? JSONDecoder().decode([Receipt].self, from: data)) ?? []
    }

    // A newer Pi version may have saved a thinking level we don't understand.
    // Preserve those rows on disk without treating them as authorization.
    private func read() throws -> (receipts: [Receipt], unknown: [Any]) {
        do {
            let data = try Data(contentsOf: file)
            let decoder = JSONDecoder()
            if let values = try? decoder.decode([Receipt].self, from: data) { return (values, []) }
            guard let rows = try JSONSerialization.jsonObject(with: data) as? [Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var values: [Receipt] = [], unknown: [Any] = []
            for row in rows {
                if let value = try? decoder.decode(Receipt.self, from: JSONSerialization.data(withJSONObject: row, options: .fragmentsAllowed)) {
                    values.append(value)
                } else {
                    unknown.append(row)
                }
            }
            return (values, unknown)
        } catch CocoaError.fileReadNoSuchFile { return ([], []) }
        catch { throw SetupError("无法读取模型验证记录，已保留原文件。") }
    }

    private var receipts: [Receipt] {
        let saved = ((try? read().receipts) ?? []).filter { !temporary($0.service) }
        guard let vault else { return saved }
        return saved + vault.session.keys.flatMap { sessionRecords($0) }
    }

    private func update(_ change: (inout [Receipt]) -> Void) throws {
        var (values, unknown) = try read()
        change(&values)
        do {
            var data = try JSONEncoder().encode(values)
            if !unknown.isEmpty, let rows = try JSONSerialization.jsonObject(with: data) as? [Any] {
                data = try JSONSerialization.data(withJSONObject: rows + unknown)
            }
            try data.write(to: file, options: .atomic)
        } catch { throw SetupError("无法保存模型验证记录，请检查磁盘空间和目录权限。") }
    }

    // Pi can rotate OAuth tokens while keeping the provider account unchanged.
    // Where no account identifier is available, fail closed on token rotation.
    private struct Login: Decodable {
        let type, accountId, access, refresh: String?
        let expires: Double?
    }

    func fingerprint(_ service: Service, key: String? = nil) throws -> Data? {
        let identity: String
        if service.oauth {
            guard let id = service.catalog?.provider,
                  let data = try? Data(contentsOf: agent.appendingPathComponent("auth.json")),
                  let accounts = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let row = accounts[id] as? [String: Any],
                  let login = try? JSONDecoder().decode(Login.self, from: JSONSerialization.data(withJSONObject: row)),
                  login.type == "oauth", let access = login.access, !access.isEmpty,
                  let refresh = login.refresh, let expires = login.expires,
                  !refresh.isEmpty || expires > Date().timeIntervalSince1970 * 1000 else { return nil }
            if let account = login.accountId, !account.isEmpty { identity = "account:" + account }
            else { identity = "session:" + (refresh.isEmpty ? access : refresh) }
        } else {
            let token = try key ?? readKey(service.account)
            guard !token.isEmpty else { return nil }
            identity = "key:" + token
        }
        return Data(SHA256.hash(data: Data((service.account + "\0" + identity).utf8)))
    }

    func record(_ service: Service, name: String, verifiedWith fingerprint: Data, newKey: String = "",
                replace custom: ((String, String, Bool) throws -> Void)? = nil) throws {
        let target = storage ?? vault?.storage(for: service.account) ?? .keychain
        func replace(_ account: String, _ value: String, _ replacing: Bool) throws {
            if let custom { try custom(account, value, replacing) }
            else if let vault { try vault.replace(account, with: value, in: target, replacing: replacing) }
            else if value.isEmpty { try Keychain.remove(account) }
            else { try Keychain.save(value, for: account, replacing: replacing) }
        }
        guard !service.oauth && !newKey.isEmpty else {
            return try persist(service, name: name, verifiedWith: fingerprint)
        }
        guard try self.fingerprint(service, key: newKey) == fingerprint else { throw SetupError("凭据已变化，请重新验证。") }
        let previous = try readKey(service.account)
        if previous != newKey { try replace(service.account, newKey, !previous.isEmpty) }
        do {
            try persist(service, name: name, verifiedWith: fingerprint)
        } catch {
            // Do not roll back a concurrent edit from another window.
            if previous != newKey, try readKey(service.account) == newKey { try replace(service.account, previous, true) }
            throw error
        }
    }

    private func persist(_ service: Service, name: String, verifiedWith fingerprint: Data) throws {
        guard try self.fingerprint(service) == fingerprint else { throw SetupError("凭据已变化，请重新验证。") }
        let receipt = Receipt(service: service, providerName: name, fingerprint: fingerprint)
        func add(to values: inout [Receipt]) {
            values.removeAll {
                Account($0.service) == Account(service) && ($0.fingerprint != fingerprint || $0.service.model == service.model)
            }
            values.append(receipt)
        }
        if temporary(service), let vault {
            var rows = sessionRecords(service.account)
            add(to: &rows)
            vault.sessionReceipts[service.account] = try JSONEncoder().encode(rows)
        } else {
            var previous: [Receipt] = []
            try update { previous = $0; add(to: &$0) }
            do {
                if !service.oauth, let storage { try vault?.activate(storage, account: service.account) }
            } catch {
                // Removing the encrypted copy failed. Keep its verification usable.
                try update { $0 = previous }
                throw error
            }
        }
    }

    func forget(account: String, oauth: Bool) throws {
        if !oauth, (storage ?? vault?.storage(for: account)) == .session {
            vault?.sessionReceipts[account] = nil
            return
        }
        try update { $0.removeAll { $0.service.account == account && $0.service.oauth == oauth } }
    }

    // Inspect the backend's stable error keys before localization. A missing model
    // permission does not revoke access to other models on the same account.
    func handleDenial(_ reason: String, for service: Service) {
        switch reason {
        case "认证失败，请检查 API 密钥。", "请重新登录 Pi 模型服务。", "鉴权失败，请检查密钥或重新登录。":
            try? forget(account: service.account, oauth: service.oauth)
        case "没有模型访问权限。":
            if temporary(service) {
                let kept = sessionRecords(service.account).filter { !$0.service.sameModel(as: service) }
                vault?.sessionReceipts[service.account] = try? JSONEncoder().encode(kept)
            } else {
                try? update { $0.removeAll { $0.service.sameModel(as: service) } }
            }
        default: break
        }
    }

    func groups(current: Service) -> [Group] {
        let accounts = Dictionary(grouping: receipts.filter { $0.service.supportedProvider }) { Account($0.service) }
        let valid = accounts.values.flatMap { rows -> [Receipt] in
            guard let first = rows.first, let active = try? fingerprint(first.service) else { return [] }
            return rows.filter { $0.fingerprint == active }
        }
        return Dictionary(grouping: valid) { $0.service.providerID }.compactMap { id, rows -> Group? in
            guard let first = rows.first else { return nil }
            let services = rows.map(\.service).sorted { a, b in
                if a.model != b.model { return a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending }
                if a.oauth != b.oauth { return a.oauth }
                return a.account < b.account
            }
            return Group(id: id, name: ModelProviders.names[id] ?? first.providerName, services: services)
        }.sorted { a, b in
            if a.id == current.providerID { return true }
            if b.id == current.providerID { return false }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    func credential(for service: Service) throws -> String {
        guard service.supportedProvider else { return "" }
        let records = try temporary(service) ? sessionRecords(service.account) : read().receipts
        guard let receipt = records.first(where: { $0.service.sameModel(as: service) }) else { return "" }
        let token = try service.oauth ? "oauth" : readKey(service.account)
        return try fingerprint(service, key: token) == receipt.fingerprint ? token : ""
    }

    // UI refresh must not request an interactive password read. Sending always
    // rechecks the actual credential against its receipt in credential(for:).
    func configured(_ service: Service) -> Bool {
        guard service.supportedProvider else { return false }
        guard !service.oauth, let vault, vault.storage(for: service.account) == .keychain else {
            return allows(service)
        }
        return receipts.contains { $0.service.sameModel(as: service) } && Keychain.contains(service.account)
    }

    func allows(_ service: Service) -> Bool {
        (try? credential(for: service).isEmpty) == false
    }
}
