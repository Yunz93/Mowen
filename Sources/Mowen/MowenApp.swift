// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

enum Panel: Hashable, Identifiable {
    case assistant, editBot(UUID)
    case groupSettings, bots, firstChat
    case unlock, export, notifications, usage, currentUsage, search, appearance, whatsNew, updates, configuration, models, welcome, checkpoints, branches, turnHistory, pi, mcp, compactContext, delegate, fullScreenNotice
    var id: Self { self }
}

enum ChatWindowRequest { case standard, mini }

@main
@MainActor
struct MowenApp: App {
    @NSApplicationDelegateAdaptor(QuitGuard.self) private var quitGuard
    @State private var store = ChatStore(
        directory: URL.applicationSupportDirectory.appending(path: "MowenChat")
    )
    @State private var newChatRequest = 0
    @State private var panel: Panel?
    @State private var windowRequest: ChatWindowRequest?
    @Environment(\.openWindow) private var openWindow
    @AppStorage("inkTheme") private var theme = Theme.system

    var body: some Scene {
        let language = LanguageSettings.shared.resolved
        Window(tr("墨问"), id: "chat") {
            ChatWindow(store: store, panel: $panel, windowRequest: $windowRequest, windowOwner: quitGuard, newChatRequest: newChatRequest)
                .environment(\.locale, Locale(identifier: language.rawValue))
                .onChange(of: language, initial: true) { store.setReplyLanguage(language) }
                .preferredColorScheme(theme.scheme)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    store.shutdown()
                }
        }
        .onChange(of: language, initial: true) {
            TaskNotifications.shared.install(store: store) { [openWindow] id in
                if store.library.chats.contains(where: { $0.id == id }) {
                    panel = nil
                    store.select(id)
                }
                windowRequest = .standard
                openWindow(id: "chat")
                NSApp.activate(ignoringOtherApps: true)
            }
            quitGuard.installChatOpener { [openWindow, request = $windowRequest] in
                request.wrappedValue = .standard
                openWindow(id: "chat")
            }
            quitGuard.miniStatus.install { [openWindow, request = $windowRequest] in
                request.wrappedValue = .mini
                openWindow(id: "chat")
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1140, height: 800)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(tr("新对话")) { newChatRequest &+= 1 }.keyboardShortcut("n")
                    .disabled(store.locked || panel != nil)
                Button(tr("任务用量")) { panel = .usage }.keyboardShortcut("j", modifiers: [.command, .shift])
                Button(tr("搜索对话…")) { panel = .search }.keyboardShortcut("k")
                    .disabled(store.locked || panel != nil)
            }
            CommandGroup(after: .appInfo) {
                if ReleaseNotice.installed != nil {
                    Button(tr("版本新特性")) { panel = .whatsNew }.disabled(panel != nil)
                }
                Button(tr("检查更新…")) { panel = .updates }.disabled(panel != nil)
            }
            CommandGroup(replacing: .appSettings) {
                Button(tr("设置…")) { panel = .appearance }.keyboardShortcut(",")
                    .disabled(panel != nil)
            }
        }
    }
}

struct CollaborationDraft: Codable, Equatable, Sendable {
    var goal = ""
    var paths = ""
    var supplement = ""
    var run: UUID?
    var empty: Bool { goal.isEmpty && paths.isEmpty && supplement.isEmpty }
    func matches(_ id: UUID?) -> Bool { run == id && !empty }
}

struct Draft: Codable, Equatable, Sendable {
    var collaboration: CollaborationDraft?
    var recipients: [UUID]?
    var quote: UUID?
    var noHistory: Bool?
    var empty: Bool { text.isEmpty && images.isEmpty && files.isEmpty && collaboration?.empty != false }
    var text = ""
    var images: [Data] = []
    var files: [Attachment] = []
    var foldedPastes: [NSRange]?
}

@MainActor
struct ChatWindow: View {
    let store: ChatStore
    @Binding var panel: Panel?
    var windowRequest: Binding<ChatWindowRequest?> = .constant(nil)
    var windowOwner: QuitGuard?
    var newChatRequest = 0
    @State var creation: CreationDraft? = nil
    @State private var leaveCreation: SidebarAction?
    @State private var creationCaret: (id: UUID, range: NSRange)?
    @AppStorage("projectHierarchy") private var projectHierarchy = true
    private var creating: Bool { !mini && creation != nil }
    var releaseNotice: ReleaseNotice? = .installed
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("inkTheme") private var theme = Theme.system
    @AppStorage("inkAccent") private var accent = InkAccent.clay
    @AppStorage("inkGlass") private var glass = true
    @AppStorage("miniWindowPinned") private var pinned = true
    @State private var desktop = DesktopWindow()
    @State private var layout = WindowLayout()
    @State private var windowChange: WindowTransition?
    @State private var reverseAfterResize = false
    @State private var moreOpen = false
    @State private var folded = false
    @AppStorage("inspectorPinned") private var inspectorPinned = false
    @AppStorage("inspectorWidth") private var inspectorWidth = 0.0
    @State private var dividerOffset: CGFloat = 0
    @State private var followingBeforeDrag: Bool?
    @State private var inspectorOpen = false
    @State private var drawerOpen = false
    @State private var savedCaret: (chat: UUID, range: NSRange)?
    @State private var inspectorTab = InspectorTab.files
    @State private var sessions = WorkspaceSessions()
    @State private var following = true
    @State private var recoveredOffsets: [UUID: [Int]] = [:]
    @State private var resizeFollowID = UUID()
    @State private var renaming: Conversation?
    @State private var newName = ""
    @State private var deleting: Conversation?
    @State private var stopping = Set<UUID>()
    @State private var restored = false
    @State private var writer = RecoveryWriter()
    @State private var drafts: [UUID: Draft] = [:]
    @State private var warning: String?
    @State private var importing = false
    @State private var assignment = ""
    @AppStorage("didSeeConnectionGuide") private var seenGuide = false
    @State private var connectionSource: Service?
    @State private var connected = false
    private var access: VerifiedModels { VerifiedModels(store) }
    private var needsUnlock: Bool {
        !chat.service.oauth && !store.vault.unlocked && store.vault.storage(for: chat.service.account) == .encrypted
    }
    private var connectionPanel: Panel {
        guard chat.service.supportedProvider else { return .configuration }
        return needsUnlock ? .unlock : .models
    }
    private func credential() throws -> String {
        let service = chat.service
        if !service.oauth, store.vault.storage(for: service.account) == .encrypted, !store.vault.unlocked { return "" }
        do { return try access.credential(for: service) }
        catch let error as SetupError where error.keychainStatus != nil { return "" }
    }
    @State private var pending: (chat: UUID, retry: Bool, suggestion: String?)?
    @State private var typing = false

