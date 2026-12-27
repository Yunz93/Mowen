// SPDX-License-Identifier: MPL-2.0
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
        // Calendar boundaries account for short and long days without calendar work per chat.
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let week = calendar.date(byAdding: .day, value: -6, to: today) ?? yesterday
        let groups = Dictionary(grouping: chats.indices) { i -> Period in
            let chat = chats[i]
            if chat.pinned { return .pinned }
            if chat.updated >= today { return .today }
            if chat.updated >= yesterday { return .yesterday }
            if chat.updated >= week { return .week }
            return .earlier
        }
        return Period.allCases.compactMap { period in
            guard let items = groups[period] else { return nil }
            let indices = items.sorted { chats[$0].updated > chats[$1].updated }
            return HistorySection(id: period, chats: indices.map { chats[$0] })
        }
    }
}

package extension Service {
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
