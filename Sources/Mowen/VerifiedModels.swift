// SPDX-License-Identifier: MPL-2.0
import ChatCore
import CryptoKit
import Foundation

// The chat history contains defaults and previous selections, not proof of access.
// A receipt belongs to one credential, one transport and one model.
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
            services.first { $0 == current }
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
    private let readKey: (String) throws -> String

    init(_ runtime: PiRuntime, readKey: @escaping (String) throws -> String = Keychain.read) {
        agent = runtime.agent
        file = agent.deletingLastPathComponent().appendingPathComponent("verified-models.json")
        self.readKey = readKey
    }

    private var receipts: [Receipt] {
        guard let data = try? Data(contentsOf: file),
              let values = try? JSONDecoder().decode([Receipt].self, from: data) else { return [] }
        return values
    }

    private func save(_ values: [Receipt]) throws {
        try JSONEncoder().encode(values).write(to: file, options: .atomic)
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
                  let login = try? JSONDecoder().decode([String: Login].self, from: data)[id],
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

    func record(_ service: Service, name: String, verifiedWith fingerprint: Data) throws {
        guard try self.fingerprint(service) == fingerprint else { throw SetupError("凭据已变化，请重新验证。") }
        var values = receipts.filter {
            Account($0.service) != Account(service) || ($0.fingerprint == fingerprint && $0.service.model != service.model)
        }
        values.append(Receipt(service: service, providerName: name, fingerprint: fingerprint))
        try save(values)
    }

    func forget(account: String, oauth: Bool) throws {
        try save(receipts.filter { $0.service.account != account || $0.service.oauth != oauth })
    }

    // Inspect the backend's stable error keys before localization. A missing model
    // permission does not revoke access to other models on the same account.
    func handleDenial(_ reason: String, for service: Service) {
        switch reason {
        case "认证失败，请检查 API 密钥。", "请重新登录 Pi 模型服务。", "鉴权失败，请检查密钥或重新登录。":
            try? forget(account: service.account, oauth: service.oauth)
        case "没有模型访问权限。":
            try? save(receipts.filter { $0.service != service })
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
        guard service.supportedProvider, let receipt = receipts.first(where: { $0.service == service }) else { return "" }
        let token = try service.oauth ? "oauth" : readKey(service.account)
        return try fingerprint(service, key: token) == receipt.fingerprint ? token : ""
    }

    func allows(_ service: Service) -> Bool {
        (try? credential(for: service).isEmpty) == false
    }
}
