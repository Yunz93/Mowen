// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

struct RecoveryState: Codable, Equatable, Sendable {
    struct Edit: Codable, Equatable, Sendable {
        let chat: UUID
        let original: WorkspaceTextFile
        let text: String
    }
    struct Rules: Codable, Equatable, Sendable {
        let chat: UUID
        let root: URL
        let original: String?
        let text: String
    }
    var drafts: [UUID: Draft] = [:]
    var edits: [Edit] = []
    var rules: [Rules] = []
    var hasChanges: Bool { !edits.isEmpty || !rules.isEmpty }

    func history(in library: Library) -> [Conversation] {
        var retained = Set(edits.map(\.chat))
        retained.formUnion(rules.map(\.chat))
        retained.formUnion(library.chats.compactMap(\.supervisor))
        retained.formUnion(library.chats.compactMap(\.parent))
        return library.chats.filter {
            !$0.isEmptyComposer || drafts[$0.id]?.empty == false || retained.contains($0.id)
        }
    }

    func save(to url: URL) throws {
        let fm = FileManager.default
        if !hasChanges && drafts.isEmpty {
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            return
        }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(self).write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func read(_ url: URL) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        return try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

@MainActor
final class QuitGuard: NSObject, NSApplicationDelegate {
    let miniStatus = MiniStatusItem()

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    static let update = UpdateRestart()
    func applicationWillTerminate(_ notification: Notification) {
        miniStatus.remove()
    }
    static var check: (() -> NSApplication.TerminateReply)?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.update.resolve(Self.check?() ?? .terminateNow)
    }

    static func finishDeferredQuit(allow: Bool) {
        let decision = update.resolve(allow ? .terminateNow : .terminateCancel)
        NSApp.reply(toApplicationShouldTerminate: decision == .terminateNow)
    }
}

// Schedule only the latest state. Before a queue transfer or quit, synchronously
// drain preceding writes so an old debounce cannot resurrect a removed draft.
@MainActor
final class RecoveryWriter {
    private let io = DispatchQueue(label: "mowen.draft-recovery", qos: .utility)
    private var pending: Task<Void, Never>?
    func schedule(_ value: RecoveryState, to url: URL, failed: @escaping () -> Void) {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let ok = await withCheckedContinuation { result in
                io.async { result.resume(returning: (try? value.save(to: url)) != nil) }
            }
            if !ok && !Task.isCancelled { failed() }
        }
    }

    func flush(_ value: RecoveryState, to url: URL) throws {
        pending?.cancel()
        try io.sync { try value.save(to: url) }
    }
}
