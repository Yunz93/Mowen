// SPDX-License-Identifier: MPL-2.0
import ChatCore
import CryptoKit
import Darwin
import Foundation

/// The CLI works in a private HOME. Publish only confirmed directories and the CLI's
/// own lock file. Exchanging rather than deleting leaves the originals available for undo.
struct SkillBackups: Sendable {
    let home: URL
    let root: URL
    static let lock = ".agents/.skill-lock.json"
    static let changed = SetupError("技能或安装记录已变动，请重新检查。")
    static let unsafe = SetupError("无法安全备份技能。请检查目录、链接和文件权限。")
    private var fm: FileManager { .default }

    struct Item: Codable, Equatable, Sendable {
        let path: String
        let before, after: Data
    }
    struct Record: Codable, Identifiable, Equatable, Sendable {
        let id: UUID
        let date: Date
        let names: [String]
        let items: [Item]
    }

    func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }
    private func file(_ path: String, in base: URL) throws -> URL {
        let name = (path as NSString).lastPathComponent
        guard path == Self.lock || (SkillUpdateTool.safeName(name) && AgentSkill.installationRoots.contains {
            path == $0 + "/" + name
        }) else { throw Self.unsafe }
        let url = base.appendingPathComponent(path)
        guard url.resolvingSymlinksInPath().path == url.path else { throw Self.unsafe }
        return url
    }

    /// Hash the whole installation, not just SKILL.md. Don't follow links or open devices.
    func stamp(_ path: String, in base: URL) throws -> Data {
        let url = try file(path, in: base)
        var hash = SHA256()
        var count = 0, bytes = 0
        func visit(_ node: URL, _ relative: String, _ depth: Int) throws {
            count += 1
            guard count <= 10000, depth <= 48 else { throw Self.unsafe }
            let info = try fm.attributesOfItem(atPath: node.path)
            let directory = info[.type] as? FileAttributeType == .typeDirectory
            guard directory || info[.type] as? FileAttributeType == .typeRegular,
                  depth != 0 || directory == (path != Self.lock) else { throw Self.unsafe }
            let permissions = (info[.posixPermissions] as? NSNumber)?.intValue ?? 0
            hash.update(data: Data("\(relative)\0\(permissions)\0\(directory)\0".utf8))
            if directory {
                for child in try fm.contentsOfDirectory(atPath: node.path).sorted() {
                    try visit(node.appendingPathComponent(child), relative + "/" + child, depth + 1)
                }
            } else {
                try WorkspaceFiles.validate(node, root: base)
                let handle = try FileHandle(forReadingFrom: node)
                defer { try? handle.close() }
                var content = SHA256()
                while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                    bytes += chunk.count
                    guard bytes <= 128 << 20 else { throw Self.unsafe }
                    content.update(data: chunk)
                }
                hash.update(data: Data(content.finalize()))
            }
        }
        try visit(url, "", 0)
        return Data(hash.finalize())
    }

    func prepare(_ id: UUID, expected: [String: Data]) throws {
        guard expected[Self.lock] != nil, expected.count > 1,
              root.resolvingSymlinksInPath().path == root.path else { throw Self.unsafe }
        let stage = folder(id)
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for (path, fingerprint) in expected {
            let source = try file(path, in: home)
            let target = try file(path, in: stage)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: target)
            guard try stamp(path, in: stage) == fingerprint else { throw Self.changed }
        }
    }

    func records() -> [Record] {
        guard root.resolvingSymlinksInPath().path == root.path,
              let dirs = try? fm.contentsOfDirectory(atPath: root.path) else { return [] }
        return dirs.compactMap { value -> Record? in
            guard let id = UUID(uuidString: value), let record = try? read(id), record.id == id else { return nil }
            return record
        }.sorted { $0.date > $1.date }
    }

    private func read(_ id: UUID) throws -> Record {
        let dir = folder(id)
        guard dir.resolvingSymlinksInPath().path == dir.path else { throw Self.unsafe }
        let bytes = try WorkspaceFiles.data(dir.appendingPathComponent("backup.json"), root: dir, limit: 1024 * 1024)
        return try JSONDecoder().decode(Record.self, from: bytes)
    }

    func publish(_ id: UUID, selected: [String: String], expected: [String: Data]) throws {
        let stage = folder(id)
        let paths = selected.values.sorted() + [Self.lock]
        let items = try paths.map { path -> Item in
            guard let before = expected[path] else { throw Self.changed }
            if path == Self.lock {
                // The CLI replaces the lock with a new file. Don't loosen an existing private mode.
                let original = try file(path, in: home), replacement = try file(path, in: stage)
                try WorkspaceFiles.validate(replacement, root: stage)
                guard let mode = try fm.attributesOfItem(atPath: original.path)[.posixPermissions] as? NSNumber else {
                    throw Self.unsafe
                }
                try fm.setAttributes([.posixPermissions: mode.intValue & 0o666], ofItemAtPath: replacement.path)
            } else {
                let data = try WorkspaceFiles.data(stage.appendingPathComponent(path + "/SKILL.md"), root: stage, limit: 128 * 1024)
                guard AgentSkill.validDocument(data), let name = selected.first(where: { $0.value == path })?.key,
                      AgentSkill.documentName(data) == name else { throw Self.unsafe }
            }
            return Item(path: path, before: before, after: try stamp(path, in: stage))
        }
        let record = Record(id: id, date: Date(), names: selected.keys.sorted(), items: items)
        try exchange(record, restoring: false)
    }

    func restore(_ record: Record) throws {
        guard try read(record.id) == record else { throw Self.changed }
        try exchange(record, restoring: true)
        // Only remove the just-restored private copy, not any live installation.
        try? fm.removeItem(at: folder(record.id).appendingPathComponent("backup.json"))
        try? fm.removeItem(at: folder(record.id))
    }

    private func exchange(_ record: Record, restoring: Bool) throws {
        let stage = folder(record.id)
        let paths = record.items.map(\.path)
        guard !record.names.isEmpty, paths.count == record.names.count + 1, paths.last == Self.lock,
              Set(paths).count == paths.count, stage.resolvingSymlinksInPath().path == stage.path else { throw Self.unsafe }
        // Preflight every directory before touching any of them, outside the CLI mutex.
        for item in record.items {
            guard try stamp(item.path, in: home) == (restoring ? item.after : item.before),
                  try stamp(item.path, in: stage) == (restoring ? item.before : item.after) else { throw Self.changed }
        }
        let lock = try file(Self.lock, in: home)
        let mutex = lock.appendingPathExtension("lock")
        let token = Data(UUID().uuidString.utf8)
        do { try token.write(to: mutex, options: .withoutOverwriting) } catch { throw Self.changed }
        defer { if (try? Data(contentsOf: mutex)) == token { try? fm.removeItem(at: mutex) } }
        if !restoring {
            try JSONEncoder().encode(record).write(to: stage.appendingPathComponent("backup.json"), options: .withoutOverwriting)
        }
        var swapped: [(URL, URL)] = []
        do {
            for item in record.items {
                let a = try file(item.path, in: home), b = try file(item.path, in: stage)
                guard try Data(contentsOf: mutex) == token else { throw Self.changed }
                try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: mutex.path)
                guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else { throw Self.unsafe }
                swapped.append((a, b))
                // Verify what was actually exchanged, including edits racing preflight.
                guard try stamp(item.path, in: stage) == (restoring ? item.after : item.before),
                      try stamp(item.path, in: home) == (restoring ? item.before : item.after) else { throw Self.changed }
            }
        } catch {
            var recovered = true
            for (a, b) in swapped.reversed() {
                if renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) != 0 { recovered = false }
            }
            if !recovered { throw SetupError("未能完全还原，请在访达中检查技能备份。") }
            if !restoring { try? fm.removeItem(at: stage.appendingPathComponent("backup.json")) }
            throw error
        }
    }
}
