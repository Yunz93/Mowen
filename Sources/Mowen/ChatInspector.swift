// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

/// Keep WebKit views mounted while the window changes its material.
struct InspectorWorkspace<Tools: View, Content: View>: View {
    @Environment(\.inkPalette) private var palette
    @ViewBuilder let tools: () -> Tools
    @ViewBuilder let content: () -> Content

    var body: some View {
        let radius = InkLayout.panelRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        VStack(spacing: 10) {
            tools()
                .foregroundStyle(palette.muted)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background {
                    if palette.glass {
                        GlassPlate(radius: 18)
                    } else {
                        shape.fill(palette.paper).overlay(shape.strokeBorder(palette.rule))
                    }
                }
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(shape)
                .overlay {
                    if palette.glass { GlassRim(radius: radius) }
                    else { shape.strokeBorder(palette.rule).allowsHitTesting(false) }
                }
        }
        .padding(10)
        .tint(palette.accent)
    }
}

enum InspectorTab: String, CaseIterable {
    case files = "文件", git = "Git", terminal = "终端", browser = "浏览器", resources = "资源"

    var symbol: String {
        switch self {
        case .files: "folder"
        case .git: "arrow.triangle.branch"
        case .terminal: "terminal"
        case .browser: "globe"
        case .resources: "puzzlepiece.extension"
        }
    }
}

@MainActor @Observable
final class WorkspaceSessions {
    private var terminals: [UUID: TerminalTabs] = [:]
    // Views are recreated when the sidebar closes. Keep drafts scoped to
    // the originating conversation and folder, never to the visible tab.
    @MainActor final class Context {
        let files = FileNavigation()
        let rules = RulesDraft()
        let review = ReviewSession()
    }
    private var contexts: [UUID: [URL: Context]] = [:]

    func context(_ id: UUID, root: URL) -> Context {
        if let existing = contexts[id]?[root] { return existing }
        let context = Context()
        contexts[id, default: [:]][root] = context
        return context
    }

    func recovery(drafts: [UUID: Draft]) -> RecoveryState {
        var result = RecoveryState(drafts: drafts.filter { !$0.value.empty })
        for (chat, folders) in contexts {
            for (root, context) in folders {
                for draft in context.files.drafts.values where draft.modified {
                    result.edits.append(.init(chat: chat, original: draft.original, text: draft.text))
                }
                if context.rules.modified {
                    result.rules.append(.init(chat: chat, root: root, original: context.rules.original, text: context.rules.editing))
                }
            }
        }
        return result
    }

    func recover(_ state: RecoveryState, ids: Set<UUID>) {
        for edit in state.edits where ids.contains(edit.chat) {
            let file = edit.original
            let navigation = context(edit.chat, root: file.root).files
            let draft = FileDraft(file)
            draft.text = edit.text
            draft.editing = true
            navigation.drafts[file.file] = draft
            navigation.open(file.file)
        }
        for rule in state.rules where ids.contains(rule.chat) {
            context(rule.chat, root: rule.root).rules.recover(rule)
        }
    }

    func saveAll() async throws {
        for folders in contexts.values {
            for (root, context) in folders {
                for draft in context.files.drafts.values where draft.modified {
                    await draft.save()
                    if draft.modified { throw SetupError("部分文件未能保存，请检查磁盘变动。") }
                }
                try context.rules.save(at: root)
            }
        }
    }

    private var browsers: [UUID: BrowserSession] = [:]

    func terminal(_ id: UUID, root: URL) -> TerminalTabs {
        if let existing = terminals[id], existing.root == root { return existing }
        terminals.removeValue(forKey: id)?.stop()
        let terminal = TerminalTabs(root: root)
        terminals[id] = terminal
        return terminal
    }

    func browser(_ id: UUID) -> BrowserSession {
        if let session = browsers[id] { return session }
        let session = BrowserSession()
        browsers[id] = session
        return session
    }

    func stop(_ id: UUID) { terminals.removeValue(forKey: id)?.stop() }

    func prune(_ chats: [Conversation]) {
        let ids = Set(chats.map(\.id))
        for id in Set(terminals.keys).subtracting(ids) { stop(id) }
        contexts = contexts.filter { ids.contains($0.key) }
        browsers = browsers.filter { ids.contains($0.key) }
    }
}

