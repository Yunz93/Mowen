import Foundation

package struct ProjectGroup: Identifiable {
    package let id: String
    package let name: String
    package let chats: [Conversation]

    package static func group(_ chats: [Conversation]) -> [Self] {
        let grouped = Dictionary(grouping: chats, by: { $0.workspace ?? "" })
        return grouped.map { path, items in
            let title = path.isEmpty ? tr("独立对话") : URL(fileURLWithPath: path).lastPathComponent
            return Self(id: path, name: title, chats: items.sorted {
                $0.pinned == $1.pinned ? $0.updated > $1.updated : $0.pinned
            })
        }.sorted { ($0.chats.map(\.updated).max() ?? .distantPast) > ($1.chats.map(\.updated).max() ?? .distantPast) }
    }
}

package struct QuickPrompt: Identifiable, Sendable {
    package let id: String
    package let title: String
    package let body: String
    package static var review: Self {
        Self(id: "review", title: tr("审查改动"), body: tr("请审查当前工作区的改动，按风险排序，指出文件、行号和验证建议。"))
    }

    package static var templates: [Self] {
        [
            review,
            Self(id: "explain", title: tr("解释代码"), body: tr("请解释这段代码的用途、执行流程和边界条件。")),
            Self(id: "test", title: tr("设计测试"), body: tr("请为这次改动列出最小回归测试，覆盖正常路径和异常路径。")),
            Self(id: "summary", title: tr("总结对话"), body: tr("请概括已完成的工作、重要决定和待办事项。"))
        ]
    }

    package static func token(in text: String) -> String? {
        guard let last = text.last, !last.isWhitespace else { return nil }
        let word = String(text.reversed().prefix(while: { !$0.isWhitespace }).reversed())
        if word.first == "@" && !word.contains("/") { return word }
        return word.first == "/" && word == text && !word.dropFirst().contains("/") ? word : nil
    }
}

package extension WorkspaceFiles {
    // On macOS, URLs enumerated under /tmp can begin with /private/tmp.
    static func relative(_ url: URL, root: URL) -> String {
        let file = url.standardizedFileURL.path
        let parent = root.standardizedFileURL.path
        let prefix = parent == "/" ? parent : parent + "/"
        if file.hasPrefix(prefix) { return String(file.dropFirst(prefix.count)) }
        let base = root.resolvingSymlinksInPath().pathComponents
        let target = url.resolvingSymlinksInPath().pathComponents
        guard target.starts(with: base) else { return url.lastPathComponent }
        return target.dropFirst(base.count).joined(separator: "/")
    }

    static func paths(at root: URL, query: String, includeHidden: Bool = false,
                      limit: Int = 120) -> [URL] {
        var folders = [root], result: [URL] = []
        var cursor = 0
        while cursor < min(folders.count, 500) && result.count < limit && !Task.isCancelled {
            let folder = folders[cursor]
            cursor += 1
            guard let files = try? children(of: folder, root: root) else { continue }
            for file in files {
                if !includeHidden && file.lastPathComponent.hasPrefix(".") { continue }
                if file.hasDirectoryPath && !["node_modules", ".build", "target", ".pnpm-store"].contains(file.lastPathComponent) {
                    folders.append(file)
                }
                if query.isEmpty || file.lastPathComponent.localizedCaseInsensitiveContains(query) {
                    result.append(file)
                    if result.count == limit { break }
                }
            }
        }
        return result
    }

    static func reference(_ url: URL, root: URL) throws -> Attachment {
        let name = WorkspaceFiles.relative(url, root: root)
        if url.hasDirectoryPath {
            let listing = try children(of: url, root: root).filter { !$0.lastPathComponent.hasPrefix(".") }
            let rows = listing.prefix(200).map { $0.lastPathComponent + ($0.hasDirectoryPath ? "/" : "") }
            return try Attachment(name: name + "/", text: tr("目录清单（仅当前层，最多 200 项）\n") + rows.joined(separator: "\n"))
        }
        let bytes = try data(url, root: root, limit: 128 * 1024)
        guard !bytes.contains(0), let text = String(data: bytes, encoding: .utf8) else {
            throw SetupError("仅支持引用文本，请用附件按钮添加图片或文档。")
        }
        return try Attachment(name: name, text: text)
    }
}

package extension PiRuntime {
    func skillFiles() throws -> [URL] {
        let root = parent.appendingPathComponent("Resources").resolvingSymlinksInPath()
        return try resources().filter { $0.enabled && $0.kind.contains("技能") }.flatMap { item -> [URL] in
            let base = root.appendingPathComponent(item.id.uuidString).resolvingSymlinksInPath()
            guard base.deletingLastPathComponent().path == root.path else { return [] }
            let path = item.relativePath ?? (item.npm ? "node_modules/" + item.name : "")
            let folder = base.appendingPathComponent(path).resolvingSymlinksInPath()
            guard folder.path == base.path || folder.path.hasPrefix(base.path + "/") else { return [] }
            return WorkspaceFiles.paths(at: folder, query: "SKILL.md").filter {
                !$0.hasDirectoryPath && $0.lastPathComponent == "SKILL.md"
            }
        }
    }

    func skillReference(_ file: URL) throws -> Attachment {
        guard try skillFiles().contains(file) else { throw SetupError("技能已停用或更新。") }
        let bytes = try WorkspaceFiles.data(file, root: parent.appendingPathComponent("Resources"), limit: 128 * 1024)
        guard let text = String(data: bytes, encoding: .utf8) else { throw SetupError("技能内容无效。") }
        return try Attachment(name: tr("技能 · ") + file.deletingLastPathComponent().lastPathComponent, text: text)
    }

    func mcpNames() throws -> [String] {
        let raw = try JSONSerialization.jsonObject(with: Data(mcpText().utf8)) as? [String: Any]
        guard let servers = raw?["mcpServers"] as? [String: Any] else { throw SetupError("无法读取 MCP 服务。") }
        return servers.keys.sorted()
    }
}
