// SPDX-License-Identifier: MPL-2.0
import Foundation

package extension PiRuntime {
    func workspace(for chat: Conversation) throws -> URL {
        if let path = chat.workspace {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            // Rust stores realpath. Foundation can shorten /private/var to /var.
            guard let canonical = realpath(path, nil) else { throw SetupError("工作目录已失效，请重新选择。") }
            defer { free(canonical) }
            guard String(cString: canonical) == path,
                  try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw SetupError("工作目录已失效，请重新选择。")
            }
            if let tree = chat.worktree, try TurnReport.folderID(url) != tree.identity {
                throw SetupError("工作树已被替换，请检查目录。")
            }
            return url.resolvingSymlinksInPath()
        }
        let dir = parent.appendingPathComponent("Sessions/\(chat.id.uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.resolvingSymlinksInPath()
    }
}

package enum WorkspaceFiles {
    package static func children(of folder: URL, root: URL) throws -> [URL] {
        let resolved = folder.resolvingSymlinksInPath()
        guard resolved.path == root.path || resolved.path.hasPrefix(root.path + "/") else {
            throw SetupError("目录超出当前工作范围。")
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        return urls.filter {
            guard $0.lastPathComponent != ".git", let values = try? $0.resourceValues(forKeys: keys) else { return false }
            return values.isSymbolicLink != true && (values.isDirectory == true || values.isRegularFile == true)
        }.sorted {
            if $0.hasDirectoryPath != $1.hasDirectoryPath { return $0.hasDirectoryPath }
            return $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    package static func validate(_ file: URL, root: URL) throws {
        let values = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        let base = root.resolvingSymlinksInPath().path
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              file.resolvingSymlinksInPath().path.hasPrefix(base == "/" ? "/" : base + "/") else {
            throw SetupError("仅支持工作目录内的普通文件。")
        }
    }

    package static func data(_ file: URL, root: URL, limit: Int) throws -> Data {
        try validate(file, root: root)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw SetupError("文件过大，请在访达中打开。") }
        return data
    }

    package static func rules(at root: URL) throws -> String? {
        let file = root.appendingPathComponent("AGENTS.md")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let content = try data(file, root: root, limit: 65536)
        guard let text = String(data: content, encoding: .utf8) else { throw SetupError("约定文件需要 UTF-8 编码。") }
        return text
    }

    package static func saveRules(_ text: String, at root: URL, original: String?) throws {
        guard text.utf8.count <= 65536 else { throw SetupError("约定文件不能超过 64 KB。") }
        let file = root.appendingPathComponent("AGENTS.md")
        // A normalization-only edit is still a disk change. Keep missing and empty files distinct.
        guard file.resolvingSymlinksInPath().path == file.path,
              try rules(at: root).map({ Data($0.utf8) }) == original.map({ Data($0.utf8) }) else {
            throw SetupError("文件已变动，请重新载入后再编辑。")
        }
        try Data(text.utf8).write(to: file, options: original == nil ? .withoutOverwriting : .atomic)
    }

    package static func browserURL(_ value: String) -> URL? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.hasPrefix("/"), !text.contains("\\") else { return nil }
        // A redirect URL inside a query is not the scheme of the address.
        let prefix = text.prefix { !"/?#".contains($0) }
        let explicit = prefix.hasSuffix(":") && text.dropFirst(prefix.count).hasPrefix("//")
        guard var parts = URLComponents(string: explicit ? text : "https://" + text),
              ["http", "https"].contains(parts.scheme?.lowercased()),
              parts.user == nil, parts.password == nil, let host = parts.host, !host.isEmpty,
              parts.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        if !explicit && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host.lowercased()) {
            parts.scheme = "http"
        }
        return parts.url
    }
}
