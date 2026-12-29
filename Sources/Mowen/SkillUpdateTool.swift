// SPDX-License-Identifier: MPL-2.0
import ChatCore
import Foundation

extension Notification.Name {
    static let agentSkillsChanged = Notification.Name("MowenAgentSkillsChanged")
}

/// Always use the app's pinned CLI, even if a separately installed Pi engine is active.
struct SkillUpdateTool: Sendable {
    let backups: SkillBackups
    private let runtime: URL
    private var home: URL { backups.home }
    private static let invalid = SetupError("未能验证 Skills CLI 的结果，请重新检查。")

    init(storage: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
         runtime: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Pi")) {
        backups = SkillBackups(home: home.resolvingSymlinksInPath(),
                               root: storage.resolvingSymlinksInPath().appendingPathComponent("SkillBackups"))
        self.runtime = runtime
    }

    enum Status: String, Decodable, Sendable {
        case tracked, untracked, missing, modified, outdated, skipped, failed, updated
        case current = "up_to_date"
    }
    struct Row: Decodable, Sendable {
        let name: String
        let scope: String
        let status: Status
        let source, path, reason, error: String?
        var modified: Bool?

        var displaySource: String? {
            guard let source, source.range(of: #"^[\w.-]+/[\w.-]+$"#, options: .regularExpression) != nil else { return nil }
            return source
        }
        var label: String {
            switch status {
            case .tracked: tr("未检查")
            case .untracked: tr("未受管理")
            case .missing: tr("未安装")
            case .modified: tr("本地修改")
            case .outdated: modified == true ? tr("可更新 · 本地修改") : tr("可更新")
            case .skipped: reason == "Local path" ? tr("本地") : tr("已跳过")
            case .failed: tr("失败")
            case .updated: tr("已更新")
            case .current: tr("已是最新")
            }
        }
        // Do not show arbitrary stderr, source URLs or credential-bearing CLI diagnostics.
        var detail: String? {
            switch status {
            case .failed:
                let problem = error?.lowercased() ?? ""
                if problem.contains("permission") || problem.contains("auth") { return tr("请检查来源的访问权限。") }
                if problem.contains("timeout") || problem.contains("fetch") { return tr("连接来源失败，请检查网络后重试。") }
                return tr("请检查网络、来源地址和访问权限后重试。")
            case .skipped:
                switch reason {
                case "Deleted upstream": return tr("来源已移除该技能，已保留本地版本。")
                case "Local path": return tr("本地路径没有可检查的上游。")
                default: return tr("无法自动更新，请检查原安装来源。")
                }
            default: return nil
            }
        }
    }
    struct Report: Sendable {
        var rows: [String: Row] = [:]
        var paths: [String: String] = [:]
        var fingerprints: [String: Data] = [:]
        var blocked: Set<String> = []
        var available: [String] { paths.keys.filter { rows[$0]?.status == .outdated && !blocked.contains($0) }.sorted() }
    }

    static func safeName(_ name: String) -> Bool {
        name.utf8.count <= 128 && !name.contains(where: { $0.isNewline }) &&
            name.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9._-]*$"#, options: .regularExpression) != nil
    }

    enum Operation: String { case list, check, update }

    static func parse(_ data: Data, code: Int32, operation: Operation, names: [String]) throws -> [Row] {
        guard let rows = try? JSONDecoder().decode([Row].self, from: data),
              rows.allSatisfy({ $0.scope == "global" }) else { throw invalid }
        // `check` returns 1 for ordinary available updates as well as failures.
        let allowed: Set<Status>
        switch operation {
        case .list: allowed = [.tracked, .modified, .missing, .untracked]
        case .check: allowed = [.outdated, .modified, .current, .missing, .failed, .skipped]
        case .update: allowed = [.updated, .current, .failed, .skipped]
        }
        guard rows.allSatisfy({ allowed.contains($0.status) }),
              code == 0 || (code == 1 && rows.contains(where: {
                  $0.status == .failed || (operation == .check && [.outdated, .modified, .missing].contains($0.status))
              })) else { throw invalid }
        if operation != .list {
            guard !names.isEmpty, rows.count == names.count, Set(rows.map(\.name)) == Set(names) else { throw invalid }
        }
        return rows
    }

    func check(_ skills: [AgentSkill]) async throws -> Report {
        var report = Report()
        guard FileManager.default.fileExists(atPath: home.appendingPathComponent(SkillBackups.lock).path) else { return report }
        let lock = try backups.stamp(SkillBackups.lock, in: home)
        let entries = try readLock(home).entries
        let installed = try await run(.list, names: [], in: home)
        for skill in skills {
            guard let path = skill.globalInstallation(in: home), Self.safeName(skill.name),
                  let row = installed.first(where: {
                      $0.name == skill.name && $0.path == home.appendingPathComponent(path).path
                  }) else { continue }
            report.rows[row.name] = row
            guard [.tracked, .modified].contains(row.status), let source = row.source,
                  entries[row.name]?["source"] as? String == source,
                  (path as NSString).lastPathComponent.lowercased() == row.name.lowercased() else { continue }
            report.paths[row.name] = path
        }
        let names = report.paths.keys.sorted()
        guard !names.isEmpty else { return report }
        guard try backups.stamp(SkillBackups.lock, in: home) == lock else { throw SkillBackups.changed }
        let results = try await run(.check, names: names, in: home)
        let records = backups.records()
        for var result in results {
            if result.status == .outdated, let path = report.paths[result.name] {
                if report.rows[result.name]?.status == .modified { result.modified = true }
                do {
                    let current = try backups.stamp(path, in: home)
                    report.fingerprints[path] = current
                    if let last = records.lazy.compactMap({ $0.items.first { $0.path == path } }).first,
                       last.after != current { result.modified = true }
                } catch { report.blocked.insert(result.name) }
            }
            report.rows[result.name] = result
        }
        guard try backups.stamp(SkillBackups.lock, in: home) == lock else { throw SkillBackups.changed }
        report.fingerprints[SkillBackups.lock] = lock
        return report
    }

