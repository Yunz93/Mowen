// SPDX-License-Identifier: MPL-2.0
import Foundation

package struct ModelUsage: Codable, Equatable {
    package let provider, model: String
    package var input, output, cache, tokens, requests, unpriced: UInt64
    package var cost: Double

    private mutating func include(_ row: ModelUsage) {
        input += row.input
        output += row.output
        cache += row.cache
        tokens += row.tokens
        requests += row.requests
        unpriced += row.unpriced
        cost += row.cost
    }

    package static func report(_ chats: [Conversation]) -> [ModelUsage] {
        struct Key: Hashable { let provider, model: String }
        var rows = [Key: ModelUsage]()
        for chat in chats {
            for row in chat.meter ?? [] {
                let key = Key(provider: row.provider, model: row.model)
                if rows[key] == nil { rows[key] = row }
                else { rows[key]?.include(row) }
            }
        }
        return rows.values.sorted { ($0.tokens, $0.provider, $0.model) > ($1.tokens, $1.provider, $1.model) }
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
