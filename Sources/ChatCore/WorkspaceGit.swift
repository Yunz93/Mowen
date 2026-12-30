// SPDX-License-Identifier: MPL-2.0
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// Capture the file itself, never the target of a link. A status letter alone
// cannot distinguish consecutive edits while a confirmation sheet is open.
fileprivate struct WorktreeStamp: Equatable, Sendable {
    let inode: UInt64
    let isDirectory: Bool
    let size: Int64
    let changed: Int
    let nanos: Int

    init?(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw SetupError("无法确认文件是否已变动，请检查访问权限。")
        }
        inode = UInt64(info.st_ino)
        isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
        size = Int64(info.st_size)
        #if canImport(Darwin)
        let time = info.st_ctimespec
        #else
        let time = info.st_ctim
        #endif
        changed = Int(time.tv_sec)
        nanos = Int(time.tv_nsec)
    }
}

package struct GitChange: Identifiable, Equatable, Sendable {
    package var id: String { path }
    package let path: String
    package let status: String
    package var untracked: Bool { status == "??" }
    package var conflicted: Bool { ["DD", "AU", "UD", "UA", "DU", "AA", "UU"].contains(status) }
    package var staged: Bool { !conflicted && !untracked && status.first != " " }
    package var unstaged: Bool { !conflicted && status.last != " " }
    package var recreated: Bool { status == "D?" }
}

package struct GitSummary: Equatable, Sendable {
    package let branch: String
    package var displayBranch: String { branch.isEmpty ? tr("分离的 HEAD") : branch }
    package let origin: GitOrigin
    package var remote: String { origin.address }
    package let changes: [GitChange]
    fileprivate let head: String
    fileprivate let indexDiff: String
    fileprivate let stamps: [WorktreeStamp?]
}