    func apply(_ preview: Report, selecting names: Set<String>) async throws -> [Row] {
        guard !names.isEmpty, names.isSubset(of: preview.available), names.allSatisfy(Self.safeName) else { throw Self.invalid }
        let paths = preview.paths.filter { names.contains($0.key) }
        let expected = preview.fingerprints.filter { $0.key == SkillBackups.lock || paths.values.contains($0.key) }
        guard expected.count == names.count + 1 else { throw Self.invalid }
        let id = UUID(), stage = backups.folder(id)
        defer {
            if stage.resolvingSymlinksInPath().path == stage.path,
               !FileManager.default.fileExists(atPath: stage.appendingPathComponent("backup.json").path) {
                try? FileManager.default.removeItem(at: stage)
            }
        }
        try backups.prepare(id, expected: expected)
        let results = try await run(.update, names: names.sorted(), in: stage)
        let updated = Set(results.filter { $0.status == .updated }.map(\.name))
        guard !updated.isEmpty else { return results }
        try verifyLock(in: stage, updated: updated)
        // Do not retain partial CLI output or unselected installs in a backup.
        for (name, path) in paths where !updated.contains(name) {
            try? FileManager.default.removeItem(at: stage.appendingPathComponent(path))
        }
        try backups.publish(id, selected: paths.filter { updated.contains($0.key) }, expected: expected)
        return results
    }

    private func readLock(_ base: URL) throws -> (entries: [String: NSDictionary], metadata: NSDictionary) {
        let bytes = try WorkspaceFiles.data(base.appendingPathComponent(SkillBackups.lock), root: base, limit: 8 << 20)
        guard var lock = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let skills = lock.removeValue(forKey: "skills") as? [String: NSDictionary] else { throw Self.invalid }
        return (skills, lock as NSDictionary)
    }

    func verifyLock(in stage: URL, updated: Set<String>) throws {
        let old = try readLock(home), new = try readLock(stage)
        guard !updated.isEmpty, old.metadata == new.metadata, Set(old.entries.keys) == Set(new.entries.keys),
              updated.isSubset(of: old.entries.keys) else { throw Self.invalid }
        for (name, entry) in old.entries {
            guard let next = new.entries[name] else { throw Self.invalid }
            if updated.contains(name) {
                guard entry["source"] is String, entry["sourceType"] is String, next != entry else { throw Self.invalid }
                for key in ["source", "sourceType", "sourceUrl", "ref", "skillName"] {
                    guard (entry[key] as? String) == (next[key] as? String) else { throw Self.invalid }
                }
            } else if next != entry { throw Self.invalid }
        }
    }

    func run(_ operation: Operation, names: [String], in base: URL) async throws -> [Row] {
        guard operation == .list || (!names.isEmpty && names.allSatisfy(Self.safeName)),
              operation != .update || (base.deletingLastPathComponent().path == backups.root.path &&
                UUID(uuidString: base.lastPathComponent) != nil && base.resolvingSymlinksInPath().path == base.path && base.path != home.path)
        else { throw Self.invalid }
        let node = runtime.appendingPathComponent("bin/node")
        let cli = runtime.appendingPathComponent("node_modules/skills/bin/cli.mjs")
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: node.path), fm.fileExists(atPath: cli.path) else {
            throw SetupError("缺少内置 Skills CLI，请重新安装墨问。")
        }
        let cwd = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: cwd, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: cwd) }
        let process = Process()
        process.executableURL = node
        let flags = operation == .update ? ["-y", "--no-telemetry", "--audit"] : []
        process.arguments = [cli.path, operation.rawValue, "-g", "--json"] + flags + names
        process.currentDirectoryURL = cwd
        // Copy only the global policy, never expose other clients' XDG install paths to a staging update.
        let config = home.appendingPathComponent(".config/skills/config.yaml")
        let configRoot = operation == .update ? cwd.appendingPathComponent("config") : home.appendingPathComponent(".config")
        if operation == .update, fm.fileExists(atPath: config.path) {
            let policy = try WorkspaceFiles.data(config, root: home, limit: 1024 * 1024)
            let target = configRoot.appendingPathComponent("skills/config.yaml")
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try policy.write(to: target, options: .withoutOverwriting)
        }
        process.environment = ["HOME": base.path, "XDG_CONFIG_HOME": configRoot.path,
                               "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8",
                               "GIT_TERMINAL_PROMPT": "0", "GIT_ALLOW_PROTOCOL": "https:ssh", "CI": "1"]
        if operation != .update { process.environment?["DO_NOT_TRACK"] = "1" }
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        try Task.checkCancellation()
        try process.run()
        let reader = Task.detached {
            var output = Data()
            while let chunk = try pipe.fileHandleForReading.read(upToCount: 16384), !chunk.isEmpty {
                if output.count <= 4 << 20 { output.append(chunk) }
            }
            return output
        }
        let deadline = ContinuousClock.now + .seconds(300)
        do {
            while process.isRunning {
                guard ContinuousClock.now < deadline else { throw SetupError("技能操作超时，请重试。") }
                try await Task.sleep(for: .milliseconds(100))
            }
            let data = try await reader.value
            try Task.checkCancellation()
            guard process.terminationReason == .exit, data.count <= 4 << 20 else { throw Self.invalid }
            return try Self.parse(data, code: process.terminationStatus, operation: operation, names: names)
        } catch {
            if process.isRunning { process.terminate(); process.waitUntilExit() }
            throw error
        }
    }
}
