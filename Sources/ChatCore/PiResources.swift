// SPDX-License-Identifier: MPL-2.0
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

package struct PackageInfo: Codable, Identifiable {
    package let name: String
    package let version: String
    package let description: String?
    package var id: String { name }

    static func validName(_ value: String) -> Bool {
        value.utf8.count <= 214 &&
        value.range(of: #"^(?:@[a-z0-9][a-z0-9_.-]*/)?[a-z0-9][a-z0-9_.-]*\z"#, options: .regularExpression) != nil
    }

    static func validVersion(_ value: String) -> Bool {
        value.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+\z"#, options: .regularExpression) != nil
    }

    static func load(_ directory: URL) throws -> Self {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: directory.appendingPathComponent("package.json")))
    }

    private static func fetch<T: Decodable>(_ url: URL) async throws -> T {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 20))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SetupError("无法读取 npm 目录。") }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func latest(_ name: String) async throws -> Self {
        guard validName(name),
              let url = URL(string: "https://registry.npmjs.org/" + name.replacingOccurrences(of: "/", with: "%2F") + "/latest")
        else { throw SetupError("请填写有效的 npm 包名。") }
        let info: Self = try await fetch(url)
        guard info.name == name, validVersion(info.version) else { throw SetupError("包名称或版本不匹配。") }
        return info
    }

    package static func search(_ query: String) async throws -> [Self] {
        struct Results: Decodable {
            struct Entry: Decodable { let package: PackageInfo }
            let objects: [Entry]
        }
        var url = URLComponents(string: "https://registry.npmjs.org/-/v1/search")!
        url.queryItems = [.init(name: "text", value: "keywords:pi-package " + query), .init(name: "size", value: "20")]
        let results: Results = try await fetch(url.url!)
        return results.objects.map(\.package).filter { validName($0.name) && validVersion($0.version) }
    }
}

package struct PiResource: Codable, Identifiable, Equatable, Sendable {
    package let id: UUID
    package let name: String
    package let version: String
    package let kind: String
    package let npm: Bool
    package let source: String
    package var enabled: Bool
    package var projectIDs: Set<UUID>?

    package var scope: ExtensionScope { ExtensionScope(enabled: enabled, projects: projectIDs) }
    package var relativePath: String?
    package var git: Bool?
    package var piSource: String?
    package var piDigest: String?

    package var hasPlugin: Bool { kind == "插件" || kind == "插件与技能" }
    var hasSkills: Bool { kind == "技能" || kind == "插件与技能" }
}

extension PiResource {
    package init(snapshot: UUID, name: String, kind: String, version: String,
                 path: String?, source: String, digest: String) {
        self.init(id: snapshot, name: name, version: version, kind: kind, npm: false, source: "",
                  enabled: kind == "技能", relativePath: path, piSource: source, piDigest: digest)
    }
}

extension PiRuntime {
    private var index: URL { parent.appendingPathComponent("resources.json") }

    package func resources() throws -> [PiResource] {
        guard FileManager.default.fileExists(atPath: index.path) else { return [] }
        return try JSONDecoder().decode([PiResource].self, from: Data(contentsOf: index))
    }

    private func save(_ items: [PiResource]) throws {
        try JSONEncoder().encode(items).write(to: index, options: .atomic)
    }

    package func registerSnapshot(_ item: PiResource) throws -> Bool {
        var list = try resources()
        var snapshot = item
        if let index = list.firstIndex(where: { $0.piSource == item.piSource }) {
            guard list[index].piDigest != item.piDigest else { return false }
            // Keep a local opt-out. Updated plugin code still requires fresh approval.
            snapshot.projectIDs = list[index].projectIDs
            if !list[index].enabled { snapshot.enabled = false }
            list.remove(at: index)
        }
        // One Pi package can export a plugin and an independently selected namesake skill.
        let collision = list.contains { existing in
            existing.name == item.name && ((existing.hasPlugin && item.hasPlugin) ||
                                           (existing.hasSkills && item.hasSkills))
        }
        guard !collision else { throw SetupError("已有同名资源，已保留。") }
        try save(list + [snapshot])
        return true
    }

    package func setScope(_ scope: ExtensionScope, for item: PiResource) throws {
        var list = try resources()
        guard let i = list.firstIndex(where: { $0.id == item.id }), list[i].scope == item.scope else {
            throw SetupError("资源已变动，请刷新。")
        }
        list[i].enabled = scope.enabled
        list[i].projectIDs = scope.projects
        try save(list)
    }

    package func toggle(_ item: PiResource, remove: Bool = false) throws {
        var list = try resources()
        guard let i = list.firstIndex(where: { $0.id == item.id }) else { throw SetupError("资源已变动，请刷新。") }
        if remove { list.remove(at: i) } else { list[i].enabled.toggle() }
        try save(list)
    }

