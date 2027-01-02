// SPDX-License-Identifier: MPL-2.0
import Foundation

/// A single SKILL.md, independent of the package that may have installed it.
package struct AgentSkill: Identifiable, Sendable {
    package let name: String
    package let summary: String
    package let source: String
    package let file: URL
    package let resource: PiResource?
    package var id: String { name.lowercased() }

    package static let installationRoots = [".agents/skills", ".pi/agent/skills", ".codex/skills", ".claude/skills"]

    // Never bind a Pi package or an unrelated same-name folder to a global CLI record.
    package func globalInstallation(in home: URL) -> String? {
        guard resource == nil, localDirectory != nil else { return nil }
        let directory = file.deletingLastPathComponent()
        return Self.installationRoots.map { $0 + "/" + directory.lastPathComponent }.first {
            home.appendingPathComponent($0).path == directory.path && directory.resolvingSymlinksInPath().path == directory.path
        }
    }

    fileprivate var mozi: MoziSkill.Installation?
    package var isBuiltInMozi: Bool { mozi != nil }
    fileprivate let root: URL
    fileprivate let localDirectory: URL?

    fileprivate init?(file: URL, root: URL, source: String, localDirectory: URL? = nil, resource: PiResource? = nil) {
        guard let prefix = try? Self.prefix(file, root: root) else { return nil }
        let header = Self.header(prefix)
        guard let name = header["name"], !name.isEmpty, name.count <= 128,
              let summary = header["description"], !summary.isEmpty else { return nil }
        self.file = file
        self.root = root
        self.localDirectory = localDirectory
        self.resource = resource
        self.source = source
        self.name = name
        self.summary = summary
    }

    // Read only the front matter prefix during discovery. Never follow a linked SKILL.md.
    private static func prefix(_ file: URL, root: URL) throws -> Data {
        try WorkspaceFiles.validate(file, root: root)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return try handle.read(upToCount: 16 * 1024) ?? Data()
    }

    package static func documentName(_ bytes: Data) -> String? {
        header(Data(bytes.prefix(16 * 1024)))["name"]
    }

    package static func validDocument(_ bytes: Data) -> Bool {
        let fields = header(Data(bytes.prefix(16 * 1024)))
        guard let name = fields["name"], !name.isEmpty, name.count <= 128,
              let summary = fields["description"], !summary.isEmpty else { return false }
        return String(data: bytes, encoding: .utf8) != nil
    }

    fileprivate static func header(_ bytes: Data) -> [String: String] {
        let lines = String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard lines.first == "---" else { return [:] }
        var fields: [String: String] = [:]
        var multiline = false
        for line in lines.dropFirst() {
            if line == "---" || line == "..." { return fields }
            if line.first?.isWhitespace == true {
                if multiline {
                    let part = line.trimmingCharacters(in: .whitespaces)
                    if !part.isEmpty {
                        let separator = fields["description"] == "" ? "" : " "
                        fields["description", default: ""] += separator + part
                    }
                }
                continue
            }
            multiline = false
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon])
            guard key == "name" || key == "description" else { continue }
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            multiline = key == "description" && (value.isEmpty || value.hasPrefix(">") || value.hasPrefix("|"))
            if value.count >= 2, value.first == value.last, value.first == "\"" || value.first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            fields[key] = multiline ? "" : value
        }
        return [:]
    }
}

