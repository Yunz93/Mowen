// SPDX-License-Identifier: MPL-2.0
import Foundation

package struct Service: Codable, Equatable, Hashable {
    package var endpoint: String
    package struct Catalog: Codable, Hashable {
        package let provider: String
        package let oauth: Bool
        package let levels: [Thinking]
    }
    package var model: String
    package var catalog: Catalog?
    package var account: String {
        guard let catalog else { return endpoint }
        if customAPI != nil { return catalog.provider + "|" + endpoint + "|" + model }
        return "pi:" + catalog.provider
    }
    package var oauth: Bool { catalog?.oauth == true }
    package var levels: [Thinking] { catalog?.levels ?? [.off,.low,.medium,.high] }

    package init(vendor: PiCatalog.Vendor, entry: PiCatalog.Entry, oauth: Bool) {
        self.init(endpoint: entry.endpoint, model: entry.id)
        catalog = Catalog(provider: vendor.id, oauth: oauth, levels: entry.levels)
    }

    package init(endpoint: String, model: String) {
        self.endpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    package static let presets = [
        Service(endpoint: "https://api.deepseek.com/v1/chat/completions", model: "deepseek-v4-flash"),
        Service(endpoint: "https://api.openai.com/v1/chat/completions", model: "gpt-4o-mini"),
        Service(endpoint: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions", model: "gemini-2.5-flash")
    ]

    package var url: URL? {
        guard let url = URL(string: endpoint), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil, url.query == nil else { return nil }
        let local = customAPI != nil && url.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host)
        guard url.scheme == "https" || local else { return nil }
        return url
    }
}

package struct Attachment: Codable, Equatable {
    package let name: String
    package let text: String
    package init(name: String, text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SetupError("未提取到文字，请选择有文本内容的文件。")
        }
        guard text.utf8.count <= 128 * 1024 else { throw SetupError("文档正文超过 128 KB，请分段发送。") }
        self.name = name
        self.text = text
    }
}

package enum ApprovalPolicy: String, Codable, CaseIterable {
    case request, ai, unrestricted, always, risk, disabled

    package static let custom: [Self] = [.always, .risk, .disabled]
    package var isCustom: Bool { Self.custom.contains(self) }

    package var label: String {
        switch self {
        case .request: return tr("请求批准")
        case .unrestricted: return tr("完全访问")
        case .always: return tr("每次询问")
        case .ai: return tr("替我批准")
        case .risk: return tr("按风险询问")
        case .disabled: return tr("禁用工具")
        }
    }

    package var symbol: String {
        switch self {
        case .request, .always: return "hand.raised"
        case .unrestricted: return "exclamationmark.shield"
        case .ai: return "checkmark.shield"
        case .risk: return "shield.lefthalf.filled"
        case .disabled: return "shield.slash"
        }
    }
}

package enum Thinking: String, Codable, CaseIterable {
    case off, minimal, low, medium, high, xhigh, max
    package var label: String {
        switch self {
        case .off: return tr("默认")
        case .minimal: return tr("极低")
        case .xhigh: return tr("极高")
        case .max: return tr("最大")
        case .low: return tr("低")
        case .medium: return tr("中")
        case .high: return tr("高")
        }
    }
}

package struct ToolActivity: Decodable, Equatable {
    package let name: String
    package let id, command, output: String?
    package let reviewing: Bool
}

package struct ToolStep: Codable, Equatable {
    package let name: String
    package let approval: String?
    package let ms: UInt64
    package let failed: Bool
    package var command: String? = nil
    package var blocked: Bool? = nil
    package var textOffset: Int? = nil
}

package struct Message: Identifiable, Codable, Equatable {
    package enum Role: String, Codable { case user, assistant }
    package let id: UUID
    package let role: Role
    package var text: String
    package let images: [Data]
    package var files: [Attachment]?
    package var steps: [ToolStep]?
    package var interrupted: Bool
    package let model: String?
    package var botName: String? = nil
}

package enum ToolMode: String, CaseIterable, Codable {
    case chat, read, standard, full
    package var label: String {
        switch self {
        case .chat: return tr("纯聊天")
        case .read: return tr("只读")
        case .standard: return tr("默认工具")
        case .full: return tr("含检索工具")
        }
    }
}