    // Immutable copies: a failed install never changes the index used by the agent.
    package func add(local: URL? = nil, npm: PackageInfo? = nil, git: String? = nil,
                     replacing old: PiResource? = nil, requiredSkill: String? = nil) async throws {
        let fm = FileManager.default
        let id = UUID()
        let base = parent.appendingPathComponent("Resources").appendingPathComponent(id.uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var committed = false
        defer { if !committed { try? fm.removeItem(at: base) } }
        var item: PiResource
        if let local {
            let skill = local.lastPathComponent == "SKILL.md"
            guard skill || ["js","ts"].contains(local.pathExtension) else {
                throw SetupError("请选择 SKILL.md 或单文件 JS / TS 插件。")
            }
            let contents = try skill ? WorkspaceFiles.data(local, root: local.deletingLastPathComponent(), limit: 128 * 1024)
                                     : Data(contentsOf: local)
            guard !contents.isEmpty, contents.count <= 2_000_000, String(data: contents, encoding: .utf8) != nil else {
                throw SetupError("请检查资源编码与大小。")
            }
            let name = skill ? local.deletingLastPathComponent().lastPathComponent : local.lastPathComponent
            if skill && !AgentSkill.validDocument(contents) {
                throw SetupError("技能缺少 name 或 description。")
            }
            guard !["",".","..","/"].contains(name) else { throw SetupError("资源名称无效。") }
            let directory = base.appendingPathComponent(skill ? "skills/" + name : "extensions")
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try contents.write(to: directory.appendingPathComponent(local.lastPathComponent))
            item = PiResource(id: id, name: name, version: "本地", kind: skill ? "技能" : "插件",
                              npm: false, source: local.path, enabled: old?.enabled ?? true)
        } else {
            let spec: String
            if let npm, PackageInfo.validName(npm.name), PackageInfo.validVersion(npm.version) {
                spec = "npm:" + npm.name + "@" + npm.version
            } else if let git, let url = URL(string: git), url.scheme == "https", url.host != nil,
                      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil {
                spec = "git:" + git
            } else { throw SetupError("请输入有效的 npm 包名或 Git HTTPS 地址。") }
            struct Location: Decodable { let path: String }
            let data = try await run("install", spec, directory: base)
            let relative = try JSONDecoder().decode(Location.self, from: data).path
            let path = base.appendingPathComponent(relative)
            let manifest = try PackageInfo.load(path)
            let manifestData = try Data(contentsOf: path.appendingPathComponent("package.json"))
            let json = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any]
            let pi = json?["pi"] as? [String: Any]
            func has(_ key: String) -> Bool {
                (pi?[key] as? [String])?.isEmpty == false || fm.fileExists(atPath: path.appendingPathComponent(key).path)
            }
            guard npm == nil || (manifest.name == npm?.name && manifest.version == npm?.version), has("skills") || has("extensions") else {
                throw SetupError("该包没有可加载的 Pi 技能或插件。")
            }
            item = PiResource(id: id, name: manifest.name, version: manifest.version,
                              kind: has("extensions") ? (has("skills") ? "插件与技能" : "插件") : "技能",
                              npm: npm != nil, source: git ?? manifest.name, enabled: old?.enabled ?? true,
                              relativePath: relative, git: git != nil)
        }
        // User code must be authorized after installation or a change of executable bytes.
        if item.hasPlugin { item.enabled = false }
        if let requiredSkill, !containsSkill(requiredSkill, in: item) {
            throw SetupError("新版缺少所选技能，已保留原版本。")
        }
        try Task.checkCancellation()
        var list = try resources()
        if let old {
            guard let i = list.firstIndex(of: old), old.name == item.name else {
                throw SetupError("资源已变动，请重新打开设置。")
            }
            item.projectIDs = list[i].projectIDs
            list[i] = item
        } else {
            guard !list.contains(where: { $0.name == item.name }) else { throw SetupError("已安装此资源，请使用更新。") }
            list.append(item)
        }
        try save(list)
        committed = true
    }

    package func refresh(_ item: PiResource, requiredSkill: String? = nil) async throws {
        guard item.piSource == nil, try resources().contains(item) else { throw SetupError("资源已变动，请刷新。") }
        if item.git == true {
            try await add(git: item.source, replacing: item, requiredSkill: requiredSkill)
        } else if item.npm {
            let info = try await PackageInfo.latest(item.name)
            guard info.version.compare(item.version, options: .numeric) == .orderedDescending else {
                throw SetupError("已是最新版本。")
            }
            try await add(npm: info, replacing: item, requiredSkill: requiredSkill)
        } else {
            try await add(local: URL(fileURLWithPath: item.source), replacing: item, requiredSkill: requiredSkill)
        }
    }
}
