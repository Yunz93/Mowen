// SPDX-License-Identifier: MPL-2.0
import Foundation

package struct BotProfile: Identifiable, Codable, Equatable {
    package var id = UUID()
    package var name: String
    package var symbol: String
    package var role: String
    package var prompt: String
    package var service: Service
    package var capability: BotCapability?
    package var read: Bool

    package init(name: String = "", symbol: String = "sparkles", role: String = "", prompt: String = "",
                 service: Service, read: Bool = false) {
        self.name = name
        self.symbol = symbol
        self.role = role
        self.prompt = prompt
        self.service = service
        self.read = read
    }

    package static func examples(_ service: Service) -> [Self] {
        [
            Self(name: "小砚", symbol: "pencil.tip", role: "产品经理",
                 prompt: "从用户目标出发，说明优先级、最小可行方案和取舍。汇总时保留不同意见。", service: service),
            Self(name: "阿栈", symbol: "chevron.left.forwardslash.chevron.right", role: "工程师",
                 prompt: "梳理实现路径、数据边界、故障恢复和工程成本。给出能验证的建议。", service: service),
            Self(name: "青禾", symbol: "paintbrush", role: "交互设计师",
                 prompt: "按用户操作顺序审视界面，指出容易误解的步骤，给出具体的交互和文案。", service: service)
        ]
    }
}

package struct GroupConfig: Codable, Equatable {
    package var members: [UUID] = []
    package var lead: UUID
    package var all = false
    package var goal = ""
    package var read = false

    package init(members: [UUID]) {
        self.members = members
        lead = members.first ?? UUID()
    }

    // Only nil means "use the default". Clearing a selection must never
    // silently increase the audience to include everyone.
    package func recipients(_ selection: [UUID]?) -> [UUID] {
        guard let selection else { return all ? members : [lead] }
        let ids = Set(selection)
        let valid = members.filter(ids.contains)
        return valid.count == ids.count ? valid : []
    }
}

package struct GroupAssignment: Codable, Equatable, Identifiable {
    package let botID: UUID
    package var instruction: String
    package var id: UUID { botID }
}

package struct GroupReply: Identifiable, Codable, Equatable {
    package enum State: String, Codable { case queued, running, done, stopped, failed }
    package let id: UUID
    package let bot: BotProfile
    package let task: String
    package var text: String
    package let summary, stale: Bool
    package let error: String?
    package let state: State
    package var replyTo: UUID?
    package var active: Bool { state == .queued || state == .running }
}

package struct GroupTurn: Identifiable, Codable, Equatable {
    package let id: UUID
    package let question: String
    package var replies: [GroupReply]
    package let tasks: [GroupAssignment]
    package var answers: [GroupReply] { replies.filter { !$0.summary && $0.replyTo == nil } }
    package var exchange: [GroupReply] { replies.filter { $0.replyTo != nil } }
    package var speakers: [BotProfile] {
        guard !replies.contains(where: { $0.active || $0.summary || $0.replyTo != nil }) else { return [] }
        let bots = answers.filter { $0.state == .done && !$0.stale }.map(\.bot)
        guard bots.count >= 2, Set(bots.map(\.id)).count == bots.count else { return [] }
        return bots
    }
    package func exchangeSpeakers(_ selection: [UUID]?) -> [BotProfile] {
        let eligible = speakers
        guard let selection else { return eligible.count <= 5 ? eligible : [] }
        let chosen = Set(selection)
        let subset = eligible.filter { chosen.contains($0.id) }
        return (2...5).contains(chosen.count) && subset.count == chosen.count ? subset : []
    }

    package var canSummarize: Bool {
        answers.filter { $0.state == .done && !$0.stale }.count >= 2 &&
        !replies.contains { $0.active || ($0.summary && !$0.stale && $0.state == .done) }
    }

    mutating func append(_ update: GroupUpdate) {
        guard id == update.turn, let i = replies.firstIndex(where: { $0.id == update.attempt }),
              replies[i].active, replies[i].text.utf8.count == update.offset else { return }
        replies[i].text += update.text
    }
}

package struct AgentGroup: Codable, Equatable {
    package let config: GroupConfig
    package var turns: [GroupTurn]
    package var plan: GroupTurn?
    package var projects: [ProjectRun]?
    package var teams: [TeamRun]?

    mutating func append(_ update: GroupUpdate) {
        if plan?.id == update.turn { plan?.append(update) }
        else if !turns.isEmpty { turns[turns.count - 1].append(update) }
    }
}

struct GroupUpdate: Decodable {
    let chat, turn, attempt: UUID
    let offset: Int
    let text: String
}

// Keep credentials local to one operation. A later send must recheck access.
struct RequestCredentials {
    private var keys: [Service: String] = [:]

    mutating func key(for service: Service, read: (Service) throws -> String) rethrows -> String {
        if let key = keys[service] { return key }
        let key = try read(service)
        keys[service] = key
        return key
    }
}

struct GroupTarget: Encodable {
    let id: UUID
    let service: Service
    let key: String
}

struct GroupAction: Encodable {
    let kind: String
    var bots: [BotProfile]?
    var chat: UUID?
    var name: String?
    var project: UUID?
    var config: GroupConfig?
    var request: UUID?
    var text: String?
    var targets: [GroupTarget]?
    var history: Bool?
    var quote: UUID?
    var plan: Bool?
    var tasks: [GroupAssignment]?
}

extension ChatStore {
    @discardableResult
    package func saveBots(_ bots: [BotProfile]) -> Bool {
        dispatchGroup(GroupAction(kind: "bots", bots: bots))
    }

    package func saveGroup(id: UUID?, name: String, project: UUID?, config: GroupConfig) -> Bool {
        dispatchGroup(GroupAction(kind: id == nil ? "create" : "edit", chat: id, name: name,
                                  project: project, config: config))
    }

    package enum GroupOperation {
        case send(String, history: Bool, quote: UUID?, plan: Bool)
        case confirm(UUID, [GroupAssignment])
        case exchange(UUID)
        case summary(UUID)
        case retry(UUID)
        case stop(UUID)
        case discard(UUID)
    }

    @discardableResult
    package func performGroup(_ op: GroupOperation, chat: UUID, recipients: [BotProfile] = [],
                              credential: (Service) throws -> String = { _ in "" }) throws -> Bool {
        guard library.selected == chat, library.current.group != nil else { return false }
        var credentials = RequestCredentials()
        let targets = try recipients.map { bot in
            let key = try credentials.key(for: bot.service, read: credential)
            guard !key.isEmpty else { throw SetupError("请先连接或重新验证「\(bot.name)」使用的模型。") }
            return GroupTarget(id: bot.id, service: bot.service, key: key)
        }
        let action: GroupAction
        switch op {
        case let .send(text, history, quote, plan):
            action = GroupAction(kind: "send", chat: chat, request: UUID(), text: text,
                                 targets: targets, history: history, quote: quote, plan: plan)
        case let .confirm(id, tasks):
            action = GroupAction(kind: "confirm", chat: chat, request: id, targets: targets, tasks: tasks)
        case .exchange(let id): action = GroupAction(kind: "exchange", chat: chat, request: id, targets: targets)
        case .summary(let id): action = GroupAction(kind: "summary", chat: chat, request: id, targets: targets)
        case .retry(let id): action = GroupAction(kind: "retry", chat: chat, request: id, targets: targets)
        case .stop(let id): action = GroupAction(kind: "stop", chat: chat, request: id)
        case .discard(let id): action = GroupAction(kind: "discard", chat: chat, request: id)
        }
        return dispatchGroup(action)
    }
}
