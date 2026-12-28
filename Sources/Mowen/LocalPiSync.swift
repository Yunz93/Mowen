// SPDX-License-Identifier: MPL-2.0
import ChatCore
import Foundation

struct PiPreference: Codable, Equatable {
    let provider: String
    let model: String
    let thinking: Thinking?

    init?(settings: LocalPi.Object) {
        guard let id = settings["defaultProvider"] as? String, ModelProviders.supports(id),
              let model = settings["defaultModel"] as? String, !model.isEmpty else { return nil }
        provider = id
        self.model = model
        thinking = (settings["defaultThinkingLevel"] as? String).flatMap(Thinking.init)
    }

    static func compatible(_ id: String, _ value: LocalPi.Object) -> Service? {
        guard value["api"] as? String == "openai-completions",
              var url = value["baseUrl"] as? String, !url.isEmpty else { return nil }
        if url.hasSuffix("/") { url.removeLast() }
        if !url.hasSuffix("/chat/completions") { url += "/chat/completions" }
        let service = Service(endpoint: url, model: "")
        return ModelProviders.legacyID(url) == id ? service : nil
    }
}

// Store only preferences and fingerprints, never tokens, server definitions or chat text.
struct PiSyncState: Codable {
    var preference: PiPreference?
    var endpoints: [String: Service] = [:]
    var digests: [String: String] = [:]
    var preferredID: String? {
        guard let id = preference?.provider, ModelProviders.supports(id) else { return nil }
        if let endpoint = endpoints[id], ModelProviders.legacyID(endpoint.endpoint) != id { return nil }
        return id
    }

    static func file(_ runtime: PiRuntime) -> URL { runtime.parent.appendingPathComponent("local-pi-sync.json") }

    static func read(_ runtime: PiRuntime) throws -> Self {
        let url = file(runtime)
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: WorkspaceFiles.data(url, root: runtime.parent, limit: 4 << 20))
    }
}

@MainActor
final class LocalPiSync {
    let source: LocalPi
    let store: ChatStore
    let storage: KeyStorage?
    let readKey: ((String) throws -> String)?
    let saveKey: ((String, String, Bool) throws -> Void)?
    private var runtime: PiRuntime { store.installer }
    private var conflict: SetupError { SetupError("墨问中已有不同内容，已保留。") }
    private var invalid: SetupError { SetupError("来源已变动或格式不受支持。") }

    init(_ source: LocalPi, store: ChatStore, storage: KeyStorage? = nil,
         readKey: ((String) throws -> String)? = nil, saveKey: ((String, String, Bool) throws -> Void)? = nil) {
        self.storage = storage
        self.source = source
        self.store = store
        self.readKey = readKey
        self.saveKey = saveKey
    }

