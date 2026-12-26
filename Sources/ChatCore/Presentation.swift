import Foundation

package struct HistorySection: Identifiable {
    package enum Period: String, CaseIterable {
        case pinned = "置顶", today = "今天", yesterday = "昨天", week = "最近七天", earlier = "更早"
    }
    package let id: Period
    package let chats: [Conversation]

    package static func group(_ chats: [Conversation], now: Date = Date(),
                              calendar: Calendar = .current) -> [HistorySection] {
        let today = calendar.startOfDay(for: now)
        let groups = Dictionary(grouping: chats) { chat -> Period in
            if chat.pinned { return .pinned }
            let day = calendar.startOfDay(for: chat.updated)
            switch calendar.dateComponents([.day], from: day, to: today).day ?? 0 {
            case ...0: return .today
            case 1: return .yesterday
            case 2...6: return .week
            default: return .earlier
            }
        }
        return Period.allCases.compactMap { period in
            guard let items = groups[period] else { return nil }
            return HistorySection(id: period, chats: items.sorted { $0.updated > $1.updated })
        }
    }
}

package extension Service {
    func modelChoices(from saved: [Service]) -> [Service] {
        var seen = Set<Service>()
        return ([self] + saved).filter { seen.insert($0).inserted }
    }

    var displayName: String {
        switch model {
        case "deepseek-v4-flash": return "DeepSeek V4 Flash"
        case "gpt-4o-mini": return "GPT-4o mini"
        case "gpt-5.6-luna": return "GPT-5.6 Luna"
        case "gpt-5.6-sol": return "GPT-5.6 Sol"
        case "gpt-5.6-terra": return "GPT-5.6 Terra"
        case "gemini-2.5-flash": return "Gemini 2.5 Flash"
        default: return model
        }
    }
}

/// Preserve fenced code verbatim while separating Markdown headings for native typography.
package enum ReplyBlock: Equatable {
    case body(String)
    case heading(String)
    case code(String)

    package static func parse(_ text: String, splitParagraphs: Bool = false) -> [ReplyBlock] {
        var result: [ReplyBlock] = []
        var lines: [String] = []
        var code = false
        func flush() {
            if code {
                result.append(.code(lines.joined(separator: "\n")))
            } else {
                let body = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !body.isEmpty { result.append(.body(body)) }
            }
            lines.removeAll(keepingCapacity: true)
        }
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("```") && (code || !line.dropFirst(3).contains("```")) {
                flush()
                code.toggle()
            } else if !code && splitParagraphs && line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                flush()
            } else if !code, let prefix = ["# ", "## ", "### "].first(where: { line.hasPrefix($0) }) {
                flush()
                result.append(.heading(String(line.dropFirst(prefix.count))))
            } else {
                lines.append(line)
            }
        }
        flush()
        return result
    }
}

package enum ReplyControls {
    case hidden, toolbar, hoverMenu, retryLink

    package static func presentation(compact: Bool, streaming: Bool, interrupted: Bool, canRetry: Bool) -> Self {
        if streaming { return .hidden }
        if !compact && canRetry { return .toolbar }
        return interrupted && canRetry ? .retryLink : .hoverMenu
    }
}

package extension Conversation {
    func searchPreview(_ query: String) -> String? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !title.localizedCaseInsensitiveContains(term) else { return nil }
        for message in messages {
            let text = message.text
            guard let range = text.localizedStandardRange(of: term) else { continue }
            let start = text.index(range.lowerBound, offsetBy: -6, limitedBy: text.startIndex) ?? text.startIndex
            let sample = text[start...].prefix(72).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let plain = sample.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            return (start == text.startIndex ? "" : "…") + plain
        }
        return nil
    }
}
