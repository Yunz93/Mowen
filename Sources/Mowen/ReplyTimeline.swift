// SPDX-License-Identifier: MPL-2.0
import ChatCore
import Foundation

enum ReplyPart: Equatable {
    case text(String)
    case tools([ToolStep])
}

extension LocalPi {
    // Older SQLite rows have no offsets. Only use the selected chat's matching
    // checkpoint to locate boundaries in text we already have. Never import
    // transcript content, command arguments or tool output from the Pi log.
    func replyOffsets(for chat: Conversation) async throws -> [UUID: [Int]] {
        let legacy = chat.messages.filter {
            $0.role == .assistant && !$0.interrupted && !$0.text.isEmpty &&
                $0.steps?.first != nil && $0.steps?.allSatisfy { $0.textOffset == nil } == true
        }
        guard !legacy.isEmpty else { return [:] }
        let id = chat.id.uuidString.lowercased()
        let files = try children("Agent/sessions/" + id).filter { $0.hasSuffix("_" + id + ".jsonl") }
        guard files.count == 1 else { return [:] }
        let lines = try data(files[0], limit: 64 << 20).split(separator: 10)
        guard let first = lines.first else { return [:] }
        let header = try Self.object(Data(first))
        guard header["type"] as? String == "session", header["id"] as? String == id else { return [:] }

        struct Entry {
            let parent: String?
            let text: String
            let tool: String?
            let checkpoint: UUID?
        }
        var entries: [String: Entry] = [:]
        var marks: [UUID: String] = [:]
        for line in lines.dropFirst() {
            try Task.checkCancellation()
            let row = try Self.object(Data(line))
            guard let key = row["id"] as? String, entries[key] == nil else { return [:] }
            let parent = row["parentId"] as? String
            if let parent, entries[parent] == nil { return [:] }
            let message = row["type"] as? String == "message" ? row["message"] as? Object : nil
            let role = message?["role"] as? String
            var text = ""
            if role == "assistant", let content = message?["content"] as? [Object] {
                text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
            }
            let tool = role == "toolResult" ? message?["toolName"] as? String : nil
            var checkpoint: UUID?
            if row["type"] as? String == "custom", row["customType"] as? String == "mowen.completed",
               let value = row["data"] as? String, let reply = UUID(uuidString: value) {
                checkpoint = reply
                marks[reply] = key
            }
            entries[key] = Entry(parent: parent, text: text, tool: tool, checkpoint: checkpoint)
        }

        var result: [UUID: [Int]] = [:]
        for reply in legacy {
            guard let mark = marks[reply.id], let steps = reply.steps else { continue }
            var path: [Entry] = []
            var cursor = entries[mark]?.parent
            while let key = cursor, let entry = entries[key], entry.checkpoint == nil {
                try Task.checkCancellation()
                path.append(entry)
                cursor = entry.parent
            }
            var text = ""
            var offsets: [Int] = []
            var tools: [String] = []
            for entry in path.reversed() {
                text += entry.text
                if let tool = entry.tool {
                    tools.append(tool)
                    offsets.append(text.utf8.count)
                }
            }
            guard text.utf8.elementsEqual(reply.text.utf8), tools == steps.map(\.name) else { continue }
            result[reply.id] = offsets
        }
        return result
    }
}

extension Message {
    // Offsets count bytes, not Swift Characters. A poll may finish several tools
    // at one position, or deliver several positions in one snapshot.
    func replyParts(recovered: [Int]? = nil) -> [ReplyPart] {
        guard let steps, !steps.isEmpty else { return text.isEmpty ? [] : [.text(text)] }
        let bytes = text.utf8
        var parts: [ReplyPart] = []
        var cursor = bytes.startIndex
        var index = 0
        func offset(_ i: Int) -> Int? {
            if let recovered, recovered.count == steps.count { return recovered[i] }
            return steps[i].textOffset
        }
        while index < steps.count {
            guard let position = offset(index), position >= 0, position <= bytes.count,
                  let end = bytes.index(bytes.startIndex, offsetBy: position, limitedBy: bytes.endIndex),
                  end >= cursor, end == bytes.endIndex || bytes[end] & 0xC0 != 0x80 else {
                return text.isEmpty ? [.tools(steps)] : [.tools(steps), .text(text)]
            }
            if cursor < end {
                parts.append(.text(String(decoding: bytes[cursor..<end], as: UTF8.self)))
            }
            let start = index
            repeat { index += 1 } while index < steps.count && offset(index) == position
            parts.append(.tools(Array(steps[start..<index])))
            cursor = end
        }
        if cursor < bytes.endIndex {
            parts.append(.text(String(decoding: bytes[cursor...], as: UTF8.self)))
        }
        return parts
    }

    func readableText(recovered: [Int]? = nil) -> String {
        guard role == .assistant, steps?.isEmpty == false else { return text }
        return replyParts(recovered: recovered).compactMap { part -> String? in
            guard case .text(let body) = part else { return nil }
            return body
        }.joined(separator: "\n\n")
    }
}