struct ChatInspector: View {
    @Environment(\.inkPalette) private var palette
    let store: ChatStore
    let sessions: WorkspaceSessions
    @Binding var tab: InspectorTab
    @Binding var pinned: Bool
    let drawer: Bool
    let panelPresented: Bool
    let close: () -> Void
    let manage: (Bool) -> Void
    let attach: (Attachment) -> Void
    let insert: (String) -> Void

    @State private var root: URL?
    @State private var problem: String?
    @State private var resetting = false
    @State private var revision = UUID()
    private var chat: Conversation { store.library.current }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                HStack(spacing: 3) {
                    ForEach(InspectorTab.allCases, id: \.self) { item in
                        Button { tab = item } label: {
                            Image(systemName: item.symbol).font(.system(size: 15, weight: .medium))
                                .foregroundStyle(tab == item ? palette.accent : palette.muted)
                                .frame(width: 36, height: 32)
                                .navigationHighlight(selected: tab == item)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).help(tr(item.rawValue)).accessibilityLabel(tr(item.rawValue))
                            .accessibilityAddTraits(tab == item ? .isSelected : [])
                    }
                }.glassToolbar()
                Spacer()
                if !drawer {
                    IconControl(symbol: pinned ? "pin.fill" : "pin", title: pinned ? tr("取消固定右栏") : tr("固定右栏，下次启动保持展开")) {
                        pinned.toggle()
                    }.foregroundStyle(pinned ? palette.accent : palette.muted)
                }
                IconControl(symbol: "xmark", title: tr("关闭右栏"), action: close)
                    .foregroundStyle(palette.muted).keyboardShortcut(.cancelAction)
                    .background {
                        if drawer {
                            Button(tr("收起右栏"), action: close)
                                .keyboardShortcut("i", modifiers: [.command, .shift])
                                .frame(width: 0, height: 0).clipped().accessibilityHidden(true)
                        }
                    }
            }
            .padding(.horizontal, 10).frame(height: 56)
            .background(WindowDragArea())
            .overlay(alignment: .bottom) { InkRule() }
            if tab != .browser {
                HStack(spacing: 6) {
                    if let project = store.library.currentProject {
                        Label(chat.worktree?.initialBranch ?? project.name, systemImage: chat.worktree != nil ? "arrow.triangle.branch" : project.trusted ? "checkmark.shield" : "folder")
                            .lineLimit(1).truncationMode(.middle).help(chat.workspace ?? project.directory)
                        if project.trusted { Text(tr("已信任")).foregroundStyle(palette.accent) }
                    } else {
                        Button { chooseFolder() } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "folder")
                                Text(chat.workspace == nil ? tr("会话文件夹") : root?.lastPathComponent ?? tr("重新选择文件夹"))
                                    .lineLimit(1).truncationMode(.middle)
                                ChoiceChevron()
                            }.contentShape(Rectangle())
                        }.buttonStyle(ChoiceButtonStyle(compact: true)).disabled(store.running(chat.id)).help(root?.path ?? tr("选择工作目录"))
                    }
                    Spacer()
                    if let root {
                        IconControl(symbol: "arrow.up.forward.square", title: tr("在访达中打开"), size: 24) {
                            NSWorkspace.shared.open(root)
                        }
                    }
                    if chat.workspace != nil && chat.project == nil {
                        Button(tr("恢复默认")) { resetting = true }.controlSize(.small).disabled(store.running(chat.id))
                    }
                }.font(.callout).foregroundStyle(palette.muted)
                    .padding(.horizontal, InkLayout.inset).frame(height: 38)
                InkRule()
            }
            Group {
                if tab == .browser {
                    InspectorBrowser(session: sessions.browser(chat.id))
                } else if let root {
                    tools(root).id(root)
                } else if let problem {
                    Text(problem).foregroundStyle(palette.muted).padding()
                } else { ProgressView() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background {
            if drawer && palette.glass {
                Rectangle().fill(.regularMaterial).overlay(palette.sidebar.opacity(0.35))
                    .shadow(color: .black.opacity(0.13), radius: 14, x: -5)
            } else {
                palette.sidebar.opacity(palette.glass ? 0 : 1)
                    .shadow(color: .black.opacity(drawer ? 0.1 : 0), radius: 14, x: -5)
            }
        }
        .overlay(alignment: .leading) { Rectangle().fill(palette.rule).frame(width: 1) }
        .onReceive(NotificationCenter.default.publisher(for: .fileRestored)) { event in
            if let changed = event.object as? URL, changed.resolvingSymlinksInPath().path == root?.path { revision = UUID() }
        }
        .onChange(of: store.workspaceRuns(for: chat)) { previous, current in
            if !previous.isSubset(of: current) { revision = UUID() }
        }
        .task(id: chat.workspace) {
            root = nil
            problem = nil
            let current = chat
            let runtime = store.installer
            // A project may live on a slow or disconnected volume.
            let lookup = Task.detached(priority: .userInitiated) { try runtime.workspace(for: current) }
            let result = await lookup.result
            guard !Task.isCancelled, current.id == chat.id, current.workspace == chat.workspace else { return }
            switch result {
            case .success(let url): root = url
            case .failure: problem = tr("无法打开工作目录，请重新选择。")
            }
        }
        .inkConfirmation(tr("恢复默认会话目录"), isPresented: $resetting, symbol: "folder",
                         confirm: tr("恢复默认"), message: tr("将结束当前终端。Pi 下次使用会话文件夹，原目录中的文件不受影响。")) {
            changeFolder(nil)
        }
    }

    @ViewBuilder private func tools(_ root: URL) -> some View {
        let context = sessions.context(chat.id, root: root)
        switch tab {
        case .files: InspectorFiles(root: root, revision: revision, navigation: context.files, attach: attach)
        case .git: InspectorGit(git: WorkspaceGit(root: root), revision: revision, review: context.review, insert: insert)
        case .terminal: TerminalPanel(tabs: sessions.terminal(chat.id, root: root))
        case .resources:
            InspectorResources(root: root, draft: context.rules, store: store, prompts: store.prompts,
                               project: chat.project, projects: store.library.projects,
                               panelPresented: panelPresented, chatOnly: chat.mode == .chat,
                               manage: manage, attach: attach, insert: insert)
        case .browser: EmptyView()
        }
    }

    private func chooseFolder() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        picker.prompt = tr("使用此文件夹")
        picker.message = tr("仅选择可信目录。此对话的 Pi、Git 和终端将使用该目录，当前终端会结束。")
        let id = chat.id
        guard picker.runModal() == .OK, let url = picker.url, chat.id == id else { return }
        changeFolder(url)
    }

    private func changeFolder(_ url: URL?) {
        guard !store.running(chat.id) else { return }
        let id = chat.id
        let previous = chat.workspace
        guard previous != url?.resolvingSymlinksInPath().path else { return }
        store.setWorkspace(url)
        if chat.id == id, chat.workspace != previous { sessions.stop(id) }
    }
}