package struct WorkspaceGit: Sendable {
    package let root: URL
    package init(root: URL) { self.root = root }

    // Run off the UI thread. Literal pathspecs keep punctuation in file names ordinary.
    private func run(_ args: [String], accepting: [Int32] = [0], input: Data? = nil) throws -> String {
        let process = Process()
        process.currentDirectoryURL = root
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["--no-pager", "--literal-pathspecs", "-c", "core.fsmonitor=false",
                             "-c", "color.ui=false", "-c", "core.quotePath=false"] + args
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_TERMINAL_PROMPT"] = "0"
        if args.first == "diff" { env["LC_ALL"] = "C" }
        env["GIT_CEILING_DIRECTORIES"] = root.deletingLastPathComponent().path
        process.environment = env
        let pipe = Pipe()
        // A patch may exceed the pipe buffer. Use a private anonymous input file.
        var stream: FileHandle?
        defer { try? stream?.close() }
        if let input {
            guard let temp = tmpfile() else { throw CocoaError(.fileWriteUnknown) }
            defer { fclose(temp) }
            let fd = dup(fileno(temp))
            guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            stream = handle
            try handle.write(contentsOf: input)
            try handle.seek(toOffset: 0)
        }
        process.standardInput = stream ?? FileHandle.nullDevice
        process.standardOutput = pipe
        // Diagnostics such as CRLF warnings must never enter a porcelain record or patch.
        // Failures are reported below from the exit status, without leaking repository data.
        process.standardError = FileHandle.nullDevice
        try process.run()
        var output = Data()
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            if output.count <= 4 * 1024 * 1024 { output.append(chunk) }
        }
        process.waitUntilExit()
        guard output.count <= 4 * 1024 * 1024 else { throw SetupError("Git 输出过长，请在终端查看。") }
        guard accepting.contains(process.terminationStatus) else {
            throw SetupError("Git 操作失败，请在终端检查仓库状态、身份配置和权限。")
        }
        guard let text = String(data: output, encoding: .utf8) else { throw SetupError("Git 输出包含不支持的编码。") }
        return text
    }

    package var enclosingRepository: URL? {
        let fm = FileManager.default
        var parent = root.standardizedFileURL.deletingLastPathComponent()
        while !parent.path.isEmpty && parent.path != "/" {
            if fm.fileExists(atPath: parent.appendingPathComponent(".git").path) { return parent }
            let next = parent.deletingLastPathComponent()
            if next == parent { break }
            parent = next
        }
        return nil
    }

    package func summary() throws -> GitSummary? {
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path) else { return nil }
        let data = try run(["status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all"])
        let records = try data.split(separator: "\0").map { record -> GitChange in
            guard record.count > 3, record.dropFirst(2).first == " " else { throw SetupError("无法解析 Git 状态。") }
            return GitChange(path: String(record.dropFirst(3)), status: String(record.prefix(2)))
        }
        // Porcelain reports a staged deletion and its untracked replacement separately.
        // One row per path keeps the two versions together and avoids duplicate SwiftUI IDs.
        var changes: [GitChange] = []
        var positions: [String: Int] = [:]
        for record in records {
            if let i = positions[record.path] {
                let other = changes[i]
                guard other.path.utf8.elementsEqual(record.path.utf8),
                      (other.status == "D " && record.untracked) || (record.status == "D " && other.untracked)
                else { throw SetupError("存在重名路径，请在终端检查 Git 状态。") }
                changes[i] = GitChange(path: record.path, status: "D?")
            } else {
                positions[record.path] = changes.count
                changes.append(record)
            }
        }
        let branch = try run(["branch", "--show-current"]).trimmingCharacters(in: .newlines)
        let head = try run(["rev-parse", "--verify", "--quiet", "HEAD"], accepting: [0, 1])
        let indexDiff = try run(["diff", "--cached", "--raw", "--no-abbrev", "--no-renames", "-z"])
        let stamps = try changes.map { try WorktreeStamp(root.appendingPathComponent($0.path)) }
        return GitSummary(branch: branch, origin: try origin(),
                          changes: changes, head: head, indexDiff: indexDiff, stamps: stamps)
    }

    // Edit the configured URL, but confirm pushes against Git's resolved destinations.
    private func origin() throws -> GitOrigin {
        let config = try run(["config", "--null", "--get-regexp", #"^remote\.origin\.(url|pushurl)$"#], accepting: [0, 1])
        let push = config.isEmpty ? "" : try run(["remote", "get-url", "--push", "--all", "origin"])
        return GitOrigin(config: config, push: push)
    }

    package func setOrigin(_ input: String, expected: GitOrigin) throws {
        let url = try GitOrigin.validate(input)
        let exists = try run(["remote"]).split(separator: "\n").contains("origin")
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path),
              try origin() == expected else { throw SetupError("远端配置已变化，请关闭窗口并刷新后重试。") }
        guard !expected.multiple else { throw SetupError("origin 配置了多个地址，请在终端修改。") }
        _ = try run(["remote", exists ? "set-url" : "add", "origin", url])
    }

    package func diff(_ change: GitChange) throws -> [GitDiff] {
        let args = ["diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--no-color",
                    "--src-prefix=a/", "--dst-prefix=b/", "--unified=3", "--output-indicator-new=+", "--output-indicator-old=-", "--output-indicator-context= "]
        var diffs: [GitDiff] = []
        if !change.untracked {
            let staged = try run(args + ["--cached", "--", change.path])
            if !staged.isEmpty { diffs.append(GitDiff(source: .staged, patch: staged)) }
        }
        if change.untracked || change.recreated {
            let patch = try run(args + ["--no-index", "--", "/dev/null", change.path], accepting: [0, 1])
            diffs.append(GitDiff(source: .untracked, patch: patch))
        } else {
            let working = try run(args + ["--", change.path])
            if !working.isEmpty { diffs.append(GitDiff(source: .working, patch: working)) }
        }
        return diffs
    }

    // Only compare immutable report data. Never substitute the current contents of a file.
    static func compareSnapshots(before: String, after: String) throws -> GitDiff {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        try Data(before.utf8).write(to: folder.appendingPathComponent("before"))
        try Data(after.utf8).write(to: folder.appendingPathComponent("after"))
        let patch = try WorkspaceGit(root: folder).run(["diff", "--no-index", "--no-ext-diff", "--no-textconv",
            "--no-color", "--", "before", "after"], accepting: [0, 1])
        return GitDiff(source: .working, patch: patch)
    }

    func checkRevision(_ expected: String) throws {
        guard !expected.isEmpty else { return }
        let actual = try run(["rev-parse", "--verify", "HEAD"]).trimmingCharacters(in: .newlines)
        guard actual == expected else { throw SetupError("项目提交已改变，请重新核对交付版本。") }
    }

    func createWorktree(at destination: URL, id: UUID, expected: String? = nil) throws {
        let fm = FileManager.default
        let invalid = SetupError("请从已有提交的 Git 主仓库根目录创建工作树。")
        let registry = root.appendingPathComponent(".git")
        guard (try? TurnReport.folderID(registry)) != nil,
              let head = try? run(["rev-parse", "--verify", "HEAD"]).trimmingCharacters(in: .newlines),
              !head.isEmpty else { throw invalid }
        if let expected, head != expected { throw SetupError("项目提交已改变，请重新核对交付版本。") }
        let parent = destination.deletingLastPathComponent()
        guard !destination.path.hasPrefix(root.path + "/"),
              !fm.fileExists(atPath: destination.path) else { throw invalid }
        try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard destination.resolvingSymlinksInPath().path == destination.path else { throw invalid }
        let branch = "mowen/" + id.uuidString.prefix(12).lowercased()
        // Pin the exact commit before checkout. Creating a conversation should not run project hooks.
        _ = try run(["-c", "core.hooksPath=/dev/null", "-c", "worktree.useRelativePaths=false", "worktree", "add", "--quiet", "-b", branch, "--", destination.path, head])
    }

    package enum IndexEdit: Sendable {
        case file(GitChange, stage: Bool)
        case hunk(GitChange, GitDiff.Hunk)
    }

    package func updateIndex(_ edit: IndexEdit, expected: GitSummary) throws {
        let stale = SetupError("仓库状态已变化，请刷新后重试。")
        guard try summary() == expected else { throw stale }
        let entry: GitChange
        switch edit {
        case .file(let file, _), .hunk(let file, _): entry = file
        }
        guard expected.changes.contains(entry), !entry.conflicted, !entry.path.hasSuffix("/"),
              try WorktreeStamp(root.appendingPathComponent(entry.path))?.isDirectory != true else {
            throw SetupError("请在终端处理冲突、目录或子模块。")
        }
        switch edit {
        case .file(_, let stage):
            guard stage ? entry.unstaged : entry.staged else { throw stale }
            let args = stage ? ["add", "-A"] : ["reset", "-q"]
            _ = try run(args + ["--", entry.path])
        case .hunk(_, let hunk):
            // Only accept a byte-identical hunk freshly emitted by Git for this path.
            guard let current = try diff(entry).first(where: { $0.source == hunk.source }),
                  current.hunks.values.contains(hunk) else { throw stale }
            var args = ["apply", "--cached", "--whitespace=nowarn"]
            if hunk.source == .staged { args.append("--reverse") }
            _ = try run(args, input: hunk.patch)
        }
    }

    package enum Action: Sendable {
        case initialize, restore([GitChange]), commit(String, push: Bool), push
    }

    private func restoreTarget(_ entry: GitChange) throws -> WorktreeStamp? {
        // Git may report an entire nested repository as one untracked path,
        // or a staged file as deleted when a directory replaced it.
        let stamp = try WorktreeStamp(root.appendingPathComponent(entry.path))
        guard !entry.path.hasSuffix("/"), stamp?.isDirectory != true else {
            throw SetupError("撤销列表包含文件夹或嵌套仓库。请在终端检查该路径，或单独撤销其他文件。")
        }
        return stamp
    }

    package func apply(_ action: Action, expected: GitSummary?) throws {
        guard try summary() == expected else { throw SetupError("仓库状态已变化，请刷新后重试。") }
        switch action {
        case .initialize:
            guard expected == nil, enclosingRepository == nil else { throw SetupError("仓库已存在。") }
            _ = try run(["init"])
        case .restore(let entries):
            for entry in entries {
                guard expected?.changes.contains(entry) == true,
                      !entry.path.hasPrefix("/"), !entry.path.split(separator: "/").contains("..") else {
                    throw SetupError("文件状态已改变。")
                }
                let stamp = try restoreTarget(entry)
                if entry.status.hasPrefix("D"), stamp != nil {
                    throw SetupError("已暂存删除的路径上有新内容，请先在终端处理该路径。未撤销任何改动。")
                }
            }
            for entry in entries {
                if entry.untracked || entry.status.hasPrefix("A") {
                    if !entry.untracked { _ = try run(["rm", "--cached", "-f", "--", entry.path]) }
                    let file = root.appendingPathComponent(entry.path)
                    #if os(macOS)
                    if try restoreTarget(entry) != nil {
                        try FileManager.default.trashItem(at: file, resultingItemURL: nil)
                    }
                    #else
                    throw SetupError("当前系统无法移到废纸篓。")
                    #endif
                } else {
                    _ = try run(["restore", "--source=HEAD", "--staged", "--worktree", "--", entry.path])
                }
            }
        case .commit(let message, let push):
            guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SetupError("请填写提交说明。")
            }
            guard let expected, expected.changes.contains(where: \.staged),
                  !expected.changes.contains(where: \.conflicted) else {
                throw SetupError("请先解决冲突并暂存要提交的改动。")
            }
            _ = try run(["commit", "-m", message])
            if push {
                do { _ = try run(["push", "-u", "origin", "HEAD"]) }
                catch { throw SetupError("已提交到本地，推送失败。请检查远端和登录状态。") }
            }
        case .push:
            _ = try run(["push", "-u", "origin", "HEAD"])
        }
    }
}
