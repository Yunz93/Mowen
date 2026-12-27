// SPDX-License-Identifier: MPL-2.0
import ChatCore
import Foundation

extension LocalPi {
    struct History {
        let origin: String
        let title: String
        let turns: [[String]]
        let updated: Date
    }

    // Resolve the leaf before projecting text: tool output, thoughts, hidden
    // context and abandoned siblings must not reappear in a continued chat.
    func history(_ path: String) throws -> History {
        let lines = try data(path, limit: 32 << 20).split(separator: 10)
        let invalid = CocoaError(.fileReadCorruptFile)
        guard let first = lines.first, let header = try? Self.object(Data(first)), header["type"] as? String == "session",
              let session = header["id"] as? String, !session.isEmpty else { throw invalid }
        struct Entry {
            let parent: String?
            let role: String?
            let text: String
        }
        var entries: [String: Entry] = [:]
        var leaf: String?
        var name = ""
        for (index, line) in lines.dropFirst().enumerated() {
            try Task.checkCancellation()
            let row = try Self.object(Data(line))
            let id = row["id"] as? String ?? "#\(index)"
            guard entries[id] == nil else { throw invalid }
            let type = row["type"] as? String
            let parent = row["parentId"] == nil ? leaf : row["parentId"] as? String
            let message = type == "message" ? row["message"] as? Object : nil
            let role = message?["role"] as? String
            var text = ""
            if role == "user" || role == "assistant" {
                let content = message?["content"]
                text = (content as? String) ?? (content as? [Object] ?? []).compactMap {
                    $0["type"] as? String == "text" ? $0["text"] as? String : nil
                }.joined(separator: "\n")
            }
            if type == "session_info", let title = row["name"] as? String { name = title }
            entries[id] = Entry(parent: parent, role: role, text: text.trimmingCharacters(in: .whitespacesAndNewlines))
            leaf = id
        }
        var branch: [Entry] = []
        while let id = leaf {
            guard let entry = entries.removeValue(forKey: id) else { throw invalid }
            branch.append(entry)
            leaf = entry.parent
        }
        var turns: [[String]] = []
        var questions: [String] = [], answers: [String] = []
        func flush() {
            if !questions.isEmpty && !answers.isEmpty {
                turns.append([questions.joined(separator: "\n\n"), answers.joined(separator: "\n\n")])
                questions = []
                answers = []
            }
        }
        for entry in branch.reversed() {
            if entry.role == "user" {
                flush()
                if !entry.text.isEmpty { questions.append(entry.text) }
            } else if entry.role == "assistant", !questions.isEmpty, !entry.text.isEmpty {
                answers.append(entry.text)
            }
        }
        flush()
        guard let question = turns.first?.first else { throw invalid }
        let date = try root.appendingPathComponent(path).resourceValues(forKeys: [.contentModificationDateKey])
        let title = String((name.isEmpty ? question : name).prefix(64)).replacingOccurrences(of: "\n", with: " ")
        return History(origin: Self.hash(Data(session.utf8)), title: title, turns: turns,
                       updated: date.contentModificationDate ?? Date())
    }
}