package extension PiRuntime {
    /// Prefer shared installations over provider-specific mirrors, then managed Pi copies.
    func agentSkills(home: URL = FileManager.default.homeDirectoryForCurrentUser, project: UUID? = nil) throws -> [AgentSkill] {
        let paths = AgentSkill.installationRoots
        let roots = paths.map { home.appendingPathComponent($0, isDirectory: true).resolvingSymlinksInPath() }
        var seen = Set<String>()
        var skills: [String: AgentSkill] = [:]
        func include(_ file: URL, root: URL, source: String, directory: URL? = nil, resource: PiResource? = nil) {
            guard seen.insert(file.path).inserted,
                  let skill = AgentSkill(file: file, root: root, source: source, localDirectory: directory, resource: resource),
                  skills[skill.id] == nil else { return }
            skills[skill.id] = skill
        }

        for (index, folder) in roots.enumerated() {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }
            for entry in entries.sorted(by: { $0.path < $1.path }) {
                try Task.checkCancellation()
                let directory = entry.resolvingSymlinksInPath()
                // Installers often link one skill into several clients. Only accept
                // links into another known installation, never an arbitrary folder.
                guard let root = roots.first(where: { directory.deletingLastPathComponent().path == $0.path }),
                      !directory.lastPathComponent.hasPrefix(".") else { continue }
                include(directory.appendingPathComponent("SKILL.md"), root: root,
                        source: "~/" + paths[index], directory: entry)
            }
        }
        let managed = parent.appendingPathComponent("Resources").resolvingSymlinksInPath()
        // A broken package index cannot enable a package or hide local installations.
        for (file, item) in (try? managedSkillFiles(project)) ?? [] {
            try Task.checkCancellation()
            include(file, root: managed, source: "Pi", resource: item)
        }
        // Explicit installations (including Pi packages) retain priority.
        if skills["mozi"] == nil, let installation = moziSkill?.detect(),
           var skill = AgentSkill(file: installation.file, root: installation.resources,
                                  source: tr("墨问内置 · 墨知 ") + installation.version.value),
           skill.name == "mozi" {
            skill.mozi = installation
            skills[skill.id] = skill
        }
        return skills.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func managedSkillFiles(_ project: UUID?) throws -> [(URL, PiResource)] {
        try resources().filter { $0.scope.allows(project) && $0.hasSkills }.flatMap { item in
            skillFiles(in: item).map { ($0, item) }
        }
    }

    internal func skillFiles(in item: PiResource) -> [URL] {
        let root = parent.appendingPathComponent("Resources").resolvingSymlinksInPath()
        let base = root.appendingPathComponent(item.id.uuidString).resolvingSymlinksInPath()
        guard item.hasSkills, base.deletingLastPathComponent().path == root.path else { return [] }
        let path = item.relativePath ?? (item.npm ? "node_modules/" + item.name : "")
        let folder = base.appendingPathComponent(path).resolvingSymlinksInPath()
        guard folder.path == base.path || folder.path.hasPrefix(base.path + "/") else { return [] }
        return WorkspaceFiles.paths(at: folder, query: "SKILL.md").filter {
            !$0.hasDirectoryPath && $0.lastPathComponent == "SKILL.md"
        }
    }

    internal func containsSkill(_ name: String, in item: PiResource) -> Bool {
        let base = parent.appendingPathComponent("Resources/" + item.id.uuidString)
        return skillFiles(in: item).contains { file in
            guard let bytes = try? WorkspaceFiles.data(file, root: base, limit: 128 * 1024) else { return false }
            return AgentSkill.validDocument(bytes) && AgentSkill.header(bytes)["name"] == name
        }
    }

    func skillReference(_ skill: AgentSkill, project: UUID? = nil) throws -> Attachment {
        if let installation = skill.mozi {
            guard moziSkill?.detect() == installation, skill.file == installation.file else {
                throw SetupError("技能已停用或更新。")
            }
        } else if let entry = skill.localDirectory {
            guard entry.resolvingSymlinksInPath().path == skill.file.deletingLastPathComponent().path,
                  skill.root.resolvingSymlinksInPath().path == skill.root.path else {
                throw SetupError("技能已停用或更新。")
            }
        } else {
            guard try managedSkillFiles(project).contains(where: { $0.0 == skill.file && $0.1.id == skill.resource?.id })
            else { throw SetupError("技能已停用或更新。") }
        }
        let bytes = try WorkspaceFiles.data(skill.file, root: skill.root, limit: 128 * 1024)
        guard AgentSkill.header(bytes)["name"] == skill.name else { throw SetupError("技能已停用或更新。") }
        guard let text = String(data: bytes, encoding: .utf8) else { throw SetupError("技能内容无效。") }
        return try Attachment(name: tr("技能 · ") + skill.name, text: skill.mozi?.render(text) ?? text)
    }
}

extension PiRuntime {
    func documents(for bot: BotProfile, project: UUID?, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> [String: String] {
        guard let pins = bot.capability?.bindings, !pins.isEmpty else { return [:] }
        let catalog = try agentSkills(home: home, project: project)
        var result = [String: String]()
        for pin in pins {
            guard let skill = catalog.first(where: { $0.name == pin.name }) else {
                throw SetupError("「\(bot.name)」的技能「\(pin.name)」在当前范围不可用。请重新绑定或切换 Bot。")
            }
            let text = try skillReference(skill, project: project).text
            guard try SkillBinding(skill: skill, text: text).digest == pin.digest else {
                throw SetupError("技能「\(pin.name)」已变化，请在 Bot 管理中重新绑定，再重新选择 Bot。")
            }
            result[pin.name] = text
        }
        return result
    }
}
