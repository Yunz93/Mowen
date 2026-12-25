import SwiftUI
import ChatCore

@MainActor
struct ConversationActions: View {
    let store: ChatStore
    let chat: Conversation
    let rename: (Conversation) -> Void
    let delete: (Conversation) -> Void

    var body: some View {
        Button { store.pin(chat.id) } label: {
            Label(chat.pinned ? "取消置顶" : "置顶对话", systemImage: chat.pinned ? "pin.slash" : "pin")
        }
        Button { rename(chat) } label: { Label("重命名", systemImage: "pencil") }
        Divider()
        Button(role: .destructive) { delete(chat) } label: { Label("删除对话", systemImage: "trash") }
    }
}

@MainActor
struct HistorySidebar: View {
    let store: ChatStore
    let groups: [HistorySection]
    let fold: () -> Void
    let search: () -> Void
    let settings: () -> Void
    let rename: (Conversation) -> Void
    let delete: (Conversation) -> Void
    @Environment(\.inkPalette) private var palette
    @State private var hovered: UUID?

    var body: some View {
        VStack(spacing: 5) {
            HStack {
                Spacer()
                IconControl(symbol: "sidebar.left", title: "收起侧栏", action: fold)
            }.frame(height: 50).background(WindowDragArea())
            HStack(spacing: 10) {
                InkMark(size: 29)
                Text("墨问").font(.inkTitle(24))
                Spacer()
            }.padding(.horizontal, 10).padding(.bottom, 14)
            link("新对话", symbol: "square.and.pencil", hint: "⌘ N", action: store.create)
                .floatingSurface(13)
            link("搜索对话", symbol: "magnifyingglass", hint: "⌘ K", action: search)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(groups) { section in
                            Text(section.id.rawValue).font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.muted).padding(.horizontal, 12)
                                .padding(.top, 17).padding(.bottom, 4)
                            ForEach(section.chats) { chat in
                                row(chat).id(chat.id)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: store.library.selected, initial: true) { proxy.scrollTo(store.library.selected) }
            }
            Divider().padding(.vertical, 4)
            link("设置", symbol: "gearshape", hint: "⌘ ,", action: settings)
        }
        .font(.system(size: 14))
        .padding(.horizontal, 14).padding(.bottom, 14)
        .frame(width: 238)
        .background(palette.sidebar.opacity(palette.glass ? 0.44 : 1))
    }

    private func link(_ title: String, symbol: String, hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 18)
                Text(title).fontWeight(.medium)
                Spacer()
                Text(hint).font(.caption).foregroundStyle(palette.muted)
            }.padding(.horizontal, 12).frame(height: 40).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func row(_ chat: Conversation) -> some View {
        let selected = chat.id == store.library.selected
        let highlighted = hovered == chat.id
        let actions = ConversationActions(store: store, chat: chat, rename: rename, delete: delete)
        return HStack(spacing: 2) {
            Button { store.select(chat.id) } label: {
                HStack(spacing: 10) {
                    Image(systemName: chat.pinned ? "pin" : "bubble.left").frame(width: 18)
                    Text(chat.title).lineLimit(1).fontWeight(selected ? .semibold : .regular)
                    Spacer(minLength: 0)
                    if store.running(chat.id) { ProgressView().controlSize(.small) }
                }
                .padding(.leading, 12).frame(height: 39).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu { actions } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 30).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 28)
            .opacity(selected || highlighted ? 1 : 0).accessibilityLabel("对话选项")
        }
        .padding(.trailing, 4)
        .foregroundStyle(selected ? palette.accent : palette.ink)
        .background(selected ? palette.accent.opacity(0.17) : palette.ink.opacity(highlighted ? 0.06 : 0),
                    in: RoundedRectangle(cornerRadius: 12))
        .onHover { over in
            if over { hovered = chat.id } else if highlighted { hovered = nil }
        }
        .contextMenu { actions }
    }
}

@MainActor
struct HistorySearch: View {
    let chats: [Conversation]
    let compact: Bool
    let select: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inkPalette) private var palette
    @State private var query = ""
    @FocusState private var focused: Bool

    private var matches: [Conversation] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return chats.filter { $0.matches(term) }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
                TextField("搜索标题或正文", text: $query).textFieldStyle(.plain).focused($focused)
                    .onSubmit { if let chat = matches.first { choose(chat.id) } }
                IconControl(symbol: "xmark", title: "关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(matches) { chat in
                        Button { choose(chat.id) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: chat.pinned ? "pin" : "bubble.left")
                                Text(chat.title).lineLimit(1)
                                Spacer()
                                Text(chat.updated, style: .date).font(.caption).foregroundStyle(palette.muted)
                            }.frame(height: 40).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }.overlay { if matches.isEmpty { Text("没有匹配的对话").foregroundStyle(palette.muted) } }
        }
        .padding(18).frame(width: compact ? 330 : 460, height: compact ? 286 : 360)
        .background(palette.canvas).onAppear { focused = true }
    }

    private func choose(_ id: UUID) { select(id); dismiss() }
}
