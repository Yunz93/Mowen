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
    package static func estimates(_ rows: [ModelUsage]) -> [String] {
        ["USD", "CNY"].compactMap { code -> String? in
            let total = rows.lazy.filter { $0.currency == code && $0.requests > $0.unpriced }
                .reduce(0.0) { $0 + $1.cost }
            return total > 0 ? amount(total, currency: code) : nil
        }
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

package enum ActivityState: Int {
    case approval, running, queued, failed, interrupted, finished

    package static func resolve(_ chat: Conversation, approval: Bool, running: Bool, failed: Bool) -> Self? {
        if approval { return .approval }
        if running { return .running }
        if failed { return .failed }
        if chat.queued?.isEmpty == false { return .queued }
        guard let last = chat.messages.last else { return nil }
        return last.interrupted || last.role != .assistant ? .interrupted : .finished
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
