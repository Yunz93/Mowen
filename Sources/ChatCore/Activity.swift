// SPDX-License-Identifier: MPL-2.0
import Foundation

package struct ModelUsage: Codable, Equatable {
    package let provider, model: String
    package var input, output, cache, tokens, requests, unpriced: UInt64
    package var cost: Double
    package var currency: String? = nil

    package static func millions<T: BinaryInteger>(_ tokens: T) -> String {
        (Decimal(UInt64(clamping: tokens)) / 1_000_000).formatted(.number.precision(.fractionLength(0...6)))
    }

    package static func amount(_ value: Double, currency: String) -> String {
        currency + " " + value.formatted(.number.precision(.fractionLength(2...9)))
    }

    // Only versioned equivalents contribute to the headline. The old Pi USD
    // estimates remain available on their original rows.
    package static func estimatedCosts(_ rows: [ModelUsage]) -> [(currency: String, amount: Double)] {
        ["USD", "CNY"].compactMap { code -> (currency: String, amount: Double)? in
            let total = rows.lazy.filter { $0.currency == code && $0.requests > $0.unpriced }
                .reduce(0.0) { $0 + $1.cost }
            return total > 0 ? (code, total) : nil
        }
    }

    package static func estimates(_ rows: [ModelUsage]) -> [String] {
        estimatedCosts(rows).map { amount($0.amount, currency: $0.currency) }
    }

    package static func equivalent(_ rows: [ModelUsage]) -> String? {
        let amounts = estimates(rows)
        return amounts.isEmpty ? nil : amounts.joined(separator: " · ")
    }

    private mutating func include(_ row: ModelUsage) {
        input += row.input
        output += row.output
        cache += row.cache
        tokens += row.tokens
        requests += row.requests
        unpriced += row.unpriced
        cost += row.cost
    }

    package struct Key: Hashable { let provider, model: String; let currency: String? }
    package var key: Key { Key(provider: provider, model: model, currency: currency) }

    package static func report(_ chats: [Conversation]) -> [ModelUsage] {
        var rows = [Key: ModelUsage]()
        for chat in chats {
            for row in chat.meter ?? [] {
                let key = row.key
                if rows[key] == nil { rows[key] = row }
                else { rows[key]?.include(row) }
            }
        }
        return rows.values.sorted { ($0.tokens, $0.provider, $0.model, $0.currency ?? "") > ($1.tokens, $1.provider, $1.model, $1.currency ?? "") }
    }
}

package struct UsageBreakdown {
    package enum Part: CaseIterable { case input, output, cache, other }

    package struct Model: Identifiable {
        package struct ID: Hashable { package let provider, model: String }
        package let id: ID
        package let rows: [ModelUsage]
        package let tokens: UInt64
    }

    package let total: UInt64
    package let models: [Model]
    package let counts: [Part: UInt64]

    package init(_ rows: [ModelUsage]) {
        var parts = [Part: UInt64]()
        for row in rows {
            // Provider totals are authoritative. Never draw an overlapping breakdown.
            guard row.input <= row.tokens, row.output <= row.tokens - row.input,
                  row.cache <= row.tokens - row.input - row.output else {
                parts[.other, default: 0] += row.tokens
                continue
            }
            parts[.input, default: 0] += row.input
            parts[.output, default: 0] += row.output
            parts[.cache, default: 0] += row.cache
            parts[.other, default: 0] += row.tokens - row.input - row.output - row.cache
        }
        counts = parts
        total = parts.values.reduce(0, +)
        // Split by currency for billing only; a model has one bar across all its rows.
        let groups = Dictionary(grouping: rows) { Model.ID(provider: $0.provider, model: $0.model) }
        models = groups.map { key, values in
            Model(id: key, rows: values, tokens: values.reduce(0) { $0 + $1.tokens })
        }.sorted {
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            return ($0.id.provider, $0.id.model) < ($1.id.provider, $1.id.model)
        }
    }

    package func share(_ tokens: UInt64) -> Double {
        total == 0 ? 0 : Double(tokens) / Double(total)
    }
}

package enum ActivityState: Int {
    case approval, running, queued, failed, interrupted, finished

    package static func resolve(_ chat: Conversation, approval: Bool, running: Bool, failed: Bool) -> Self? {
        if approval { return .approval }
        if running { return .running }
        if failed { return .failed }
        if chat.queued?.isEmpty == false { return .queued }
        if let run = chat.group?.projects?.last, run.open {
            if run.paused { return .interrupted }
            if run.phase == "failed" || run.tasks.contains(where: { $0.state == "failed" }) { return .failed }
            return .approval
        }
        if let team = chat.group?.teams?.last, team.open {
            if team.paused { return .interrupted }
            if team.phase == .failed { return .failed }
            return .approval
        }
        if let group = chat.group, let turn = group.plan ?? group.turns.last {
            if turn.replies.contains(where: { !$0.stale && $0.state == .failed }) { return .failed }
            if turn.replies.contains(where: { !$0.stale && $0.state == .stopped }) { return .interrupted }
            return .finished
        }
        guard let last = chat.messages.last else { return nil }
        return last.interrupted || last.role != .assistant ? .interrupted : .finished
    }

    static func notification(previous: UUID?, pending: UUID?, ended: Bool, failed: Bool,
                             compacting: Bool, last: Message?) -> ActivityState? {
        if let pending, pending != previous { return .approval }
        guard ended else { return nil }
        if failed { return .failed }
        guard !compacting, let last, last.role == .assistant, !last.interrupted else { return nil }
        return .finished
    }

    package var title: String {
        switch self {
        case .approval: tr("等待审批")
        case .running: tr("进行中")
        case .queued: tr("排队中")
        case .failed: tr("失败")
        case .interrupted: tr("已中断")
        case .finished: tr("已完成")
        }
    }
}
