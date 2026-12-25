import Foundation

package struct Service: Codable, Equatable, Hashable {
    package var endpoint: String
    package var model: String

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
        guard let url = URL(string: endpoint), url.scheme == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.fragment == nil, url.query == nil else { return nil }
        return url
    }
}

package struct Message: Identifiable, Codable, Equatable {
    package enum Role: String, Codable { case user, assistant }
    package let id: UUID
    package let role: Role
    package var text: String
    package let images: [Data]
    package var interrupted: Bool
    package let model: String?
}

package struct Conversation: Identifiable, Codable, Equatable {
    package let id: UUID
    package var name = ""
    package var pinned = false
    package var updated = Date()
    package var messages: [Message] = []
    package var service: Service

    package init(service: Service = Service.presets[0]) {
        id = UUID()
        self.service = service
    }

    package var title: String {
        if !name.isEmpty { return name }
        guard let first = messages.first else { return "新对话" }
        return first.text.isEmpty ? "图片对话" : String(first.text.prefix(30)).replacingOccurrences(of: "\n", with: " ")
    }

    package func matches(_ query: String) -> Bool {
        query.isEmpty || title.localizedCaseInsensitiveContains(query)
            || messages.contains { $0.text.localizedCaseInsensitiveContains(query) }
    }
}

package struct Library: Codable, Equatable {
    package var chats: [Conversation]
    package var selected: UUID
    package var services = Service.presets

    package init() {
        let chat = Conversation()
        chats = [chat]
        selected = chat.id
    }

    package var current: Conversation { chats.first { $0.id == selected } ?? chats[0] }
}
