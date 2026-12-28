// SPDX-License-Identifier: MPL-2.0
import ChatCore
import CryptoKit
import Foundation

// Discovery never executes the user's pi, shell, package manager or credential helpers.
struct LocalPi: Sendable {
    typealias Object = [String: Any]
    enum Kind: String, CaseIterable, Sendable {
        case models = "模型偏好", credential = "授权信息", skill = "技能", prompt = "提示模板"
        case plugin = "插件", mcp = "MCP", history = "历史会话"
    }
    struct Item: Identifiable, Sendable {
        let kind: Kind
        let name: String
        let path: String
        var key = ""
        var detail = ""
        var revision: String?
        var id: String { kind.rawValue + "\0" + path + "\0" + key }
    }
    struct Index: Sendable {
        var items: [Item] = []
        var skipped = 0
        var integratedMCP = false
    }
    let root: URL
    static var standard: LocalPi {
        let custom = ProcessInfo.processInfo.environment["PI_CODING_AGENT_DIR"] ?? ""
        let path = (custom as NSString).expandingTildeInPath
        return LocalPi(root: path.hasPrefix("/") ? URL(fileURLWithPath: path) :
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pi/agent"))
    }

    func identity(_ item: Item) -> String {
        Self.hash(Data((root.resolvingSymlinksInPath().path + "\0" + item.id).utf8))
    }

    var detected: Bool {
        ["settings.json", "auth.json", "models.json", "mcp.json", "sessions", "skills", "extensions", "prompts"]
            .contains { exists($0) }
    }
    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    func data(_ path: String, limit: Int = 4 << 20) throws -> Data {
        try WorkspaceFiles.data(root.appendingPathComponent(path), root: root, limit: limit)
    }

    static func object(_ data: Data) throws -> Object {
        guard let value = try JSONSerialization.jsonObject(with: data) as? Object else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }

    func json(_ path: String) throws -> Object { try Self.object(data(path)) }

    static func hash(_ data: Data) -> String {
        Data(SHA256.hash(data: data)).base64EncodedString()
    }

    func children(_ path: String) throws -> [String] {
        guard exists(path) else { return [] }
        let dir = root.appendingPathComponent(path)
        guard try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw CocoaError(.fileReadNoPermission)
        }
        return try WorkspaceFiles.children(of: dir, root: root)
            .filter { !$0.lastPathComponent.hasPrefix(".") }.map { path + "/" + $0.lastPathComponent }
    }

    static func revision(_ server: Object) throws -> String {
        hash(try JSONSerialization.data(withJSONObject: server, options: [.sortedKeys]))
    }

