// SPDX-License-Identifier: MPL-2.0
import ChatCore
import CryptoKit
import Foundation

/// Optional, per-user manager. Never resolve a command from PATH, a project or SKILL.md.
struct SkillUpdateTool: Sendable {
    let home: URL
    private let executable: URL
    private let signature: SHA256.Digest

    init?(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let executable = home.appendingPathComponent(".local/bin/skills-safe-update")
        let fm = FileManager.default
        guard executable.resolvingSymlinksInPath().path == executable.path,
              fm.isExecutableFile(atPath: executable.path),
              let info = try? fm.attributesOfItem(atPath: executable.path),
              info[.ownerAccountID] as? UInt32 == getuid(),
              let mode = info[.posixPermissions] as? Int, mode & 0o022 == 0,
              let data = try? WorkspaceFiles.data(executable, root: home, limit: 1 << 20) else { return nil }
        self.home = home
        self.executable = executable
        signature = SHA256.hash(data: data)
    }

    struct Report: Equatable {
        let updates: [String]
        let conflicts: [String]
        let applied: Bool

        init(output: String, status: Int32, checking: Bool) throws {
            let lines = output.components(separatedBy: .newlines)
            let invalid = SetupError("技能更新工具未完成操作，请在终端检查。")
            guard let summary = lines.last(where: { $0.hasPrefix("无需变更 ") }) else { throw invalid }
            let counts = summary.split(separator: " ")
            let changes = lines.filter { $0.hasPrefix("可合并 ") || $0.hasPrefix("仅同步共享目录到 Pi ") }
            let skipped = lines.filter { $0.hasPrefix("已跳过 ") }
            guard counts.count == 6, counts[2] == "可更新", counts[4] == "冲突",
                  Int(counts[3]) == changes.count, Int(counts[5]) == skipped.count,
                  status == (skipped.isEmpty ? 0 : 2),
                  checking ? lines.contains("仅预览，未写入") :
                    (changes.isEmpty || lines.contains(where: { $0.hasPrefix("已写入并复核") })) else { throw invalid }
            updates = changes.map { line in
                String(line.dropFirst(line.hasPrefix("可合并 ") ? "可合并 ".count : "仅同步共享目录到 Pi ".count))
            }
            conflicts = skipped.map { String($0.dropFirst("已跳过 ".count)) }
            applied = !checking
        }
    }

    func check() async throws -> Report { try await run(checking: true) }

    func apply(after preview: Report) async throws -> Report {
        guard !preview.applied, !preview.updates.isEmpty else { throw SetupError("请先检查技能更新。") }
        return try await run(checking: false)
    }

    private func run(checking: Bool) async throws -> Report {
        try Task.checkCancellation()
        guard SkillUpdateTool(home: home)?.signature == signature else { throw SetupError("技能更新工具已变动，请重新检查。") }
        let process = Process()
        process.executableURL = executable
        process.arguments = checking ? ["--check"] : []
        process.currentDirectoryURL = home
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
                               "LANG": "en_US.UTF-8", "GIT_TERMINAL_PROMPT": "0"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let reader = Task.detached {
            var output = Data()
            while let chunk = try pipe.fileHandleForReading.read(upToCount: 8192), !chunk.isEmpty {
                if output.count < 128 * 1024 { output.append(chunk) }
            }
            return output
        }
        // Only a dry run can be interrupted safely.
        let deadline = ContinuousClock.now + .seconds(600)
        do {
            while process.isRunning {
                if checking && ContinuousClock.now >= deadline {
                    throw SetupError("技能更新工具未完成操作，请在终端检查。")
                }
                try await Task.sleep(for: .milliseconds(120))
            }
        } catch {
            if checking && process.isRunning { process.terminate() }
            throw error
        }
        let output = try await reader.value
        guard output.count < 128 * 1024, process.terminationReason == .exit else {
            throw SetupError("技能更新工具未完成操作，请在终端检查。")
        }
        return try Report(output: String(decoding: output, as: UTF8.self), status: process.terminationStatus, checking: checking)
    }
}
