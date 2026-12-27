// SPDX-License-Identifier: MPL-2.0
import Foundation
import Observation

/// Built-ins follow the current language. User text stays verbatim and local.
@MainActor @Observable
package final class PromptLibrary {
    private let runtime: PiRuntime
    package private(set) var project: UUID?
    package private(set) var personal: [QuickPrompt] = []
    package private(set) var local: [QuickPrompt] = []
    package private(set) var error: String?
    package private(set) var revision = UUID()

    package var builtIns: [QuickPrompt] {
        QuickPrompt.templates + (project == nil ? [] : QuickPrompt.projectTemplates)
    }
    package var templates: [QuickPrompt] { local + personal + builtIns }

    package init(runtime: PiRuntime) {
        self.runtime = runtime
        reload()
    }

    func select(_ id: UUID?) {
        guard project != id else { return }
        project = id
        reload()
    }

    package func reload() {
        local = []
        personal = []
        error = nil
        do {
            personal = try read(project: nil)
            if let project { local = try read(project: project) }
        } catch { self.error = tr("无法读取模板。已保留原文件。") }
        revision = UUID()
    }

    private func folder(for scope: UUID?) throws -> URL {
        let root = runtime.parent.resolvingSymlinksInPath()
        guard let scope else { return root }
        let directory = TurnReport.folder(runtime, project: scope)
        let expected = root.appendingPathComponent("Changes/\(scope.uuidString.lowercased())")
        guard directory.resolvingSymlinksInPath().path == expected.path else {
            throw SetupError("工作目录已失效，请重新选择。")
        }
        return directory
    }

    private func read(project scope: UUID?) throws -> [QuickPrompt] {
        let folder = try folder(for: scope)
        let url = folder.appendingPathComponent("templates.json")
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try WorkspaceFiles.data(url, root: folder, limit: Self.limit)
            let list = try JSONDecoder().decode([QuickPrompt].self, from: data)
            guard Set(list.map(\.id)).count == list.count, list.allSatisfy({ $0.shortcut == nil }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return list
        }
        let actions = folder.appendingPathComponent("actions.txt")
        guard scope != nil, FileManager.default.fileExists(atPath: actions.path) else { return [] }
        let data = try WorkspaceFiles.data(actions, root: folder, limit: Self.limit)
        guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        var seen = Set<String>()
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let value = line.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty, seen.insert(value).inserted else { return nil }
            return QuickPrompt(id: UUID().uuidString, title: String(value.prefix(64)), body: value)
        }
    }

    package func save(_ original: QuickPrompt?, title: String, body: String, project scope: UUID?) throws {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SetupError("请填写模板名称和内容。")
        }
        var list = scope == nil ? personal : local
        if list.contains(where: { $0.id != original?.id && $0.title.caseInsensitiveCompare(name) == .orderedSame }) {
            throw SetupError("此范围已有同名模板。")
        }
        let item = QuickPrompt(id: original?.id ?? UUID().uuidString, title: name, body: body)
        if let original {
            guard let i = list.firstIndex(of: original) else { throw SetupError("模板已变动，请重新打开。") }
            list[i] = item
        } else {
            list.insert(item, at: 0)
        }
        try persist(list, project: scope)
    }

    package func remove(_ item: QuickPrompt, project scope: UUID?) throws {
        var list = scope == nil ? personal : local
        guard let i = list.firstIndex(of: item) else { throw SetupError("模板已变动，请重新打开。") }
        list.remove(at: i)
        try persist(list, project: scope)
    }

    private static let limit = 4 * 1024 * 1024

    private func persist(_ list: [QuickPrompt], project scope: UUID?) throws {
        guard error == nil, scope == nil || scope == project else { throw SetupError("模板已变动，请重新打开。") }
        let folder = try folder(for: scope)
        // Legacy lines receive transient IDs until the first save. Compare their text.
        let previous = scope == nil ? personal : local
        let current = try read(project: scope)
        guard current.elementsEqual(previous, by: { $0.title == $1.title && $0.body == $1.body }) else {
            throw SetupError("模板已变动，请重新打开。")
        }
        let data = try JSONEncoder().encode(list)
        guard data.count <= Self.limit else { throw SetupError("模板库已超过 4 MB。") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: folder.appendingPathComponent("templates.json"), options: .atomic)
        if scope == nil { personal = list } else { local = list }
        revision = UUID()
    }
}