package struct SessionUsage: Codable, Equatable {
    package let tokens, window, calls, compactions: Int
    package let context: Int?
    package let cost: Double?
}

package struct ChatWorktree: Codable, Equatable, Sendable {
    package let id: UUID
    let identity: String
    package var initialBranch: String { "mowen/" + id.uuidString.prefix(12).lowercased() }
}

package struct ChatAssistant: Codable, Equatable {
    package let bot: BotProfile
    package let general: Service
}

package struct Conversation: Identifiable, Codable, Equatable {
    package var assistant: ChatAssistant?
    package var group: AgentGroup?
    package let id: UUID
    package var piOrigin: String?
    package var name = ""
    package var pinned = false
    package var updated = Date()
    package var messages: [Message] = []
    package var service: Service
    package var thinking: Thinking?
    package var workspace: String?
    package var worktree: ChatWorktree?
    package var project: UUID?
    package var fast = false
    package var mode: ToolMode = .standard
    package var usage: SessionUsage?
    package var meter: [ModelUsage]?
    package var parent: UUID?
    package var supervisor: UUID?
    package var queued: [Message]?
    package var policy: ApprovalPolicy = .request

    package init(service: Service = Service.presets[0]) {
        id = UUID()
        self.service = service
    }

    // An empty composer still needs a stable ID for model choices and draft recovery.
    package var isEmptyComposer: Bool {
        group == nil && messages.isEmpty && name.isEmpty && !pinned && (queued ?? []).isEmpty
            && piOrigin == nil && parent == nil && supervisor == nil && worktree == nil
            && (project != nil || workspace == nil) && usage == nil && (meter ?? []).isEmpty
    }

    package var title: String {
        if !name.isEmpty { return name }
        guard let first = messages.first else { return tr("新对话") }
        return first.text.isEmpty ? (first.files?.first?.name ?? tr("图片对话")) : String(first.text.prefix(30)).replacingOccurrences(of: "\n", with: " ")
    }

    package func matches(_ query: String) -> Bool {
        searchHit(query.trimmingCharacters(in: .whitespacesAndNewlines), index: 0) != nil
    }
}

package struct LocalProject: Identifiable, Codable, Equatable {
    package let id: UUID
    package let directory: String
    private let identity: String?
    package let service: Service?
    package let mode: ToolMode?
    package var name: String { URL(fileURLWithPath: directory).lastPathComponent }
    package var trusted: Bool { identity != nil }
    package func trusts(_ folder: ProjectFolder) -> Bool { directory == folder.directory && identity == folder.fingerprint }
}

package struct Library: Codable, Equatable {
    package var bots: [BotProfile]?
    package var projects: [LocalProject] = []
    package var currentProject: LocalProject? {
        projects.first { $0.id == current.project }
    }
    package var chats: [Conversation]
    package var selected: UUID
    package var services = Service.presets

    package init() {
        let chat = Conversation()
        chats = [chat]
        selected = chat.id
    }

    // Independent chats without a selected folder each have a private session directory.
    package func workspaceRuns(for chat: Conversation, active: Set<UUID>) -> Set<UUID> {
        if active.isEmpty { return [] }
        guard let folder = chat.workspace else { return active.intersection([chat.id]) }
        return Set(chats.lazy.filter { active.contains($0.id) && $0.workspace == folder }.map(\.id))
    }

    package var current: Conversation { chats.first { $0.id == selected } ?? chats[0] }
}

package extension Conversation {
    // A freshly forked conversation already has history, but no usage snapshot.
    var hasCompletedReply: Bool {
        messages.contains { $0.role == .assistant && !$0.interrupted }
    }

    func reference() throws -> Attachment {
        let entries = messages.filter { !$0.interrupted && !$0.text.isEmpty }
        let content = entries.suffix(40).map {
            ($0.role == .user ? tr("用户：") : tr("回复：")) + $0.text
        }.joined(separator: "\n")
        return try Attachment(name: tr("对话引用 · ") + String(title.prefix(40)),
                              text: String(content.suffix(8000)))
    }
}
