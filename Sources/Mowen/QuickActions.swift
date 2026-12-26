import ChatCore
import SwiftUI

enum QuickAction: Identifiable {
    case file(URL, URL), skill(URL), prompt(QuickPrompt), command(String, String)

    var id: String {
        switch self {
        case let .file(url, root): return WorkspaceFiles.relative(url, root: root)
        case let .skill(url): return tr("技能 · ") + url.deletingLastPathComponent().lastPathComponent
        case let .prompt(template): return "/" + template.id + "   " + template.title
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

    static func find(_ token: String, chat: Conversation, runtime: PiRuntime) async throws -> [Self] {
        let query = String(token.dropFirst())
        if token.hasPrefix("/") {
            let commands: [Self] = [.command("compact", tr("压缩上下文")), .command("files", tr("打开文件")),
                                    .command("git", tr("查看改动")), .command("terminal", tr("打开终端"))]
            return (QuickPrompt.templates.map(Self.prompt) + commands).filter {
                query.isEmpty || $0.id.localizedCaseInsensitiveContains(query)
            }
        }
        let lookup = Task.detached(priority: .userInitiated) {
            let root = try runtime.workspace(for: chat)
            let skills = chat.mode == .chat ? [] : (try runtime.skillFiles()).map(Self.skill).filter {
                query.isEmpty || $0.id.localizedCaseInsensitiveContains(query)
            }
            return skills + WorkspaceFiles.paths(at: root, query: query, limit: 40).map { Self.file($0, root) }
        }
        return try await withTaskCancellationHandler { try await lookup.value } onCancel: { lookup.cancel() }
    }
}

struct QuickChoices: View {
    let actions: [QuickAction]
    let compact: Bool
    let select: (QuickAction) -> Void
    @Environment(\.inkPalette) private var palette
    @State private var hover: Int?
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(actions.indices, id: \.self) { index in
                    let item = actions[index]
                    Button { select(item) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: item.icon).frame(width: 18).foregroundStyle(palette.accent)
                            Text(verbatim: item.id).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if index == 0 { Image(systemName: "return").foregroundStyle(palette.muted) }
                        }
                        .padding(.horizontal, 7).frame(height: 29).contentShape(Rectangle())
                        .inkRow(selected: (hover ?? 0) == index)
                    }.buttonStyle(.plain).onHover { over in hover = over ? index : nil }
                }
            }
        }.frame(height: CGFloat(min(actions.count, compact ? 2 : 4)) * 29)
        .font(.callout)
        InkRule()
    }
}
