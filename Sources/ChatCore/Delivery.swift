// SPDX-License-Identifier: MPL-2.0
import Foundation
import Darwin

/// Derive the patch from the approved operations, never from arbitrary files
/// found in a candidate directory or unrelated inputs copied into a sandbox.
package struct Delivery: Sendable {
    package struct Item: Identifiable, Sendable {
        package let id: String
        package let changes: [TurnReport.Change]
    }
    package let items: [Item]
    package let id: UUID
    let base: String
    let identity: String
    let directory: String
    let project: UUID?
    let accepted: Bool

    package init(run: ProjectRun) throws {
        guard let c = run.candidate else { throw SetupError("交付版本不存在。") }
        id = c.id
        base = run.input.base
        identity = run.input.identity
        directory = run.input.directory
        project = run.project
        accepted = run.phase == "accepted" && run.approved == run.plan
        var used = Set<String>()
        var result = [Item]()
        for task in run.tasks where task.spec.op != "content" {
            let s = task.spec
            var changes = [TurnReport.Change]()
            let paths = s.op == "rename" ? [s.path, s.source] : [s.path]
            for path in paths {
                try Self.validate(path)
                let before = run.input.files[path]
                let after = c.files[path]
                let deletion = s.op == "delete" || s.op == "rename" && path == s.source
                guard used.insert(path.lowercased()).inserted, deletion == (after == nil),
                      !deletion || before != nil else { throw SetupError("交付清单与候选内容不一致。") }
                if before.map({ Data($0.utf8) }) == after.map({ Data($0.utf8) }) { continue }
                let kind = before == nil ? "added" : after == nil ? "deleted" : "modified"
                changes.append(.init(path: path, kind: kind, original: before, result: after, after: nil, mode: nil))
            }
            if !changes.isEmpty { result.append(Item(id: task.id, changes: changes)) }
        }
        items = result
    }

    static func validate(_ name: String) throws {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard !name.contains(":"), !name.contains("\\"), !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") || $0.hasPrefix("-") }) else {
            throw SetupError("交付路径不受支持。")
        }
    }

    package func apply(_ selected: Set<String>, to target: LocalProject, checkpoint: URL, branch: URL? = nil) throws {
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let pinned = try TurnReport.folderID(root)
        let folder = try ProjectFolder(root)
        guard accepted, project == target.id, target.trusts(folder), folder.fingerprint == identity,
              !selected.isEmpty, selected.isSubset(of: Set(items.map(\.id))) else {
            throw SetupError("请先验收，并核对项目目录与信任状态。")
        }
        let files = items.filter { selected.contains($0.id) }.flatMap(\.changes)
        guard !FileManager.default.fileExists(atPath: checkpoint.path) else { throw SetupError("该版本已有应用检查点。") }
        let git = WorkspaceGit(root: root)
        try git.checkRevision(base)
        if let branch {
            guard !base.isEmpty else { throw SetupError("缺少 Git 基线。") }
            try git.createWorktree(at: branch, id: UUID(), expected: base)
        }
        let destination = branch ?? root.resolvingSymlinksInPath()
        try Self.commit(files, root: destination, checkpoint: checkpoint, expectedIdentity: branch == nil ? pinned : nil)
    }

    package func export(_ selected: Set<String>, to destination: URL) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw SetupError("请选择一个尚不存在的导出目录。") }
        try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let snapshot = TurnReport(identity: try TurnReport.folderID(destination), partial: false, copies: true, changes: [])
        for item in items where selected.contains(item.id) {
            for change in item.changes {
                guard let text = change.result else { continue }
                try Self.createParent(change.path, root: destination)
                try snapshot.restore(.init(path: change.path, kind: "deleted", original: text, result: nil, after: nil, mode: 0o644),
                                     root: destination)
            }
        }
    }

    private static func createParent(_ path: String, root: URL) throws {
        // Foundation shortens /private/var to /var even after resolving symlinks.
        // Open the canonical root, then traverse every child by descriptor.
        let canonical = try ProjectFolder(root)
        guard root.path == canonical.directory || (root.path.hasPrefix("/var/") && canonical.directory == "/private" + root.path) else {
            throw SetupError("交付目录已变化。")
        }
        var fd = open(canonical.directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw SetupError("无法访问交付目录。") }
        defer { close(fd) }
        for part in path.split(separator: "/").dropLast() {
            let name = String(part)
            guard mkdirat(fd, name, 0o755) == 0 || errno == EEXIST else { throw CocoaError(.fileWriteNoPermission) }
            let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { throw SetupError("交付目录不可用或含符号链接。") }
            close(fd)
            fd = child
        }
    }

    // Reuse the single-file restoration guards in both directions. Preflight
    // every path before the first write. A concurrent edit also invalidates undo.
    static func commit(_ files: [TurnReport.Change], root: URL, checkpoint: URL, expectedIdentity: String? = nil) throws {
        let fm = FileManager.default
        let identity = try TurnReport.folderID(root)
        guard !files.isEmpty, expectedIdentity == nil || expectedIdentity == identity,
              root.resolvingSymlinksInPath().path == root.path else { throw SetupError("工作目录已改变。") }
        var plan = [TurnReport.Change]()
        for item in files {
            try validate(item.path)
            let file = root.appendingPathComponent(item.path)
            let conflict = SetupError("文件已变化，未应用交付 · " + item.path)
            var info = stat()
            let exists = lstat(file.path, &info) == 0
            guard exists == (item.original != nil), exists || errno == ENOENT,
                  file.resolvingSymlinksInPath().path == file.path else { throw conflict }
            var stamp: String?
            if let original = item.original {
                stamp = try TurnReport.stamp(file)
                let data = try WorkspaceFiles.data(file, root: root, limit: WorkspaceTextFile.limit)
                guard data == Data(original.utf8), try TurnReport.stamp(file) == stamp else { throw conflict }
            }
            let inverse = item.kind == "added" ? "deleted" : item.kind == "deleted" ? "added" : "modified"
            plan.append(.init(path: item.path, kind: inverse, original: item.result, result: item.original,
                              after: stamp, mode: exists ? info.st_mode : 0o644))
        }
        let folder = checkpoint.deletingLastPathComponent()
        guard folder.path == folder.resolvingSymlinksInPath().path, !fm.fileExists(atPath: checkpoint.path) else {
            throw SetupError("检查点目录已变化或该版本已应用。")
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let replay = TurnReport(identity: identity, partial: false, copies: true, changes: plan)
        func record(_ changes: [TurnReport.Change]) throws {
            let snapshot = TurnReport(identity: identity, partial: false, copies: true, changes: changes)
            try JSONEncoder().encode(snapshot).write(to: checkpoint, options: .atomic)
        }
        var undo = [TurnReport.Change]()
        var unverified = false
        try JSONEncoder().encode(TurnReport(identity: identity, partial: false, copies: true, changes: files))
            .write(to: checkpoint, options: .withoutOverwriting)
        do {
            for (item, operation) in zip(files, plan) {
                if item.kind == "added" { try Self.createParent(item.path, root: root) }
                try replay.restore(operation, root: root)
                unverified = true
                let file = root.appendingPathComponent(item.path)
                var stamp: String?
                if let result = item.result {
                    stamp = try TurnReport.stamp(file)
                    guard try WorkspaceFiles.data(file, root: root, limit: WorkspaceTextFile.limit) == Data(result.utf8) else {
                        throw SetupError("应用时文件发生变化，请人工核对。")
                    }
                }
                undo.append(.init(path: item.path, kind: item.kind, original: item.original, result: item.result,
                                  after: stamp, mode: operation.mode))
                unverified = false
                try record(undo + files.dropFirst(undo.count))
            }
        } catch {
            for change in undo.reversed() {
                do { try replay.restore(change, root: root) }
                catch { throw SetupError("部分文件已变化，自动回退中止，请查看检查点。") }
            }
            guard !unverified else { throw SetupError("写入后校验失败，保留检查点，请人工核对文件。") }
            try fm.removeItem(at: checkpoint)
            throw error
        }
    }
}
