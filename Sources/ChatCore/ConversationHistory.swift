// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Derive lineage from durable parent and reply IDs, including chats saved before the tree UI.
package struct ConversationBranch: Identifiable, Equatable {
    package let id: UUID
    package let title: String
    package let depth: Int
    package let forkTurn: Int?
    package let turns: Int
    package let hasChildren: Bool
    package let missingParent: Bool

    package static func family(in library: Library, collapsed: Set<UUID> = []) -> [Self] {
        let byID = Dictionary(uniqueKeysWithValues: library.chats.map { ($0.id, $0) })
        guard var root = byID[library.selected] else { return [] }
        var visited = Set<UUID>()
        while let parent = root.parent.flatMap({ byID[$0] }), visited.insert(root.id).inserted {
            root = parent
        }
        // Keep siblings accessible after a common parent was deleted.
        let children = Dictionary(grouping: library.chats, by: \.parent)
        let roots = root.parent.flatMap { byID[$0] == nil ? children[$0] : nil } ?? [root]
        var stack = roots.reversed().map { ($0, 0) }
        var result: [Self] = []
        visited.removeAll()
        while let (chat, depth) = stack.popLast() {
            guard visited.insert(chat.id).inserted else { continue }
            let parent = chat.parent.flatMap { byID[$0] }
            var shared = 0
            if let parent {
                for (a, b) in zip(parent.messages, chat.messages) {
                    guard a.id == b.id else { break }
                    if a.role == .assistant { shared += 1 }
                }
            }
            let next = children[chat.id] ?? []
            result.append(Self(id: chat.id, title: chat.title, depth: depth,
                               forkTurn: shared == 0 ? nil : shared, turns: chat.messages.count / 2,
                               hasChildren: !next.isEmpty, missingParent: chat.parent != nil && parent == nil))
            if !collapsed.contains(chat.id) {
                stack.append(contentsOf: next.reversed().map { ($0, depth + 1) })
            }
        }
        return result
    }
}

package struct ConversationTurn: Identifiable, Sendable {
    package let id: UUID
    package let number: Int
    package let prompt: String
    package let completed: Bool

    package static func history(_ chat: Conversation, running: Bool) -> [Self] {
        var result: [Self] = []
        for i in stride(from: 1, to: chat.messages.count, by: 2).reversed() {
            let answer = chat.messages[i]
            guard answer.role == .assistant, !running || i != chat.messages.count - 1 else { continue }
            let prompt = chat.messages[i - 1]
            let title = prompt.text.isEmpty ? prompt.files?.first?.name ?? tr("图片对话") : prompt.text
            result.append(Self(id: answer.id, number: i / 2 + 1,
                               prompt: String(title.prefix(100)).replacingOccurrences(of: "\n", with: " "),
                               completed: !answer.interrupted))
        }
        return result
    }
}
