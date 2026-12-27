// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

enum QuickAction: Identifiable {
    case file(URL, URL), skill(AgentSkill), prompt(QuickPrompt), command(String, String)

    var id: String {
        switch self {
        case let .file(url, root): return WorkspaceFiles.relative(url, root: root)
        case let .skill(skill): return tr("技能 · ") + skill.name
        case let .prompt(template): return template.shortcut.map { "/" + $0 + "   " + template.title } ?? template.title
        case let .command(name, label): return "/" + name + "   " + label
        }
    }

    var icon: String {
        switch self {
        case let .file(url, _): return url.hasDirectoryPath ? "folder" : "doc.text"
        case .skill: return "sparkles"
        case .prompt: return "text.quote"
        case .command: return "command"
        }
    }

    static func find(_ token: String, chat: Conversation, runtime: PiRuntime,
                     templates: [QuickPrompt] = QuickPrompt.templates,
                     home: URL = FileManager.default.homeDirectoryForCurrentUser) async throws -> [Self] {
        let query = String(token.dropFirst())
        if token.hasPrefix("/") {
            let commands: [Self] = [.command("compact", tr("压缩上下文")), .command("files", tr("打开文件")),
                                    .command("git", tr("查看改动")), .command("terminal", tr("打开终端"))]
            var matches = (templates.map(Self.prompt) + commands).filter {
                query.isEmpty || $0.id.localizedCaseInsensitiveContains(query)
            }
            // A custom title such as "Git notes" must not shadow the /git command.
            if let exact = matches.firstIndex(where: { action in
                switch action {
                case let .prompt(item): return item.shortcut == query.lowercased()
                case let .command(name, _): return name == query.lowercased()
                default: return false
                }
            }), exact > 0 {
                let action = matches.remove(at: exact)
                matches.insert(action, at: 0)
            }
            return matches
        }
        let lookup = Task.detached(priority: .userInitiated) {
            let root = try runtime.workspace(for: chat)
            let skills = chat.mode == .chat ? [] : (try runtime.agentSkills(home: home, project: chat.project)).map(Self.skill).filter {
                query.isEmpty || $0.id.localizedCaseInsensitiveContains(query)
            }
            return skills + WorkspaceFiles.paths(at: root, query: query, limit: 40).map { Self.file($0, root) }
        }
        return try await withTaskCancellationHandler { try await lookup.value } onCancel: { lookup.cancel() }
    }
}

struct ChoiceCursor {
    var index = 0
    @MainActor static var composing: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    mutating func move(_ key: KeyEquivalent, count: Int) -> Bool {
        guard count > 0, key == .upArrow || key == .downArrow else { return false }
        index = min(count - 1, max(0, index + (key == .upArrow ? -1 : 1)))
        return true
    }
}

struct QuickChoices: View {
    let actions: [QuickAction]
    let compact: Bool
    @Binding var cursor: ChoiceCursor
    let select: (QuickAction) -> Void
    @Environment(\.inkPalette) private var palette
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(actions.indices, id: \.self) { index in
                        let item = actions[index]
                        Button { select(item) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.icon).frame(width: 18).foregroundStyle(palette.accent)
                                Text(verbatim: item.id).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                if index == cursor.index { Image(systemName: "return").foregroundStyle(palette.muted) }
                            }
                            .padding(.horizontal, 7).frame(height: 29).contentShape(Rectangle())
                            .inkRow(selected: cursor.index == index)
                        }.buttonStyle(.plain).onHover { if $0 { cursor.index = index } }.id(index)
                    }
                }
            }.frame(height: CGFloat(min(actions.count, compact ? 2 : 4)) * 29)
            .font(.callout)
            .onChange(of: cursor.index) { proxy.scrollTo(cursor.index) }
        }
        InkRule()
    }
}
