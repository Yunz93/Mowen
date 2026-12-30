// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

@MainActor
struct ConversationActions {
    let store: ChatStore
    let chat: Conversation
    let rename: (Conversation) -> Void
    let delete: (Conversation) -> Void

    var items: [InkMenuItem] {
        [
            .shortcut(chat.pinned ? tr("取消置顶") : tr("置顶对话"), symbol: chat.pinned ? "pin.slash" : "pin") { store.pin(chat.id) },
            .shortcut(tr("重命名"), symbol: "pencil") { rename(chat) },
            .divider,
            .init(tr("删除对话"), symbol: "trash", destructive: true) { delete(chat) }
        ]
    }
}

enum SidebarAction: Equatable {
    case group(UUID?), select(UUID), newConversation, projectChat(UUID)
}

@MainActor
struct HistorySidebar: View {
    let store: ChatStore
    let groups: [HistorySection]
    let fold: () -> Void
    let search: () -> Void
    let activity: () -> Void
    let settings: () -> Void
    let navigate: (SidebarAction) -> Void
    var creating = false
    var unsavedChats: Set<UUID> = []
    let manageBots: () -> Void
    let rename: (Conversation) -> Void
    let delete: (Conversation) -> Void
    @Environment(\.inkPalette) private var palette
    @AppStorage("projectHierarchy") private var byProject = true
    @AppStorage("archivedProjectIDs") private var archive = ""
    @State private var showArchive = false
    private var archived: Set<UUID> { Set(archive.split(separator: ",").compactMap { UUID(uuidString: String($0)) }) }
    @State private var collapsed: Set<UUID> = []
    @State private var hovered: UUID?

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                InkMark(size: 24)
                Text(tr("墨问")).font(.inkTitle(18))
                Spacer()
                HStack(spacing: 2) {
                    IconControl(symbol: "magnifyingglass", title: tr("搜索对话") + " (⌘K)", action: search)
                    IconControl(symbol: "sidebar.left", title: tr("收起侧栏"), action: fold)
                }.foregroundStyle(palette.muted)
            }
            .padding(.leading, 10).padding(.top, 30).padding(.bottom, 10)
            .background(WindowDragArea())
            link(tr("新对话"), symbol: "square.and.pencil", hint: "⌘N", primary: true) { navigate(.newConversation) }
            link("新建群聊", symbol: "person.2", hint: "", selected: creating) { navigate(.group(nil)) }
            link("Bot 管理", symbol: "person.crop.square", hint: "", action: manageBots)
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
                .onChange(of: store.library.current.project) {
                    if let id = store.library.current.project { collapsed.remove(id) }
                }
                .onChange(of: store.library.selected, initial: true) {
                    if let id = store.library.current.project { collapsed.remove(id) }
                    let selected = store.library.selected
                    DispatchQueue.main.async { proxy.scrollTo(selected) }
                }
            }
            InkRule().padding(.vertical, 4)
            link(tr("任务用量"), symbol: "chart.bar", hint: "⇧⌘J", action: activity)
            link(tr("设置"), symbol: "gearshape", hint: "⌘,", action: settings)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12).padding(.bottom, 12)
        .frame(width: 224)
        .background(palette.glass ? Color.clear : palette.sidebar)
    }

    @ViewBuilder private var projectTree: some View {
        let chats = groups.flatMap(\.chats)
        let grouped = Dictionary(grouping: chats, by: \.project)
        let hidden = archived
        let projects = store.library.projects
        ForEach(projects.filter { !hidden.contains($0.id) }) { project in
            ProjectHeading(project: project, store: store, collapsed: collapsed.contains(project.id),
                           unsaved: (grouped[project.id] ?? []).contains { unsavedChats.contains($0.id) },
                           navigate: navigate, archive: {
                archive = hidden.union([project.id]).map(\.uuidString).sorted().joined(separator: ",")
            }) {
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
            IconControl(symbol: "plus", title: tr("新建独立对话"), size: 24) { navigate(.newConversation) }
        }.foregroundStyle(palette.muted).padding(.leading, 12).padding(.trailing, 4).padding(.top, 8)
        ForEach(ProjectGroup.group(grouped[nil] ?? [])) { group in
            if !group.id.isEmpty {
                Label(group.name, systemImage: "folder").font(.caption).foregroundStyle(palette.muted)
                    .lineLimit(1).padding(.leading, 12).padding(.top, 6).help(group.id)
            }
            ForEach(group.chats) { chat in row(chat).id(chat.id) }
        }
        let saved = projects.filter { hidden.contains($0.id) }
        if !saved.isEmpty {
            let pending = saved.filter { item in
                (grouped[item.id] ?? []).contains { store.attention($0) == .approval || store.unread.contains($0.id) }
            }
            DisclosureGroup("已归档项目 · \(saved.count)" + (pending.isEmpty ? "" : " · 有更新"), isExpanded: $showArchive) {
                ForEach(saved) { project in
                    HStack {
                        if pending.contains(project) {
                            Circle().fill(palette.accent).frame(width: 6, height: 6).accessibilityLabel("有更新")
                        }
                        Text(project.name).lineLimit(1).help(project.directory)
                        Spacer()
                        Button("恢复") { archive = hidden.subtracting([project.id]).map(\.uuidString).sorted().joined(separator: ",") }
                    }.padding(.vertical, 5)
                }
            }.padding(12)
        }
    }

    private func link(_ title: String, symbol: String, hint: String, primary: Bool = false, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(primary ? palette.accent : palette.muted)
                Text(title).fontWeight(.medium)
                Spacer()
                Text(hint).font(.caption).foregroundStyle(palette.muted)
            }.padding(.horizontal, 12).frame(height: 36).contentShape(Rectangle()).navigationHighlight(selected: selected)
        }.buttonStyle(.plain)
    }

    private func row(_ chat: Conversation) -> some View {
        let selected = !creating && chat.id == store.library.selected
        let highlighted = hovered == chat.id
        let actions = ConversationActions(store: store, chat: chat, rename: rename, delete: delete)
        return HStack(spacing: 2) {
            Button { navigate(.select(chat.id)) } label: {
                HStack(spacing: 10) {
                    if chat.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(palette.muted) }
                    if chat.group != nil { Image(systemName: "person.2.fill").foregroundStyle(palette.accent) }
                    if let tree = chat.worktree {
                        Image(systemName: "arrow.triangle.branch").foregroundStyle(palette.accent)
                            .help(chat.workspace ?? tree.initialBranch)
                    }
                    Text(chat.title).lineLimit(1).fontWeight(selected ? .semibold : .regular)
                    Spacer(minLength: 0)
                    switch store.attention(chat) {
                    case .approval:
                        let ready = chat.group?.projects?.last?.phase == "ready"
                        let title = ready ? "等待验收" : tr("等待审批")
                        Image(systemName: ready ? "shippingbox.fill" : "hand.raised.fill")
                            .foregroundStyle(.purple).help(title).accessibilityLabel(title)
                    case .running: ProgressView().controlSize(.small).tint(.blue)
                    case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityLabel("任务失败")
                    case .interrupted: Image(systemName: "pause.circle").accessibilityLabel("已暂停")
                    case .queued: Text("\(chat.queued?.count ?? 0)").font(.caption)
                    default:
                        if store.unread.contains(chat.id) && !selected {
                            Circle().fill(palette.accent).frame(width: 7, height: 7).accessibilityLabel("有新回复")
                        }
                    }
                }
                .padding(.leading, 12).frame(height: 34).contentShape(Rectangle())
            }.buttonStyle(.plain)
            InkMenu { actions.items } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 30)
            }.buttonStyle(.plain)
            .opacity(selected || highlighted ? 1 : 0).accessibilityLabel(tr("对话选项"))
        }
        .padding(.trailing, 4)
        .foregroundStyle(palette.ink)
        .background(palette.ink.opacity(selected ? 0.08 : (highlighted ? 0.045 : 0)),
                    in: RoundedRectangle(cornerRadius: InkLayout.rowRadius, style: .continuous))
        .onHover { over in
            if over { hovered = chat.id } else if highlighted { hovered = nil }
        }
        .inkContextMenu { actions.items }
    }
}

