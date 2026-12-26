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
    package var recreated: Bool { status == "D?" }
}

package struct GitSummary: Equatable, Sendable {
    package let branch: String
    package var displayBranch: String { branch.isEmpty ? tr("分离的 HEAD") : branch }
    package let remote: String
    package let changes: [GitChange]
    fileprivate let head: String
    fileprivate let indexDiff: String
    fileprivate let stamps: [WorktreeStamp?]
}

package struct WorkspaceGit: Sendable {
    package let root: URL
    package init(root: URL) { self.root = root }

    // Run off the UI thread. Literal pathspecs keep punctuation in file names ordinary.
    private func run(_ args: [String], accepting: [Int32] = [0]) throws -> String {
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
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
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
        let raw = (try? run(["remote", "get-url", "origin"]))?.trimmingCharacters(in: .newlines) ?? ""
        var remote = raw
        if raw.contains("://"), var url = URLComponents(string: raw) {
            url.user = nil
            url.password = nil
            url.query = nil
            url.fragment = nil
            remote = url.string ?? ""
        }
        let head = try run(["rev-parse", "--verify", "--quiet", "HEAD"], accepting: [0, 1])
        let indexDiff = try run(["diff", "--cached", "--raw", "--no-abbrev", "--no-renames", "-z"])
        let stamps = try changes.map { try WorktreeStamp(root.appendingPathComponent($0.path)) }
        return GitSummary(branch: branch, remote: remote,
                          changes: changes, head: head, indexDiff: indexDiff, stamps: stamps)
    }

    package func diff(_ change: GitChange) throws -> [GitDiff] {
        let args = ["diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--no-color",
                    "--output-indicator-new=+", "--output-indicator-old=-", "--output-indicator-context= "]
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

    package enum Action: Sendable {
        case initialize, restore([GitChange]), commit(String, push: Bool), push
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
                if entry.status.hasPrefix("D"), try WorktreeStamp(root.appendingPathComponent(entry.path)) != nil {
                    throw SetupError("已暂存删除的路径上有新内容，请先在终端处理该路径。未撤销任何改动。")
                }
            }
            for entry in entries {
                if entry.untracked || entry.status.hasPrefix("A") {
                    if !entry.untracked { _ = try run(["rm", "--cached", "-f", "--", entry.path]) }
                    let file = root.appendingPathComponent(entry.path)
                    #if os(macOS)
                    if FileManager.default.fileExists(atPath: file.path) {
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
            _ = try run(["add", "-A", "--", "."])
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