    func scan(skillSource: String? = nil) throws -> Index {
        var result = Index()
        var seen = Set<String>()
        func add(_ item: Item) {
            if let skillSource, item.kind != .skill || identity(item) != skillSource { return }
            if seen.insert(item.id).inserted { result.items.append(item) }
        }
        func read(_ path: String) -> Object {
            guard exists(path) else { return [:] }
            do { return try json(path) } catch { result.skipped += 1; return [:] }
        }
        let settings = read("settings.json")
        if skillSource == nil {
            let custom = read("models.json")["providers"] as? [String: Object] ?? [:]
            if let preference = PiPreference(settings: settings),
               custom[preference.provider].map({ PiPreference.compatible(preference.provider, $0) != nil }) ?? true {
                add(Item(kind: .models, name: preference.provider, path: "settings.json", detail: preference.model))
            }
            for key in custom.keys.sorted() {
                guard let provider = custom[key], let service = PiPreference.compatible(key, provider) else {
                    result.skipped += 1; continue
                }
                add(Item(kind: .models, name: key, path: "models.json", key: key, detail: service.endpoint))
                if provider["apiKey"] is String {
                    add(Item(kind: .credential, name: key, path: "models.json", key: key, detail: service.endpoint))
                }
            }
            let auth = read("auth.json")
            for key in auth.keys.sorted() {
                if let provider = custom[key] {
                    if let service = PiPreference.compatible(key, provider), provider["apiKey"] == nil,
                       (auth[key] as? Object)?["type"] as? String == "api_key" {
                        add(Item(kind: .credential, name: key, path: "models.json", key: key, detail: service.endpoint))
                    } else { result.skipped += 1 }
                    continue
                }
                guard ModelProviders.supports(key), let entry = auth[key] as? Object, let type = entry["type"] as? String,
                      ["api_key", "oauth"].contains(type) else {
                    result.skipped += 1; continue
                }
                add(Item(kind: .credential, name: key, path: "auth.json", key: key,
                         detail: type == "oauth" ? "OAuth" : tr("API 密钥")))
            }
            let servers = read("mcp.json")["mcpServers"] as? [String: Object]
            if exists("mcp.json"), servers == nil { result.skipped += 1 }
            for (name, server) in (servers ?? [:]).sorted(by: { $0.key < $1.key }) {
                let label = (server["command"] as? String).map { ($0 as NSString).lastPathComponent }
                    ?? (server["url"] as? String).flatMap { URL(string: $0)?.host }
                add(Item(kind: .mcp, name: name, path: "mcp.json", key: name, detail: label ?? "",
                         revision: try Self.revision(server)))
            }
        }
        func collect(_ path: String, kind: Kind, depth: Int = 0) throws {
            try Task.checkCancellation()
            guard depth < 12 else { result.skipped += 1; return }
            let url = root.appendingPathComponent(path)
            if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                if url.lastPathComponent == "node_modules" { return }
                if kind == .skill && exists(path + "/SKILL.md") {
                    add(Item(kind: .skill, name: url.lastPathComponent, path: path + "/SKILL.md"))
                } else if kind == .plugin && (exists(path + "/index.ts") || exists(path + "/index.js") || exists(path + "/package.json")) {
                    add(Item(kind: .plugin, name: url.lastPathComponent, path: path))
                } else {
                    for child in try children(path) { try collect(child, kind: kind, depth: depth + 1) }
                }
            } else if kind == .history && url.pathExtension == "jsonl" {
                do {
                    let session = try history(path)
                    add(Item(kind: kind, name: session.title, path: path, key: session.origin,
                             detail: tr("%@ 轮", String(session.turns.count))))
                } catch { result.skipped += 1 }
            } else if (kind == .prompt && url.pathExtension == "md") ||
                        (kind == .plugin && ["js","ts","mjs"].contains(url.pathExtension)) ||
                        (kind == .skill && url.lastPathComponent == "SKILL.md") {
                let label = kind == .skill ? url.deletingLastPathComponent() : url.deletingPathExtension()
                add(Item(kind: kind, name: label.lastPathComponent, path: path))
            }
        }
        func inspect(_ path: String, kind: Kind) {
            do { try collect(path, kind: kind) } catch { result.skipped += 1 }
        }
        for (folder, kind) in [("skills", Kind.skill), ("extensions", .plugin), ("prompts", .prompt), ("sessions", .history)] {
            if skillSource != nil && kind != .skill { continue }
            if exists(folder) {
                do { for path in try children(folder) { inspect(path, kind: kind) } }
                catch { result.skipped += 1 }
            }
            for setting in settings[folder] as? [String] ?? [] {
                if let path = relative(setting) { inspect(path, kind: kind) } else { result.skipped += 1 }
            }
        }
        for spec in settings["packages"] as? [Any] ?? [] {
            guard let source = (spec as? String) ?? (spec as? Object)?["source"] as? String,
                  let path = packagePath(source), let manifest = try? json(path + "/package.json"),
                  let name = manifest["name"] as? String, Self.validPackage(name) else {
                result.skipped += 1; continue
            }
            if name == "pi-mcp-adapter" { result.integratedMCP = true; continue }
            let pi = manifest["pi"] as? Object ?? [:]
            let filters = spec as? Object
            if filters?["extensions"] == nil && (pi["extensions"] != nil || exists(path + "/extensions")) {
                add(Item(kind: .plugin, name: name, path: path, detail: manifest["version"] as? String ?? ""))
            }
            for (folder, kind) in [("skills", Kind.skill), ("prompts", .prompt)] where filters?[folder] == nil {
                if skillSource != nil && kind != .skill { continue }
                for sub in pi[folder] as? [String] ?? [folder] {
                    let file = path + "/" + sub
                    if exists(file), let clean = relative(file), clean.hasPrefix(path + "/") { inspect(clean, kind: kind) }
                }
            }
        }
        try Task.checkCancellation()
        return result
    }

    func relative(_ value: String) -> String? {
        let dir = root.resolvingSymlinksInPath().path + "/"
        let expanded = (value as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : root.appendingPathComponent(expanded)
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard path.hasPrefix(dir), path.count > dir.count else { return nil }
        return String(path.dropFirst(dir.count))
    }

    private func packagePath(_ source: String) -> String? {
        if source.hasPrefix("npm:") {
            var name = String(source.dropFirst(4))
            if let i = name.lastIndex(of: "@"), i > name.startIndex { name = String(name[..<i]) }
            guard Self.validPackage(name) else { return nil }
            return "npm/node_modules/" + name
        }
        if source.hasPrefix("git:") || source.hasPrefix("https://") {
            var address = source.hasPrefix("git:") ? String(source.dropFirst(4)) : source
            if !address.hasPrefix("https://") { address = "https://" + address }
            guard let url = URL(string: address), let host = url.host else { return nil }
            var path = url.path
            if path.hasSuffix(".git") { path.removeLast(4) }
            return relative("git/" + host + path)
        }
        return relative(source)
    }

    static func validPackage(_ name: String) -> Bool {
        name.range(of: #"^(?:@[a-z0-9][a-z0-9_.-]*/)?[a-z0-9][a-z0-9_.-]*\z"#, options: .regularExpression) != nil
    }
}