    private var recoveryURL: URL {
        store.installer.agent.deletingLastPathComponent().appendingPathComponent("drafts.plist")
    }
    private var recovery: RecoveryState { sessions.recovery(drafts: drafts) }

    private func restoreDrafts() {
        guard !restored, !store.locked else { return }
        do {
            let state = try RecoveryState.read(recoveryURL)
            let ids = Set(store.library.chats.map(\.id))
            drafts = state.drafts.filter { ids.contains($0.key) }
            sessions.recover(state, ids: ids)
            restored = true
        } catch { warning = tr("无法读取草稿，已保留原文件。") }
    }

    private func prepareQuit() -> NSApplication.TerminateReply {
        guard restored else { return .terminateNow }
        do { try writer.flush(recovery, to: recoveryURL) }
        catch { NSAlert(error: error).runModal(); return .terminateCancel }
        if store.storageError != nil {
            store.save()
            if let issue = store.storageError {
                let alert = NSAlert()
                alert.messageText = tr(issue)
                alert.informativeText = tr("未保存的权限变更可能在重启后丢失。")
                alert.addButton(withTitle: tr("取消"))
                alert.addButton(withTitle: tr("仍然退出"))
                guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            }
        }
        guard recovery.hasChanges else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = tr("有尚未保存的文件")
        alert.informativeText = tr("可以保留草稿，下次打开墨问时继续编辑。")
        alert.addButton(withTitle: tr("保留草稿并退出"))
        alert.addButton(withTitle: tr("取消"))
        alert.addButton(withTitle: tr("全部保存"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .terminateNow
        case .alertThirdButtonReturn:
            Task {
                do {
                    try await sessions.saveAll()
                    try writer.flush(recovery, to: recoveryURL)
                    QuitGuard.finishDeferredQuit(allow: !recovery.hasChanges)
                } catch {
                    NSAlert(error: error).runModal()
                    QuitGuard.finishDeferredQuit(allow: false)
                }
            }
            return .terminateLater
        default: return .terminateCancel
        }
    }

    private var palette: Palette {
        Palette(theme.scheme ?? scheme, accent: accent, glass: glass, reduceTransparency: reduceTransparency)
    }
    private var mini: Bool { layout.isMini }
    private var chat: Conversation { store.library.current }
    private var workspaceBusy: Bool {
        !store.workspaceRuns(for: chat).isEmpty ||
            recovery.edits.contains { $0.original.root.path == chat.workspace } ||
            recovery.rules.contains { $0.root.path == chat.workspace }
    }
    @State private var historyOrder = HistoryOrder()
    @State private var searchTarget: HistoryHit?
    private var groups: [HistorySection] { historyOrder.groups(recovery.history(in: store.library)) }
    private var ordered: [Conversation] { groups.flatMap(\.chats) }
    private var buttonSize: CGFloat { mini ? 27 : 34 }

    private var windowLayout: some View {
        GeometryReader { proxy in
            let windowWidth = proxy.size.width
            let resting = inspectorLayout(windowWidth, preferred: inspectorWidth)
            let side = dividerOffset == 0 ? resting :
                inspectorLayout(windowWidth, preferred: max(1, resting.width - dividerOffset))
            ZStack(alignment: .trailing) {
                workspace
                    .padding(.trailing, side.overlaysChat ? 0 : side.width)
                    .disabled(drawerOpen)
                    .accessibilityHidden(side.overlaysChat)
                if side.overlaysChat {
                    Color.black.opacity(0.16).onTapGesture { toggleInspector() }
                }
                if side != .hidden {
                    ChatInspector(store: store, sessions: sessions, tab: $inspectorTab,
                                  pinned: $inspectorPinned, drawer: side.overlaysChat,
                                  panelPresented: panel != nil, close: toggleInspector, manage: { panel = $0 ? .mcp : .pi },
                                  attach: { file in
                                      if (drafts[chat.id]?.files.count ?? 0) < 4 {
                                          drafts[chat.id, default: Draft()].files.append(file)
                                      } else { warning = tr("每条消息最多添加 4 个文档。") }
                                      if drawerOpen { toggleInspector() }
                                  }, insert: { text in
                                      seed((drafts[chat.id]?.text.isEmpty == false ? "\n\n" : "") + text)
                                      if drawerOpen { toggleInspector() }
                                  })
                        .id(chat.id)
                        .frame(width: side.width)
                        .overlay(alignment: .leading) {
                            if !side.overlaysChat {
                                InspectorDivider(width: side.width, restingWidth: resting.width,
                                                 preview: { translation in
                                    if followingBeforeDrag == nil { followingBeforeDrag = following }
                                    dividerOffset = translation
                                }) { requested in
                                    inspectorWidth = requested.map {
                                        inspectorLayout(windowWidth, preferred: max(1, $0)).width
                                    } ?? 0
                                    if followingBeforeDrag ?? following { resizeFollowID = UUID() }
                                    clearDividerDrag()
                                }
                                .frame(width: 10).offset(x: -5)
                                .onDisappear(perform: clearDividerDrag)
                            }
                        }
                }
            }
            .onChange(of: proxy.size) {
                if windowChange == nil && following { resizeFollowID = UUID() }
            }
            .onChange(of: side.overlaysChat) { _, modal in
                updateDrawerFocus(modal)
            }
        }
    }

    private var anchoredWindow: some View {
        windowLayout
        .onChange(of: newChatRequest) { navigate(.newConversation) }
        .alert("放弃未保存的创建内容？", isPresented: Binding(
            get: { leaveCreation != nil }, set: { if !$0 { leaveCreation = nil } }
        ), presenting: leaveCreation) { next in
            Button("继续编辑", role: .cancel) {}
            Button("放弃并切换", role: .destructive) {
                creation = nil
                creationCaret = nil
                navigate(next)
            }
        } message: { _ in Text("已保存的项目和 Bot 资料不会受影响。") }
        .windowViewport(windowChange, layout: layout)
        .windowSurface(mini ? .mini : .main)
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowAnchor(desktop: desktop).frame(width: 0, height: 0))
        .onChange(of: desktop.window, initial: true) { windowOwner?.chatWindow = desktop.window }
        // A click can precede window attachment when reopening a closed scene.
        .onChange(of: desktop.window == nil ? nil : windowRequest.wrappedValue, initial: true) { _, request in
            guard let request, let window = desktop.window else { return }
            windowRequest.wrappedValue = nil
            showWindow(window, as: request)
        }
        .onChange(of: palette.brand, initial: true) { _, brand in
            if let icon = brand.icon { NSApplication.shared.applicationIconImage = icon }
        }
    }

