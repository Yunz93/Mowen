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

/// Store positions only. Reuse the order, never a stale copy of a streamed chat.
package final class HistoryOrder {
    private struct Key: Equatable {
        let id: UUID
        let updated: Date
        let pinned: Bool
    }
    private var keys: [Key] = []
    private var day: Date?
    private var order: [(HistorySection.Period, [Int])] = []
    package init() {}
    package func groups(_ chats: [Conversation], now: Date = Date()) -> [HistorySection] {
        let today = Calendar.current.startOfDay(for: now)
        let next = chats.map { Key(id: $0.id, updated: $0.updated, pinned: $0.pinned) }
        if today != day || next != keys {
            keys = next
            day = today
            let sections = HistorySection.group(chats, now: now)
            let positions = Dictionary(uniqueKeysWithValues: chats.enumerated().map { ($1.id, $0) })
            order = sections.map { section in (section.id, section.chats.compactMap { positions[$0.id] }) }
            return sections
        }
        return order.map { period, indices in HistorySection(id: period, chats: indices.map { chats[$0] }) }
    }
}

package struct HistoryHit: Identifiable, Sendable, Equatable {
    package enum Location: Equatable, Sendable {
        case message(UUID), group(UUID), project(UUID, String?), event(UUID, UUID)
    }
    package let location: Location?
    package let id: UUID
    package let index: Int
    package let title: String
    package let snippet: String?
    package let pinned, group: Bool
    package let updated: Date

    // Search one immutable snapshot per query off the UI actor. Moving the
    // selection must not rescan messages or copy full conversations.
    package enum Scope: Hashable, Sendable {
        case all, groups, attachments, week, project(UUID)
    }

    package static func search(_ chats: [Conversation], query: String, scope: Scope = .all) async throws -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let week = scope == .week ? Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: Date())) : nil
        var hits = [Self]()
        for chat in chats {
            try Task.checkCancellation()
            switch scope {
            case .all: break
            case .groups: guard chat.group != nil else { continue }
            case .attachments: guard chat.messages.contains(where: { !$0.images.isEmpty || $0.files?.isEmpty == false }) else { continue }
            case .week: guard chat.updated >= (week ?? .distantPast) else { continue }
            case .project(let id): guard chat.project == id else { continue }
            }
            if let hit = chat.searchHit(term, index: hits.count, cancelled: { Task.isCancelled }) {
                hits.append(hit)
            }
        }
        try Task.checkCancellation()
        return hits
    }
}

package extension Conversation {
    func searchPreview(_ query: String) -> String? {
        searchHit(query.trimmingCharacters(in: .whitespacesAndNewlines), index: 0)?.snippet
    }
}

extension Conversation {
    func searchHit(_ term: String, index: Int, cancelled: () -> Bool = { false }) -> HistoryHit? {
        let name = title
        var location: HistoryHit.Location?
        func hit(_ text: String? = nil) -> HistoryHit {
            HistoryHit(location: location, id: id, index: index, title: name, snippet: text,
                       pinned: pinned, group: group != nil, updated: updated)
        }
        if term.isEmpty { return hit() }
        func match(_ text: String) -> HistoryHit? {
            guard let range = text.localizedStandardRange(of: term) else { return nil }
            let start = text.index(range.lowerBound, offsetBy: -6, limitedBy: text.startIndex) ?? text.startIndex
            let sample = text[start...].prefix(72).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let plain = sample.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            return hit((start == text.startIndex ? "" : "…") + plain)
        }
        // A concrete task should open even when the brief mentions the same file.
        if let projects = group?.projects {
            var titleHit: HistoryHit?
            for run in projects.reversed() {
                for task in run.tasks {
                    if cancelled() { return nil }
                    location = .project(run.id, task.id)
                    let path = task.spec.path
                    if path.caseInsensitiveCompare(term) == .orderedSame ||
                        path.split(separator: "/").last.map({ String($0).caseInsensitiveCompare(term) == .orderedSame }) == true {
                        return hit(path)
                    }
                    if titleHit == nil { titleHit = match(task.spec.title) }
                }
            }
            if let titleHit { return titleHit }
            location = nil
        }
        if name.localizedStandardContains(term) { return hit() }
        for message in messages.reversed() {
            location = .message(message.id)
            if cancelled() { return nil }
            if let item = match(message.text) { return item }
            if let bot = message.botName, let item = match(bot) { return item }
            for file in message.files ?? [] {
                if let item = match(file.name) { return item }
            }
        }
        location = nil
        if let bot = assistant?.bot, let item = match(bot.name) { return item }
        guard let group else { return nil }
        if let item = match(group.config.goal) { return item }
        for turn in group.turns.reversed() {
            if cancelled() { return nil }
            location = .group(turn.id)
            if let item = match(turn.question) { return item }
            for reply in turn.replies.reversed() where !reply.stale {
                if cancelled() { return nil }
                location = .group(reply.id)
                if let item = match(reply.bot.name) ?? match(reply.text) { return item }
            }
        }
        for run in (group.projects ?? []).reversed() {
            location = .project(run.id, nil)
            if cancelled() { return nil }
            if let item = match(run.goal) ?? match(run.summary) { return item }
            if let issue = run.issue, let item = match(issue) { return item }
            for task in run.tasks {
                location = .project(run.id, task.id)
                if let item = match(task.spec.path) { return item }
                if let bot = run.bot(task.owner), let item = match(bot.name) { return item }
            }
            for event in run.events.reversed() {
                location = .event(run.id,event.id)
                if cancelled() { return nil }
                if let item = match(event.text) { return item }
            }
        }
        location = nil
        for run in (group.teams ?? []).reversed() {
            if let item = match(run.goal) { return item }
            for entry in run.entries.reversed() {
                if cancelled() { return nil }
                if let item = match(entry.text) { return item }
            }
        }
        return nil
    }
}