/// Track the pointer in window coordinates even as the leading edge moves.
struct InspectorDivider: View {
    let width: CGFloat
    let restingWidth: CGFloat
    let preview: (CGFloat) -> Void
    let resize: (CGFloat?) -> Void
    @Environment(\.inkPalette) private var palette
    @State private var hovered = false

    var body: some View {
        DividerHandle { translation, finished in
            if finished { resize(translation.map { restingWidth - $0 }) }
            else if let translation { preview(translation) }
        }
            .overlay {
                Rectangle().fill(palette.accent.opacity(hovered || width != restingWidth ? 0.55 : 0))
                    .frame(width: 2).allowsHitTesting(false)
            }
            .onHover { hovered = $0 }
            .help(tr("拖动调整右栏宽度，双击恢复默认"))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tr("右栏宽度"))
            .accessibilityValue(tr("%@ 点", String(Int(width))))
            .accessibilityAdjustableAction { direction in
                resize(width + (direction == .increment ? 24 : -24))
            }
            .accessibilityAction(named: tr("恢复默认宽度")) { resize(nil) }
    }
}

struct DividerHandle: NSViewRepresentable {
    let update: (CGFloat?, Bool) -> Void
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) { view.update = update }

    final class Handle: NSView {
        var update: ((CGFloat?, Bool) -> Void)?
        private var start: CGFloat?
        private var dragging = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

        override func mouseDown(with event: NSEvent) {
            dragging = false
            if event.clickCount == 2 { start = nil; update?(nil, true) }
            else { start = event.locationInWindow.x }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            dragging = true
            update?(event.locationInWindow.x - start, false)
        }

        override func mouseUp(with event: NSEvent) {
            if dragging, let start { update?(event.locationInWindow.x - start, true) }
            start = nil
        }
    }
}