    func apply(_ item: LocalPi.Item, catalog: PiCatalog?) async throws -> Bool {
        let app = runtime.parent.resolvingSymlinksInPath().path + "/"
        let input = source.root.resolvingSymlinksInPath().path + "/"
        guard !store.locked, !store.busy, !app.hasPrefix(input), !input.hasPrefix(app),
              runtime.agent.resolvingSymlinksInPath().path == app + "Agent" else { throw invalid }
        let source = source
        switch item.kind {
        case .history:
            let history = try await Task.detached { try source.history(item.path) }.value
            try Task.checkCancellation()
            guard history.origin == item.key else { throw invalid }
            if let old = store.library.chats.first(where: { $0.piOrigin == history.origin }),
               old.messages.map(\.text) == history.turns.flatMap({ $0 }) { return false }
            try store.importHistory(origin: history.origin, name: history.title, updated: history.updated, turns: history.turns)
            return true
        case .plugin, .skill:
            let runtime = runtime
            let task = Task.detached { try source.stage(item, in: runtime) }
            let resource = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
            var committed = false
            defer {
                if !committed { try? FileManager.default.removeItem(at: runtime.parent.appendingPathComponent("Resources/" + resource.id.uuidString)) }
            }
            try Task.checkCancellation()
            committed = try runtime.registerSnapshot(resource)
            return committed
        default: break
        }
        var state = try PiSyncState.read(runtime)
        let key = source.identity(item)
        // Only update entries whose destination still matches our previous write.
        func shouldWrite(_ current: Data?, _ proposed: Data) throws -> Bool {
            if let current {
                if current == proposed { return false }
                guard state.digests[key] == LocalPi.hash(current) else { throw conflict }
            }
            state.digests[key] = LocalPi.hash(proposed)
            return true
        }
        func encoded(_ value: Any) throws -> Data {
            try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        }
        func custom() throws -> LocalPi.Object {
            guard let config = (try source.json("models.json")["providers"] as? [String: LocalPi.Object])?[item.key],
                  let service = PiPreference.compatible(item.key, config), service.endpoint == item.detail else { throw invalid }
            state.endpoints[item.key] = service
            return config
        }
        switch item.kind {
        case .models:
            if item.path == "models.json" {
                let previous = state.endpoints[item.key]
                _ = try custom()
                if previous == state.endpoints[item.key] { return false }
            } else {
                guard let preference = PiPreference(settings: try source.json(item.path)),
                      preference.provider == item.name, preference.model == item.detail else { throw invalid }
                if state.preference == preference { return false }
                state.preference = preference
            }
        case .credential:
            guard ModelProviders.supports(item.key) else { throw invalid }
            var account = "pi:" + item.key
            let login: LocalPi.Object
            if item.path == "models.json" {
                let config = try custom()
                if let key = config["apiKey"] as? String {
                    login = ["type": "api_key", "key": key]
                } else {
                    guard config["apiKey"] == nil, let entry = try source.json("auth.json")[item.key] as? LocalPi.Object,
                          entry["type"] as? String == "api_key" else { throw invalid }
                    login = entry
                }
                account = item.detail
            } else {
                guard item.path == "auth.json",
                      try !source.exists("models.json") || (source.json("models.json")["providers"] as? LocalPi.Object)?[item.key] == nil,
                      let stored = try source.json(item.path)[item.key] as? LocalPi.Object,
                      let vendor = catalog?.providers.first(where: { $0.id == item.key }),
                      (stored["type"] as? String == "oauth" ? vendor.oauth : vendor.apiKey) else { throw invalid }
                login = stored
            }
            if login["type"] as? String == "oauth" {
                guard item.detail == "OAuth", let access = login["access"] as? String, !access.isEmpty,
                      let refresh = login["refresh"] as? String, let expires = login["expires"] as? Double,
                      !refresh.isEmpty || expires > Date().timeIntervalSince1970 * 1000 else { throw invalid }
                try FileManager.default.createDirectory(at: runtime.agent, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                // Pi uses proper-lockfile's directory lock during OAuth refresh.
                let lock = runtime.agent.appendingPathComponent("auth.json.lock")
                try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: lock) }
                let agent = LocalPi(root: runtime.agent)
                var logins = agent.exists("auth.json") ? try agent.json("auth.json") : [:]
                guard try shouldWrite(logins[item.key].map(encoded), encoded(login)) else { return false }
                logins[item.key] = login
                let url = runtime.agent.appendingPathComponent("auth.json")
                try encoded(logins).write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                store.setSignedIn(true, provider: item.key)
            } else {
                guard item.detail != "OAuth", login["type"] as? String == "api_key",
                      let token = login["key"] as? String, !token.isEmpty, token.utf8.count <= 4096,
                      !token.hasPrefix("!"), !token.hasPrefix("$"), !token.contains(where: \.isWhitespace),
                      token.range(of: #"^[A-Z_][A-Z0-9_]*$"#, options: .regularExpression) == nil else {
                    throw SetupError("仅支持直接保存的密钥，已跳过命令或环境变量。")
                }
                let vault = store.vault
                let target = storage ?? vault.storage(for: account)
                if target == .keychain && vault.contains(account) { throw conflict }
                let current = try readKey?(account) ?? vault.token(account, in: target)
                if target == .session {
                    guard current.isEmpty || current == token else { throw conflict }
                    guard current != token else { return false }
                    vault.session[account] = token
                    return true
                }
                guard try shouldWrite(current.isEmpty ? nil : Data(current.utf8), Data(token.utf8)) else { return false }
                if let saveKey { try saveKey(token, account, !current.isEmpty) }
                else {
                    try vault.replace(account, with: token, in: target, replacing: !current.isEmpty)
                    try vault.activate(target, account: account)
                }
            }
        case .mcp:
            guard var server = (try source.json(item.path)["mcpServers"] as? [String: LocalPi.Object])?[item.key],
                  try LocalPi.revision(server) == item.revision,
                  server["disabled"] as? Bool != true, server["enabled"] as? Bool != false else { throw invalid }
            server["exposure"] = "direct"
            var config = try LocalPi.object(Data(runtime.mcpText().utf8))
            guard var servers = config["mcpServers"] as? [String: LocalPi.Object] else { throw invalid }
            // A local grant is not part of the imported command or its sync fingerprint.
            server.removeValue(forKey: "enabled")
            server.removeValue(forKey: "disabled")
            var previous = servers[item.key]
            previous?.removeValue(forKey: "enabled")
            previous?.removeValue(forKey: "disabled")
            guard try shouldWrite(try previous.map(encoded), encoded(server)) else { return false }
            server["enabled"] = false
            servers[item.key] = server
            config["mcpServers"] = servers
            try runtime.saveMCP(String(decoding: encoded(config), as: UTF8.self))
        case .prompt:
            guard var body = String(data: try source.data(item.path, limit: 128 << 10), encoding: .utf8) else { throw invalid }
            body = body.replacingOccurrences(of: "\r\n", with: "\n")
            if body.hasPrefix("---\n"), let end = body.range(of: "\n---\n") { body = String(body[end.upperBound...]) }
            let old = store.prompts.personal.first { $0.title.caseInsensitiveCompare(item.name) == .orderedSame }
            guard try shouldWrite(old.map { Data($0.body.utf8) }, Data(body.utf8)) else { return false }
            try store.prompts.save(old, title: item.name, body: body, project: nil)
        default: throw invalid
        }
        try JSONEncoder().encode(state).write(to: PiSyncState.file(runtime), options: .atomic)
        return true
    }
}