    private var trackedWindow: some View {
        anchoredWindow
        .onChange(of: recovery) { _, value in
            if restored { writer.schedule(value, to: recoveryURL) { warning = tr("草稿保存失败，请检查磁盘空间。") } }
        }
        .onChange(of: store.library.chats.map(\.id)) { _, ids in
            let retained = Set(ids)
            drafts = drafts.filter { retained.contains($0.key) }
            sessions.prune(store.library.chats)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            sessions.prune([])
        }
        // Persist only the next-launch preference, outside the animated transaction.
        .onChange(of: inspectorPinned && inspectorOpen) { _, restore in
            UserDefaults.standard.set(restore, forKey: "inspectorWasOpen")
        }
        .onChange(of: pinned) { if mini { desktop.window?.level = pinned ? .floating : .normal } }
        .onChange(of: chat.id, initial: true) {
            warning = nil
            store.markRead(chat.id)
            if searchTarget?.id != chat.id { searchTarget = nil }
            if !drawerOpen && panel == nil { focusComposer() }
        }
    }

    private var connectedWindow: some View {
        trackedWindow
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if store.vault.hasLockedKeys { store.vault.restoreUnlock(using: Keychain.silentUnlock) }
            connected = access.configured(chat.service)
        }
        .onChange(of: store.failures.merging(store.compactionFailures) { _, new in new }) { previous, current in
            for (id, error) in current where previous[id] != error {
                if let service = store.library.chats.first(where: { $0.id == id })?.service {
                    access.handleDenial(error, for: service)
                }
            }
            connected = access.configured(chat.service)
        }
        .onChange(of: chat.service, initial: true) {
            if store.vault.hasLockedKeys { store.vault.restoreUnlock(using: Keychain.silentUnlock) }
            connected = access.configured(chat.service)
        }
        .onAppear {
            restoreDrafts()
            QuitGuard.check = { prepareQuit() }
            inspectorOpen = inspectorPinned && UserDefaults.standard.bool(forKey: "inspectorWasOpen")
            if Provider.needsWelcome(seen: seenGuide, locked: store.locked, library: store.library),
               !access.configured(chat.service) {
                panel = .welcome
            } else {
                presentReleaseNotice()
            }
        }
    }

    var body: some View {
        connectedWindow
        .inkSheet(item: $panel, onDismiss: {
            if QuitGuard.update.requested {
                // AppKit ignores terminate while a sheet still owns the window.
                // A deferred quit spins AppKit's modal loop. Don't occupy the
                // main dispatch queue that the asynchronous save must resume on.
                RunLoop.main.perform(inModes: [.default]) {
                    MainActor.assumeIsolated {
                        QuitGuard.update.afterDismissal(busy: store.busy) { NSApp.terminate(nil) }
                        if QuitGuard.update.required && panel == nil { panel = .updates }
                    }
                }
                return
            }
            pending = nil
            connected = access.configured(chat.service)
            presentReleaseNotice()
            if !drawerOpen, panel == nil {
                focusComposer(selection: savedCaret?.chat == chat.id ? savedCaret?.range : nil)
                savedCaret = nil
            }
        }) { item in
            sheet(item).preferredColorScheme(theme.scheme)
        }
        .inkSheet(item: $renaming) { _ in
            ActionDialog(title: tr("重命名对话"), symbol: "pencil", confirm: tr("保存"),
                         compact: mini, defaultAction: true, action: saveName) {
                TextField(tr("对话名称"), text: $newName).inkField().onSubmit(saveName)
            }
            .preferredColorScheme(theme.scheme)
        }
        .inkSheet(item: $deleting) { item in
            ActionDialog(title: tr("删除对话"), symbol: "trash", confirm: tr("删除对话"),
                         destructive: true, compact: mini, action: {
                deleting = nil
                store.delete(item.id)
                if !store.library.chats.contains(where: { $0.id == item.id }) { drafts[item.id] = nil }
            }) {
                Text(verbatim: item.title).font(.inkTitle(14))
                if recovery.edits.contains(where: { $0.chat == item.id }) || recovery.rules.contains(where: { $0.chat == item.id }) {
                    Text(tr("此对话有未保存的文件，删除后草稿也会丢失。")).foregroundStyle(palette.warning)
                }
                Text(tr("本机上的消息和附件将被删除。工具已写入的文件会保留。"))
                    .foregroundStyle(palette.muted)
            }
            .preferredColorScheme(theme.scheme)
        }
        .environment(\.inkPalette, palette)
        .foregroundStyle(palette.ink)
        .environment(\.historyDestination, searchTarget?.id == chat.id ? searchTarget?.location : nil)
        .tint(palette.accent)
        .disabled(store.locked)
    }

    private var workspace: some View {
        HStack(spacing: 0) {
            if !mini && !folded {
                HistorySidebar(store: store, groups: groups, fold: toggleSidebar,
                               search: { panel = .search }, activity: { panel = .usage }, settings: { panel = .appearance },
                               navigate: navigate, creating: creating,
                               unsavedChats: Set(recovery.edits.map(\.chat) + recovery.rules.map(\.chat)), manageBots: { panel = .bots },
                               rename: rename, delete: { deleting = $0 })
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            VStack(spacing: 0) {
                header
                if let error = store.storageError {
                    HStack {
                        Text(tr(error)).foregroundStyle(.red)
                        if !store.locked { Button(tr("重新保存")) { store.save() } }
                    }.padding(10)
                }
                if let error = store.commandError {
                    HStack {
                        Text(tr(error)).font(.callout).foregroundStyle(.red)
                        IconControl(symbol: "xmark", title: tr("关闭"), size: 24, action: store.dismissCommandError)
                    }.padding(.horizontal, 12)
                }
                if let creation, !mini {
                    ConversationSetup(store: store, draft: creation, manageBots: { panel = .bots },
                                      cancel: cancelCreation, created: finishCreation)
                } else if let group = chat.group {
                    groupView(chat, group)
                } else {
                    ordinaryConversation
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(mini ? Color.clear : palette.canvas.opacity(palette.glass ? 0.81 : 1))
            .clipShape(RoundedRectangle(cornerRadius: mini || folded ? 0 : 12, style: .continuous))
        }
    }

    private func groupView(_ item: Conversation, _ group: AgentGroup) -> some View {
        GroupConversation(store: store, chat: item, group: group, compact: mini,
                          draft: Binding(get: { drafts[item.id] ?? Draft() }, set: { drafts[item.id] = $0 }),
                          settings: { panel = .groupSettings }, connect: { panel = .models },
                          editBot: { panel = .editBot($0) })
            .environment(\.deliveryBusy, workspaceBusy)
            .environment(\.openStandardProject, { windowRequest.wrappedValue = .standard })
            .id(item.id)
    }

    @ViewBuilder private var ordinaryConversation: some View {
        let starting = !mini && chat.messages.isEmpty
        if starting { Spacer(minLength: 0) }
        conversation
        if !turnQueue.messages.isEmpty && !queueInHeader {
            queueBar
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, mini ? MiniLayout.inputInset : ChatLayout.gutter)
                .padding(.top, 4)
                .layoutPriority(1)
        }
        composer(for: chat)
            .padding(.horizontal, mini ? MiniLayout.inputInset : ChatLayout.gutter)
            .padding(.top, mini ? 6 : (starting ? 24 : 8))
            .padding(.bottom, mini ? MiniLayout.inputInset : 20)
            .frame(maxWidth: .infinity)
            .layoutPriority(1)
        if starting { Spacer(minLength: 0) }
    }

    private func clearDividerDrag() {
        dividerOffset = 0
        followingBeforeDrag = nil
    }

    private func inspectorLayout(_ width: CGFloat, preferred: CGFloat) -> InspectorLayout {
        InspectorLayout(width: width, open: inspectorOpen && !creating && chat.group == nil, mini: mini,
                        preferredWidth: preferred, historyVisible: !folded)
    }

    private func toggleInspector() {
        desktop.transitionInspector(reduceMotion: reduceMotion || windowChange != nil) {
            inspectorOpen.toggle()
            if following { resizeFollowID = UUID() }
        }
    }

    private func updateDrawerFocus(_ opening: Bool) {
        if opening {
            desktop.drawerComposer = nil
            if typing, let editor = desktop.window?.firstResponder as? ComposerEditor.Input {
                desktop.drawerComposer = editor
                savedCaret = (chat.id, editor.selectedRange())
            }
            typing = false
            drawerOpen = true
            return
        }

        drawerOpen = false
        let range = savedCaret?.chat == chat.id ? savedCaret?.range : nil
        savedCaret = nil
        let id = chat.id
        // Wait until the workspace is enabled again.
        DispatchQueue.main.async { [weak field = desktop.drawerComposer] in
            guard !drawerOpen, chat.id == id, panel == nil else { return }
            if let field, let range,
               desktop.restoreComposer(field, text: drafts[id]?.text ?? "", selection: range) { return }
            focusComposer(selection: range)
        }
    }

    private func focusComposer(selection range: NSRange? = nil) {
        guard !creating else { return }
        typing = true
        let id = chat.id
        let expected = drafts[id]?.text ?? ""
        // The editor uses one UTF-16 position per folded paste.
        DispatchQueue.main.async {
            guard !creating, !drawerOpen, typing, panel == nil, chat.id == id,
                  let editor = desktop.window?.firstResponder as? ComposerEditor.Input,
                  editor.messageText == expected, !editor.hasMarkedText() else { return }
            let end = editor.string.utf16.count
            if let range, range.location <= end, range.length <= end - range.location {
                editor.setSelectedRange(range)
            } else {
                editor.setSelectedRange(NSRange(location: end, length: 0))
            }
        }
    }

    private func presentReleaseNotice() {
        guard let notice = releaseNotice,
              notice.shouldPresent(ready: !store.locked && panel == nil && !drawerOpen) else { return }
        panel = .whatsNew
    }

    @ViewBuilder private func sheet(_ item: Panel) -> some View {
        switch item {
        case .firstChat:
            FirstChatChoice(start: { panel = nil }, team: {
                panel = nil
                beginCreation()
            })
        case .editBot(let id):
            GroupSettings(store: store, page: .bots, compact: mini, connect: { panel = .models }, initialBotID: id)
        case .bots, .groupSettings:
            GroupSettings(store: store, page: item, compact: mini, connect: { panel = .models })
        case .whatsNew:
            if let notice = releaseNotice {
                WhatsNew(notice: notice, compact: mini) { panel = nil }
            }
        case .fullScreenNotice:
            ActionDialog(title: tr("切换窗口模式"), symbol: "rectangle.on.rectangle", confirm: tr("知道了"),
                         compact: mini, notice: true, action: { panel = nil }) {
                Text(tr("请先退出全屏，再切换窗口模式。"))
            }
        case .compactContext:
            ActionDialog(title: tr("压缩上下文"), symbol: "arrow.down.right.and.arrow.up.left", confirm: tr("压缩"),
                         compact: mini, action: {
                withKey { key in store.compact(key: key) }
                if panel == .compactContext { panel = nil }
            }) {
                Text(tr("Pi 会调用当前模型总结较早的内容，可能计费。原始消息仍保留。"))
            }
        case .delegate:
            ActionDialog(title: tr("启动只读子任务"), symbol: "arrow.triangle.branch", confirm: tr("启动"),
                         enabled: !assignment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                         compact: mini, defaultAction: true, action: startDelegate) {
                Text(tr("使用当前模型和审批策略，单独运行。仅发送任务说明，完成后可将结果带回主对话。"))
                TextField(tr("说明要独立检查的内容"), text: $assignment).inkField().onSubmit(startDelegate)
                if let error = store.commandError { Text(tr(error)).foregroundStyle(.red) }
            }
        case .branches:
            ConversationBranches(store: store, compact: mini) { panel = nil }
        case .turnHistory:
            if let project = store.library.currentProject, let path = chat.workspace {
                TurnHistory(chat: chat, folder: TurnReport.folder(store.installer, project: project.id),
                            root: URL(fileURLWithPath: path, isDirectory: true), compact: mini,
                            running: store.running(chat.id), busy: workspaceBusy, close: { panel = nil })
                    .id(chat.id)
            }
        case .checkpoints:
            if let project = store.library.currentProject {
                ProjectCheckpoints(project: project, runtime: store.installer, compact: mini, chat: chat,
                                   busy: store.library.chats.contains { $0.project == project.id && store.running($0.id) })
            }
        case .unlock:
            KeyStorageDialog(vault: store.vault, compact: mini, prompt: KeyStoragePrompt(initial: .encrypted, unlockOnly: true),
                             account: chat.service.account, resume: pending?.chat == chat.id) { _ in
                let queued = pending
                pending = nil
                panel = nil
                if let queued, queued.chat == chat.id, access.allows(chat.service) {
                    submit(retry: queued.retry, suggestion: queued.suggestion)
                }
            }
        case .export:
            ExportDialog(export: ConversationExport(chat, recoveredOffsets: recoveredOffsets), compact: mini)
        case .notifications:
            NotificationPreferences(store: store, compact: mini)
        case .usage, .currentUsage:
            ActivityCenter(library: store.library, compact: mini, initialScope: item == .currentUsage ? .current : .all) {
                panel = nil
            }
        case .search:
            HistorySearch(chats: ordered, compact: mini, projects: store.library.projects) { hit in
                DispatchQueue.main.async {
                    searchTarget = hit
                    navigate(.select(hit.id))
                }
            }.onAppear { searchTarget = nil }
        case .appearance:
            AppearanceSettings(compact: mini, reduceTransparency: reduceTransparency,
                               models: { panel = .models }, pi: { panel = .pi },
                               updates: { panel = .updates }, notifications: { panel = .notifications },
                               bots: { panel = .bots })
        case .updates:
            SoftwareUpdates(store: store, compact: mini, close: { panel = nil })
        case .pi, .mcp:
            PiSetup(store: store, compact: mini, done: { panel = nil }, openMCP: item == .mcp)
        case .assistant:
            AssistantPicker(store: store, compact: mini, configure: { panel = .configuration },
                            manage: { panel = .bots }, close: { panel = nil })
        case .configuration:
            ModelConfiguration(store: store, compact: mini, more: { connectionSource = $0; panel = .models }) { service in
                if store.configure(service) { warning = nil }
            }
        case .welcome, .models:
            ModelSettings(store: store, compact: mini, welcome: item == .welcome,
                          resume: pending?.chat == chat.id, source: connectionSource) { connected in
                connectionSource = nil
                seenGuide = true
                let queued = pending
                pending = nil
                panel = connected && item == .welcome && !mini && queued == nil && chat.group == nil &&
                    chat.messages.isEmpty && (store.library.bots ?? []).isEmpty ? .firstChat : nil
                if connected, let queued, queued.chat == chat.id {
                    submit(retry: queued.retry, suggestion: queued.suggestion)
                }
            }
        }
    }

    @ViewBuilder private var header: some View {
        if mini {
            MiniWindowHeader(title: chat.isEmptyComposer ? store.library.currentProject?.name ?? tr("墨问") : chat.title) { tools }
        } else {
            HStack(spacing: 10) {
                if folded {
                    IconControl(symbol: "sidebar.left", title: tr("展开侧栏"), action: toggleSidebar)
                }
                if creating {
                    Label("新建群聊", systemImage: "person.2").font(.inkTitle(16))
                } else if let project = store.library.currentProject {
                    Label(project.name, systemImage: chat.worktree != nil ? "arrow.triangle.branch" : project.trusted ? "checkmark.shield" : "folder")
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 138, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(palette.muted).help(chat.workspace ?? project.directory)
                    if !chat.isEmptyComposer {
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(palette.muted)
                    }
                } else if chat.group == nil && chat.supervisor == nil && (!inspectorOpen || inspectorTab == .browser) {
                    ConversationDirectory(store: store, sessions: sessions)
                        .frame(maxWidth: 146, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                }
                if !creating && !chat.isEmptyComposer {
                    Text(verbatim: chat.title)
                        .font(.inkTitle(16)).lineLimit(1).truncationMode(.middle)
                        .help(chat.title).allowsHitTesting(false)
                }
                Spacer(minLength: 18)
                if creating {
                    IconControl(symbol: "arrow.down.right.and.arrow.up.left", title: tr("迷你窗口（⇧⌘M）"),
                                size: buttonSize, action: toggleMode).keyboardShortcut("m", modifiers: [.command, .shift])
                        .foregroundStyle(palette.muted)
                } else {
                    tools.fixedSize().glassToolbar().foregroundStyle(palette.muted).tint(palette.muted)
                }
            }
            .padding(.leading, folded ? 82 : 24)
            .padding(.trailing, 18)
            .frame(height: 56)
            .background(WindowDragArea())
            .overlay(alignment: .bottom) {
                InkRule()
            }
        }
    }

    private func performMore(_ action: ConversationMenu.Action) {
        moreOpen = false
        switch action {
        case .activity: panel = .currentUsage
        case .pin: store.pin(chat.id)
        case .rename: rename(chat)
        case .branches: panel = .branches
        case .export: panel = .export
        case .compact: panel = .compactContext
        case .newChat: store.newConversation()
        case .turns: panel = .turnHistory
        case .checkpoints: panel = .checkpoints
        case .standalone: store.create()
        case .inProject: store.createInProject()
        case .parent: if let parent = chat.supervisor { store.select(parent) }
        case .returnResult: if let parent = chat.supervisor { returnResult(parent) }
        case .delegate: panel = .delegate
        case .models: panel = .models
        case .settings: panel = .appearance
        case .theme: theme = palette.dark ? .light : .dark
        case .delete: deleting = chat
        }
    }

    private var tools: some View {
        HStack(spacing: 1) {
            if queueInHeader { queueBar }
            if !mini && folded {
                IconControl(symbol: "square.and.pencil", title: tr("新对话"), size: buttonSize) { navigate(.newConversation) }
            }
            if mini || folded {
                IconControl(symbol: "magnifyingglass", title: tr("搜索对话"), size: buttonSize) { panel = .search }
            }
            if mini {
                IconControl(symbol: pinned ? "pin.fill" : "pin", title: pinned ? tr("取消置顶") : tr("窗口置顶"),
                            size: buttonSize) { pinned.toggle() }
                    .foregroundStyle(pinned ? palette.accent : palette.muted)
            }
            IconControl(symbol: mini ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left",
                        title: mini ? tr("恢复标准窗口（⇧⌘M）") : tr("迷你窗口（⇧⌘M）"),
                        size: buttonSize, action: toggleMode)
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Button { moreOpen = true } label: {
                Image(systemName: "ellipsis").frame(width: buttonSize, height: buttonSize).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(tr("更多选项"))
            .popover(isPresented: $moreOpen, arrowEdge: .bottom) {
                ConversationMenu(chat: chat, compact: mini, running: store.running(chat.id),
                                 hasParent: chat.supervisor.map { id in store.library.chats.contains { $0.id == id } } ?? false,
                                 dark: palette.dark, perform: performMore)
                    .id(chat.id)
            }
            if !mini && chat.group == nil {
                IconControl(symbol: "sidebar.right", title: inspectorOpen ? tr("收起右栏（⇧⌘I）") : tr("展开右栏（⇧⌘I）"),
                            size: buttonSize, action: toggleInspector)
                    .foregroundStyle(inspectorOpen ? palette.accent : palette.muted)
                    .keyboardShortcut("i", modifiers: [.command, .shift])
            }
        }
    }

    private var conversation: some View {
        Transcript(chat: chat, running: store.running(chat.id),
                   palette: palette, compact: mini,
                   failure: store.failures[chat.id], retry: { submit(retry: true) },
                   fork: store.fork, suggest: { submit(suggestion: $0) }, seed: insertStarter, addImage: { importing = true },
                   following: $following.transcriptFollow(for: chat.id) { store.library.selected },
                   resizeFollowID: resizeFollowID, recoveredOffsets: recoveredOffsets)
            .id(chat.id)
            .task(id: chat.id) {
                let current = chat
                recoveredOffsets = [:]
                let log = LocalPi(root: store.installer.parent)
                guard let positions = try? await log.replyOffsets(for: current),
                      !Task.isCancelled, current.id == chat.id else { return }
                recoveredOffsets = positions
            }
    }

    private var turnQueue: TurnQueue {
        TurnQueue(messages: chat.queued ?? [], running: store.running(chat.id),
                  compacting: store.tools[chat.id]?.name == "压缩上下文", steering: store.steering)
    }

    private var queueInHeader: Bool {
        mini && store.approvals[chat.id] != nil && !turnQueue.messages.isEmpty
    }

    private var queueBar: some View {
        let item = chat
        return QueueBar(queue: turnQueue, compact: mini, badgeOnly: queueInHeader, steer: { message in
            guard let reply = item.messages.last?.id else { return }
            store.steer(message.id, reply: reply)
        }, edit: { message in
            let current = drafts[item.id] ?? Draft()
            guard current.text.isEmpty && current.images.isEmpty && current.files.isEmpty else {
                warning = tr("请先处理输入框里的草稿。")
                return
            }
            guard restored else { warning = tr("无法读取草稿，已保留原文件。"); return }
            var next = recovery
            next.drafts[item.id] = Draft(text: message.text, images: message.images, files: message.files ?? [])
            do { try writer.flush(next, to: recoveryURL) }
            catch { warning = tr("草稿保存失败，请检查磁盘空间。"); return }
            if store.unqueue(message.id) {
                drafts[item.id] = next.drafts[item.id]
                warning = nil
                typing = true
            } else { try? writer.flush(recovery, to: recoveryURL) }
        }, remove: { store.unqueue($0.id) }, resume: {
            guard item.id == store.library.selected else { return }
            withKey { store.resume(key: $0) }
        }).id(item.id)
    }

    private func composer(for item: Conversation) -> some View {
        let condensed = mini && store.approvals[item.id] != nil
        return VStack(alignment: .leading, spacing: 8) {
            if stopping.contains(item.id) {
                HStack { ProgressView().controlSize(.small); Text(tr("正在停止…")) }
            } else if let request = store.approvals[item.id] {
                ToolApproval(request: request, compact: mini) { allow, choice in
                    store.decide(chat: item.id, request: request.id, allow: allow, choice: choice)
                }.id(request.id)
            } else if let tool = store.tools[item.id] {
                ToolProgress(tool: tool, compact: mini)
                    .id(tool.id ?? tool.name)
            }
            if !condensed {
                if !store.installer.ready && !store.locked {
                    Button(tr("内置引擎异常，查看详情")) { panel = .pi }.buttonStyle(.link)
                } else if !connected && !store.locked {
                    Button { panel = connectionPanel } label: {
                        if needsUnlock { Label(tr("解锁本地密钥"), systemImage: "lock.open") }
                        else { Label(chat.service.supportedProvider ? tr("连接模型后即可发送") : tr("此服务商已停用，请切换模型后继续。"), systemImage: "link") }
                    }.buttonStyle(.link)
                }
                if let notice = store.compactionFailures[chat.id] {
                    Text(tr(notice)).font(.callout).foregroundStyle(palette.muted)
                }
                if let warning { Text(warning).foregroundStyle(.red) }
            }
            Composer(draft: Binding(
                get: { drafts[item.id] ?? Draft() },
                set: { drafts[item.id] = $0 }
            ), importing: $importing, typing: $typing, compact: mini, condensed: condensed,
                     fastAvailable: store.fastAvailable, connected: connected, project: store.library.currentProject,
                     mode: item.mode, setMode: store.setMode,
                     references: ordered.filter { $0.id != item.id && !$0.messages.isEmpty },
                     policy: store.effectivePolicy(for: item), setPolicy: { store.setPolicy($0, for: item.id) },
                     running: store.running(item.id), palette: palette,
                     showConfiguration: {
                         if typing, let editor = desktop.window?.firstResponder as? NSTextView,
                            !editor.hasMarkedText() {
                             savedCaret = (item.id, editor.selectedRange())
                         }
                         panel = item.supervisor == nil ? .assistant : .configuration
                     }, send: { submit() },
                     stop: {
                         guard stopping.insert(item.id).inserted else { return }
                         Task { @MainActor in
                             await Task.yield()
                             if store.running(item.id) { store.stop(item.id) }
                             stopping.remove(item.id)
                         }
                     }, chat: item, runtime: store.installer, prompts: store.prompts,
                     command: quickCommand, append: enqueue,
                     canSteer: turnQueue.canSteer)
                .id(item.id)
        }.frame(maxWidth: mini ? .infinity : ChatLayout.column)
    }

    private func quickCommand(_ name: String) {
        if name == "compact" { panel = .compactContext; return }
        inspectorTab = name == "terminal" ? .terminal : name == "git" ? .git : .files
        if mini { toggleMode() }
        if !inspectorOpen { toggleInspector() }
    }

    private func enqueue(_ steer: Bool) {
        guard let draft = drafts[chat.id] else { return }
        if store.enqueue(text: draft.text, images: draft.images, files: draft.files, steer: steer) {
            drafts[chat.id] = nil
            warning = nil
            typing = true
        }
    }

    private func startDelegate() {
        guard panel == .delegate, !assignment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        withKey { key in
            if store.delegate(assignment, key: key) { assignment = ""; panel = nil }
        }
    }

    private func withKey(_ body: (String) -> Void) {
        do {
            let key = try credential()
            if key.isEmpty { panel = connectionPanel } else { body(key) }
        } catch { warning = (error as? SetupError)?.errorDescription ?? tr("无法读取凭据。") }
    }

    private func returnResult(_ parent: UUID) {
        guard let result = chat.messages.last, !result.interrupted, result.role == .assistant,
              let file = try? Attachment(name: chat.title, text: result.text),
              (drafts[parent]?.files.count ?? 0) < 4 else {
            warning = tr("请确认子任务已完成、结果不超过 128 KB 且主对话有附件空位。"); return
        }
        drafts[parent, default: Draft()].files.append(file)
        store.select(parent)
    }

    private func submit(retry: Bool = false, suggestion: String? = nil) {
        guard !store.running(chat.id) else { return }
        guard store.installer.ready else { panel = .pi; return }
        do {
            let key = try credential()
            guard !key.isEmpty else {
                connected = false
                guard chat.service.supportedProvider else { panel = .configuration; return }
                pending = (chat.id, retry, suggestion)
                panel = connectionPanel
                return
            }
            warning = nil
            searchTarget = nil
            following = true
            if retry { store.retry(key: key) }
            else if let suggestion { store.send(text: suggestion, images: [], key: key) }
            else {
                let draft = drafts[chat.id] ?? Draft()
                if store.send(text: draft.text, images: draft.images, key: key, files: draft.files) { drafts[chat.id] = nil }
            }
            typing = true
        } catch { warning = (error as? SetupError)?.errorDescription ?? tr("无法读取凭据。") }
    }

    private func insertStarter(_ text: String) {
        let draft = drafts[chat.id]?.text ?? ""
        seed(draft.isEmpty || draft.last?.isWhitespace == true ? text : " " + text)
    }

    private func seed(_ text: String) {
        drafts[chat.id, default: Draft()].text += text
        if drawerOpen { savedCaret = nil } else { focusComposer() }
    }

    private func beginCreation(project: UUID? = nil) {
        guard !mini else { return }
        if let creation {
            if let project { creation.select(project, library: store.library) }
            return
        }
        if let editor = desktop.window?.firstResponder as? ComposerEditor.Input {
            creationCaret = (chat.id, editor.selectedRange())
        }
        typing = false
        creation = CreationDraft(library: store.library, project: project)
    }

    private func cancelCreation() {
        creation = nil
        let caret = creationCaret?.id == chat.id ? creationCaret?.range : nil
        creationCaret = nil
        focusComposer(selection: caret)
    }

    private func finishCreation() {
        if chat.project != nil { projectHierarchy = true }
        creation = nil
        creationCaret = nil
        focusComposer()
    }

    private func navigate(_ action: SidebarAction) {
        if case .group(let id) = action {
            beginCreation(project: id)
            return
        }
        if creating {
            if creation?.dirty == true {
                leaveCreation = action
                return
            }
            creation = nil
            creationCaret = nil
        }
        switch action {
        case .select(let id):
            if chat.id == id { focusComposer() } else { store.select(id) }
        case .newConversation:
            if mini { store.newConversation() } else { store.create() }
        case .projectChat(let id): store.projectChat(id)
        case .group: break
        }
    }

    private func toggleSidebar() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { folded.toggle() }
    }

    private func showWindow(_ window: NSWindow, as request: ChatWindowRequest) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        guard panel == nil, renaming == nil, deleting == nil, !importing,
              window.attachedSheet == nil else { return }
        let needsToggle = mini != (request == .mini)
        if windowChange != nil {
            // Layout already describes the destination. Repeated clicks must not toggle it.
            reverseAfterResize = needsToggle
        } else if needsToggle {
            toggleMode()
        }
    }

    private func toggleMode() {
        guard let window = desktop.window, let screen = window.screen ?? NSScreen.main else { return }
        guard !window.styleMask.contains(.fullScreen) else { panel = .fullScreenNotice; return }
        // Never save an intermediate animation frame as either mode's resting position.
        if windowChange != nil {
            reverseAfterResize.toggle()
            return
        }
        if mini && creation != nil, let editor = desktop.window?.firstResponder as? ComposerEditor.Input {
            creationCaret = (chat.id, editor.selectedRange())
        }
        // Capture the user's reading position before SwiftUI reflows the transcript.
        let pinnedChat = following ? chat.id : nil
        var next = layout
        let frame = next.toggle(from: window.frame, visibleScreens: NSScreen.screens.map(\.visibleFrame),
                                currentScreen: screen.visibleFrame)
        let change = WindowTransition(window: window, frame: frame, reduceMotion: reduceMotion)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            windowChange = change
            layout = next
            typing = !creating
        }
        desktop.apply(next, change: change, pinned: pinned) {
            windowChange = nil
            if reverseAfterResize {
                reverseAfterResize = false
                toggleMode()
                return
            }
            if mini && creation != nil && creationCaret?.id == chat.id {
                focusComposer(selection: creationCaret?.range)
            }
            if pinnedChat == chat.id { resizeFollowID = UUID() }
        }
    }

    private func saveName() {
        guard let item = renaming else { return }
        renaming = nil
        store.rename(item.id, name: newName)
    }

    private func rename(_ item: Conversation) { newName = item.title; renaming = item }
}