@MainActor
struct HistorySearch: View {
    let chats: [Conversation]
    let compact: Bool
    var projects: [LocalProject] = []
    let select: (HistoryHit) -> Void
    private struct Request: Hashable {
        let query: String
        let scope: HistoryHit.Scope
    }
    @State private var scope = HistoryHit.Scope.all
    private var request: Request { Request(query: query, scope: scope) }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inkPalette) private var palette
    @State private var query = ""
    @State private var cursor = ChoiceCursor()
    @FocusState private var focused: Bool

    @State private var completedQuery: Request?
    @State private var hits: [HistoryHit] = []
    @State private var pendingSubmit: Request?

    var body: some View {
        let searching = completedQuery != request
        let results = searching ? [] : hits
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(palette.accent)
                TextField(tr("搜索对话、Bot 或文件名"), text: $query).textFieldStyle(.plain).focused($focused)
                    .font(.system(size: 15))
                    .onChange(of: request) { cursor = ChoiceCursor() }
                    .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                        guard !ChoiceCursor.composing else { return .ignored }
                        return cursor.move(key.key, count: results.count) ? .handled : .ignored
                    }
                    .onSubmit {
                        guard !ChoiceCursor.composing else { return }
                        if searching { pendingSubmit = request }
                        else if results.indices.contains(cursor.index) { choose(results[cursor.index].id) }
                    }
                if !compact {
                    let names = Dictionary(grouping: projects, by: \.name)
                    Picker(tr("搜索范围"), selection: $scope) {
                        Text(tr("全部对话")).tag(HistoryHit.Scope.all)
                        Text(tr("群聊")).tag(HistoryHit.Scope.groups)
                        Text(tr("含附件")).tag(HistoryHit.Scope.attachments)
                        Text(tr("最近七天")).tag(HistoryHit.Scope.week)
                        if !projects.isEmpty {
                            Divider()
                            ForEach(projects) { item in
                                Text(verbatim: (names[item.name]?.count ?? 0) > 1 ? item.directory : item.name)
                                    .tag(HistoryHit.Scope.project(item.id))
                            }
                        }
                    }.labelsHidden().frame(width: 116)
                }
                IconControl(symbol: "xmark", title: tr("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 4).inkSurface()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(results) { chat in
                            let index = chat.index
                            Button { choose(chat.id) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: chat.pinned ? "pin.fill" : (chat.group ? "person.2" : "bubble.left"))
                                        .foregroundStyle(chat.pinned ? palette.accent : palette.muted).frame(width: 18)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(chat.title).lineLimit(1).fontWeight(.medium)
                                        if let snippet = chat.snippet {
                                            Text(highlight(snippet)).lineLimit(1).font(.callout)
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
                .id(request)
            }.overlay {
                if searching { ProgressView().controlSize(.small) }
                else if results.isEmpty { Text(tr("没有匹配的对话")).foregroundStyle(palette.muted) }
            }
        }
        .padding(16).frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth,
                           height: compact ? 296 : 370)
        .onAppear { focused = true }
        .task(id: request) {
            let requested = request
            if pendingSubmit != requested { pendingSubmit = nil }
            guard let found = try? await HistoryHit.search(chats, query: requested.query, scope: requested.scope),
                  !Task.isCancelled, requested == request else { return }
            hits = found
            completedQuery = requested
            if pendingSubmit == requested {
                pendingSubmit = nil
                if let first = found.first { choose(first.id) }
            }
        }
    }

    private func highlight(_ snippet: String) -> AttributedString {
        var text = AttributedString(snippet)
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty, let range = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
            text[range].foregroundColor = palette.accent
            text[range].font = .callout.bold()
        }
        return text
    }

    private func choose(_ id: UUID) {
        guard let hit = hits.first(where: { $0.id == id }) else { return }
        select(hit)
        dismiss()
    }
}
