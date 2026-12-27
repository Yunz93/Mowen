// SPDX-License-Identifier: MPL-2.0
import Darwin
import Foundation

/// A preview never changes the bytes used to detect concurrent edits.
package struct WorkspaceTextFile: Sendable, Codable, Equatable {
    package static let limit = 512 * 1024
    package let file: URL
    package let root: URL
    package let text: String
    private let bytes: Data
    private let crlf: Bool
    private static let bom: [UInt8] = [0xEF, 0xBB, 0xBF]

    package init(file: URL, root: URL) throws {
        let data = try WorkspaceFiles.data(file, root: root, limit: Self.limit)
        try self.init(file: file, root: root, bytes: data)
    }

    private init(file: URL, root: URL, bytes: Data) throws {
        self.file = file
        self.root = root
        self.bytes = bytes
        let body = bytes.dropFirst(bytes.starts(with: Self.bom) ? 3 : 0)
        guard !body.contains(0), let source = String(data: body, encoding: .utf8) else {
            throw SetupError("此文件不支持文本预览。")
        }
        crlf = source.contains("\r\n") && !source.contains("\n")
        text = crlf ? source.replacingOccurrences(of: "\r\n", with: "\n") : source
    }

    package func matches(_ other: Self) -> Bool {
        file == other.file && root == other.root && bytes == other.bytes
    }

    package func saving(_ edit: String) throws -> Self {
        guard !edit.utf8.contains(0) else { throw SetupError("文本中不能包含空字符。") }
        let source = crlf ? edit.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r\n") : edit
        var data = bytes.starts(with: Self.bom) ? Data(Self.bom) : Data()
        data.append(contentsOf: source.utf8)
        guard data.count <= Self.limit else { throw SetupError("文本不能超过 512 KB。") }
        let updated = try Self(file: file, root: root, bytes: data)
        try replace(with: data)
        return updated
    }

    fileprivate func replace(with data: Data) throws {
        try WorkspaceFiles.validate(file, root: root)
        let base = root.standardizedFileURL.pathComponents
        let path = file.standardizedFileURL.pathComponents
        guard path.starts(with: base), path.count > base.count,
              !path.dropFirst(base.count).contains(".git") else {
            throw SetupError("仅支持工作目录内的普通文件。")
        }
        // Anchor the temporary file and the rename to the same directory. A replaced
        // subfolder must not redirect the save through a symbolic link.
        let denied = SetupError("无法保存，请检查文件权限和所在目录。")
        let conflict = SetupError("磁盘文件已变动，未覆盖。请复制需要保留的修改，再重新载入。")
        let baseFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard baseFD >= 0 else { throw denied }
        defer { close(baseFD) }
        let folder = path.dropFirst(base.count).dropLast().joined(separator: "/")
        let dir = openat(baseFD, folder.isEmpty ? "." : folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard dir >= 0 else { throw denied }
        defer { close(dir) }
        let name = file.lastPathComponent
        let original = openat(dir, name, O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard original >= 0 else { throw denied }
        defer { close(original) }
        var info = stat()
        guard fstat(original, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_mode & 0o222 != 0, info.st_uid == geteuid() else { throw denied }
        let temporary = ".mowen-\(UUID().uuidString)"
        let output = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw denied }
        defer { close(output); unlinkat(dir, temporary, 0) }
        try FileHandle(fileDescriptor: output, closeOnDealloc: false).write(contentsOf: data)
        guard fcopyfile(original, output, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR)) == 0,
              fchmod(output, info.st_mode & 0o777) == 0 else { throw denied }
        let handle = FileHandle(fileDescriptor: original, closeOnDealloc: false)
        let latest = try handle.read(upToCount: Self.limit + 1) ?? Data()
        var current = stat()
        guard latest == bytes, fstatat(dir, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_dev == info.st_dev, current.st_ino == info.st_ino else { throw conflict }
        guard renameat(dir, temporary, dir, name) == 0 else { throw denied }
    }
}

package struct TurnReport: Decodable, Sendable {
    package struct Change: Decodable, Identifiable, Sendable {
        package let path: String
        package let kind: String
        package let original: String?
        package let result: String?
        package var comparable: Bool {
            switch kind {
            case "added": return result != nil
            case "deleted": return original != nil
            case "modified": return original != nil && result != nil
            default: return false
            }
        }

        package func comparison() throws -> GitDiff {
            guard comparable else { throw SetupError("缺少该轮的文本快照。") }
            return try WorkspaceGit.compareSnapshots(before: original ?? "", after: result ?? "")
        }
        let after: String?
        let mode: UInt16?
        package var id: String { path }
    }
    package let identity: String
    package let partial, copies: Bool
    package let changes: [Change]

    package static func read(_ url: URL) throws -> Self {
        let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard url.resolvingSymlinksInPath().path == url.path, attributes.isRegularFile == true,
              let size = attributes.fileSize, size <= 64 * 1024 * 1024 else {
            throw SetupError("无法读取文件变化记录。")
        }
        let report = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard Set(report.changes.map(\.path)).count == report.changes.count else {
            throw SetupError("无法读取文件变化记录。")
        }
        return report
    }

    package static func clear(in folder: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return }
        guard folder.resolvingSymlinksInPath().path == folder.path else { throw SetupError("无法读取文件变化记录。") }
        for name in try fm.contentsOfDirectory(atPath: folder.path) {
            guard name.hasSuffix(".json"), UUID(uuidString: String(name.dropLast(5))) != nil else { continue }
            let file = folder.appendingPathComponent(name)
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if info.isRegularFile == true && info.isSymbolicLink == false { try fm.removeItem(at: file) }
        }
    }

    package static func folder(_ runtime: PiRuntime, project: UUID) -> URL {
        runtime.parent.appendingPathComponent("Changes/\(project.uuidString.lowercased())", isDirectory: true)
    }
    package static func folderID(_ root: URL) throws -> String {
        var value = stat()
        guard lstat(root.path, &value) == 0, value.st_mode & S_IFMT == S_IFDIR else {
            throw SetupError("工作目录已失效，请重新选择。")
        }
        return "\(UInt64(bitPattern: Int64(value.st_dev))):\(value.st_ino)"
    }

    package static func stamp(_ file: URL) throws -> String {
        var value = stat()
        guard lstat(file.path, &value) == 0, value.st_mode & S_IFMT == S_IFREG, value.st_nlink == 1 else {
            throw SetupError("仅支持工作目录内的普通文件。")
        }
        let time = value.st_ctimespec
        return "\(UInt64(bitPattern: Int64(value.st_dev))):\(value.st_ino):\(value.st_size):\(time.tv_sec):\(time.tv_nsec)"
    }

    package func canRestore(_ change: Change) -> Bool {
        copies && !partial && (change.original != nil || change.kind == "added")
    }

    package func restore(_ change: Change, root: URL) throws {
        let conflict = SetupError("文件已变化或不在检查点范围内，未恢复。")
        let parts = change.path.split(separator: "/", omittingEmptySubsequences: false)
        guard canRestore(change), try Self.folderID(root) == identity,
              !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") || $0.contains("\0") }),
              let name = parts.last else { throw conflict }
        let file = root.appendingPathComponent(change.path)
        let original = Data((change.original ?? "").utf8)
        guard file.deletingLastPathComponent().resolvingSymlinksInPath().path == file.deletingLastPathComponent().path,
              original.count <= WorkspaceTextFile.limit else { throw conflict }
        if change.kind == "deleted" {
            guard change.after == nil, let mode = change.mode else { throw conflict }
            let base = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard base >= 0 else { throw conflict }
            defer { close(base) }
            let parent = parts.dropLast().joined(separator: "/")
            let dir = openat(base, parent.isEmpty ? "." : parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard dir >= 0 else { throw conflict }
            defer { close(dir) }
            let temp = ".mowen-\(UUID().uuidString)"
            let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw conflict }
            defer { close(fd); unlinkat(dir, temp, 0) }
            try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: original)
            guard fchmod(fd, mode & 0o777) == 0, linkat(dir, temp, dir, String(name), 0) == 0 else { throw conflict }
        } else {
            try WorkspaceFiles.validate(file, root: root)
            guard try Self.stamp(file) == change.after else { throw conflict }
            if change.kind == "added" {
                try FileManager.default.trashItem(at: file, resultingItemURL: nil)
            } else {
                let current = try WorkspaceTextFile(file: file, root: root)
                guard change.kind == "modified", try Self.stamp(file) == change.after else { throw conflict }
                try current.replace(with: original)
            }
        }
    }
}
