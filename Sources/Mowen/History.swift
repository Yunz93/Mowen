// SPDX-License-Identifier: MPL-2.0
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
            Label(chat.pinned ? tr("取消置顶") : tr("置顶对话"), systemImage: chat.pinned ? "pin.slash" : "pin")
        }
        Button { rename(chat) } label: { Label(tr("重命名"), systemImage: "pencil") }
        Divider()
        Button(role: .destructive) { delete(chat) } label: { Label(tr("删除对话"), systemImage: "trash") }
    }
}

@MainActor
struct HistorySidebar: View {
    let store: ChatStore
    let groups: [HistorySection]
    let fold: () -> Void
    let search: () -> Void
    let activity: () -> Void
    let settings: () -> Void
    let rename: (Conversation) -> Void
    let delete: (Conversation) -> Void
    @Environment(\.inkPalette) private var palette
    @AppStorage("projectHierarchy") private var byProject = true
    @State private var collapsed: Set<UUID> = []
    @State private var addingProject = false
    @State private var hovered: UUID?

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                InkMark(size: 24)
                Text(tr("墨问")).font(.inkTitle(18))
                Spacer()
                IconControl(symbol: "sidebar.left", title: tr("收起侧栏"), action: fold)
                    .foregroundStyle(palette.muted)
            }
            .padding(.leading, 10).padding(.top, 30).padding(.bottom, 10)
            .background(WindowDragArea())
            link(tr("新对话"), symbol: "square.and.pencil", hint: "⌘N", primary: true, action: store.newConversation)
            link(tr("新建项目"), symbol: "folder.badge.plus", hint: "") {
                byProject = true
                addingProject = true
            }
            link(tr("搜索对话"), symbol: "magnifyingglass", hint: "⌘K", action: search)
            HStack {
                Text(byProject ? tr("项目") : tr("历史记录")).fontWeight(.medium)
                Spacer()
                Button { byProject.toggle() } label: {
                    Label(byProject ? tr("按项目") : tr("按时间"), systemImage: "arrow.up.arrow.down")
                }.buttonStyle(.plain).help(tr("切换侧栏分组"))
            }.font(.system(size: 12)).foregroundStyle(palette.muted).padding(.horizontal, 12).padding(.top, 16)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if byProject {
                            projectTree
                        } else {
                            ForEach(groups) { section in
                                Text(tr(section.id.rawValue)).font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(palette.muted).padding(.horizontal, 12)
                                    .padding(.top, 14).padding(.bottom, 4)
                                ForEach(section.chats) { chat in row(chat).id(chat.id) }
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: store.library.selected, initial: true) {
                    if let id = store.library.current.project { collapsed.remove(id) }
                    let selected = store.library.selected
                    DispatchQueue.main.async { proxy.scrollTo(selected) }
                }
            }
            InkRule().padding(.vertical, 4)
            link(tr("任务与用量"), symbol: "chart.bar", hint: "⇧⌘J", action: activity)
            link(tr("设置"), symbol: "gearshape", hint: "⌘,", action: settings)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12).padding(.bottom, 12)
        .frame(width: 224)
        .inkSheet(isPresented: $addingProject) { ProjectSetup(store: store) }
        .background(palette.glass ? Color.clear : palette.sidebar)
    }

    @ViewBuilder private var projectTree: some View {
        let chats = groups.flatMap(\.chats)
        let grouped = Dictionary(grouping: chats, by: \.project)
        ForEach(store.library.projects) { project in
            ProjectHeading(project: project, store: store, collapsed: collapsed.contains(project.id)) {
                if !collapsed.insert(project.id).inserted { collapsed.remove(project.id) }
            }
            if !collapsed.contains(project.id) {
                ForEach(grouped[project.id] ?? []) { chat in
                    row(chat).padding(.leading, 14).id(chat.id)
                }
            }
        }
        HStack {
            Text(tr("独立对话")).font(.system(size: 12, weight: .medium))
            Spacer()
            IconControl(symbol: "plus", title: tr("新建独立对话"), size: 24, action: store.create)
        }.foregroundStyle(palette.muted).padding(.leading, 12).padding(.trailing, 4).padding(.top, 8)
        ForEach(ProjectGroup.group(grouped[nil] ?? [])) { group in
            if !group.id.isEmpty {
                Label(group.name, systemImage: "folder").font(.caption).foregroundStyle(palette.muted)
                    .lineLimit(1).padding(.leading, 12).padding(.top, 6).help(group.id)
            }
            ForEach(group.chats) { chat in row(chat).id(chat.id) }
        }
    }

    private func link(_ title: String, symbol: String, hint: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(primary ? palette.accent : palette.muted)
                Text(title).fontWeight(.medium)
                Spacer()
                Text(hint).font(.caption).foregroundStyle(palette.muted)
            }.padding(.horizontal, 12).frame(height: 36).contentShape(Rectangle()).navigationHighlight()
        }.buttonStyle(.plain)
    }

    private func row(_ chat: Conversation) -> some View {
        let selected = chat.id == store.library.selected
        let highlighted = hovered == chat.id
        let actions = ConversationActions(store: store, chat: chat, rename: rename, delete: delete)
        return HStack(spacing: 2) {
            Button { store.select(chat.id) } label: {
                HStack(spacing: 10) {
                    if chat.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(palette.muted) }
                    if let tree = chat.worktree {
                        Image(systemName: "arrow.triangle.branch").foregroundStyle(palette.accent)
                            .help(chat.workspace ?? tree.initialBranch)
                    }
                    Text(chat.title).lineLimit(1).fontWeight(selected ? .semibold : .regular)
                    Spacer(minLength: 0)
                    if store.approvals[chat.id] != nil {
                        Image(systemName: "hand.raised.fill").foregroundStyle(palette.accent).help(tr("等待审批"))
                    } else if store.running(chat.id) { ProgressView().controlSize(.small) }
                    else if let count = chat.queued?.count, count > 0 { Text("\(count)").font(.caption) }
                }
                .padding(.leading, 12).frame(height: 34).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu { actions } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 30).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 28)
            .opacity(selected || highlighted ? 1 : 0).accessibilityLabel(tr("对话选项"))
        }
        .padding(.trailing, 4)
        .foregroundStyle(palette.ink)
        .background(palette.ink.opacity(selected ? 0.08 : (highlighted ? 0.045 : 0)),
                    in: RoundedRectangle(cornerRadius: InkLayout.rowRadius, style: .continuous))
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
    @State private var cursor = ChoiceCursor()
    @FocusState private var focused: Bool

    private var matches: [Conversation] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return chats.filter { $0.matches(term) }
    }

    var body: some View {
        let results = matches
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(palette.accent)
                TextField(tr("搜索标题或正文"), text: $query).textFieldStyle(.plain).focused($focused)
                    .font(.system(size: 15))
                    .onChange(of: query) { cursor = ChoiceCursor() }
                    .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                        guard !ChoiceCursor.composing else { return .ignored }
                        return cursor.move(key.key, count: results.count) ? .handled : .ignored
                    }
                    .onSubmit {
                        if !ChoiceCursor.composing, results.indices.contains(cursor.index) { choose(results[cursor.index].id) }
                    }
                IconControl(symbol: "xmark", title: tr("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 4).inkSurface()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, chat in
                            Button { choose(chat.id) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: chat.pinned ? "pin.fill" : "bubble.left")
                                        .foregroundStyle(chat.pinned ? palette.accent : palette.muted).frame(width: 18)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(chat.title).lineLimit(1).fontWeight(.medium)
                                        if let snippet = chat.searchPreview(query) {
                                            Text(verbatim: snippet).lineLimit(1).font(.callout)
                                                .foregroundStyle(palette.muted)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    Text(chat.updated, format: .dateTime.month().day())
                                        .font(.caption).foregroundStyle(palette.muted).fixedSize()
                                }
                                .padding(10).contentShape(Rectangle())
                                .inkRow(selected: cursor.index == index)
                            }.buttonStyle(.plain)
                                .onHover { if $0 { cursor.index = index } }.id(chat.id)
                        }
                    }
                }
                .onChange(of: cursor.index) {
                    if results.indices.contains(cursor.index) { proxy.scrollTo(results[cursor.index].id) }
                }
                .id(query)
            }.overlay { if results.isEmpty { Text(tr("没有匹配的对话")).foregroundStyle(palette.muted) } }
        }
        .padding(16).frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth,
                           height: compact ? 296 : 370)
        .onAppear { focused = true }
    }

    private func choose(_ id: UUID) { select(id); dismiss() }
}
