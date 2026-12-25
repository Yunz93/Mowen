import SwiftUI
import ChatCore

enum Panel: String, Identifiable {
    case search, appearance, models, welcome, pi
    var id: String { rawValue }
}

@main
@MainActor
struct MowenApp: App {
    @State private var store = ChatStore(
        directory: URL.applicationSupportDirectory.appending(path: "MowenChat")
    )
    @State private var panel: Panel?
    @AppStorage("inkTheme") private var theme = Theme.system

    var body: some Scene {
        Window("墨问", id: "chat") {
            ChatWindow(store: store, panel: $panel)
                .preferredColorScheme(theme.scheme)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    store.save()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1140, height: 800)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新对话") { store.create() }.keyboardShortcut("n")
                    .disabled(store.locked || panel != nil)
                Button("搜索对话…") { panel = .search }.keyboardShortcut("k")
                    .disabled(store.locked || panel != nil)
            }
            CommandGroup(replacing: .appSettings) {
                Button("设置…") { panel = .appearance }.keyboardShortcut(",")
                    .disabled(panel != nil)
            }
        }
    }
}

struct Draft {
    var text = ""
    var images: [Data] = []
}

@MainActor
struct ChatWindow: View {
    let store: ChatStore
    @Binding var panel: Panel?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("inkTheme") private var theme = Theme.system
    @AppStorage("inkAccent") private var accent = InkAccent.clay
    @AppStorage("inkGlass") private var glass = true
    @AppStorage("miniWindowPinned") private var pinned = true
    @State private var desktop = DesktopWindow()
    @State private var layout = WindowLayout()
    @State private var folded = false
    @State private var fullScreenNotice = false
    @State private var renaming: Conversation?
    @State private var newName = ""
    @State private var deleting: Conversation?
    @State private var drafts: [UUID: Draft] = [:]
    @State private var warning: String?
    @State private var importing = false
    @AppStorage("didSeeConnectionGuide") private var seenGuide = false
    @State private var hasKey = false
    @State private var pending: (chat: UUID, retry: Bool, suggestion: String?)?
    @FocusState private var typing: Bool

    private var palette: Palette {
        Palette(theme.scheme ?? scheme, accent: accent, glass: glass && !reduceTransparency)
    }
    private var mini: Bool { layout.isMini }
    private var chat: Conversation { store.library.current }
    private var groups: [HistorySection] { HistorySection.group(store.library.chats) }
    private var ordered: [Conversation] { groups.flatMap(\.chats) }
    private var buttonSize: CGFloat { mini ? 27 : 34 }

    var body: some View {
        HStack(spacing: 0) {
            if !mini && !folded {
                HistorySidebar(store: store, groups: groups, fold: toggleSidebar,
                               search: { panel = .search }, settings: { panel = .appearance },
                               rename: rename, delete: { deleting = $0 })
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            VStack(spacing: 0) {
                header
                if let error = store.storageError {
                    HStack {
                        Text(error).foregroundStyle(.red)
                        if !store.locked { Button("重新保存") { store.save() } }
                    }.padding(10)
                }
                conversation
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.canvas.opacity(mini && palette.glass ? 0.78 : 1))
            .clipShape(RoundedRectangle(cornerRadius: mini || folded ? 0 : 21, style: .continuous))
        }
        .frame(minWidth: layout.minimum.width, minHeight: layout.minimum.height)
        .background {
            if palette.glass { DesktopMaterial() } else { palette.sidebar }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowAnchor(desktop: desktop).frame(width: 0, height: 0))
        .onChange(of: palette.brand, initial: true) { _, brand in
            if let icon = brand.icon { NSApplication.shared.applicationIconImage = icon }
        }
        .onChange(of: pinned) { if mini { desktop.window?.level = pinned ? .floating : .normal } }
        .onChange(of: chat.id, initial: true) { warning = nil; typing = true }
        .onChange(of: chat.service.endpoint, initial: true) {
            hasKey = Keychain.contains(chat.service.endpoint)
        }
        .onAppear {
            if Provider.needsWelcome(seen: seenGuide, locked: store.locked, library: store.library),
               !Keychain.contains(chat.service.endpoint) { panel = .welcome }
        }
        .sheet(item: $panel, onDismiss: {
            pending = nil
            hasKey = Keychain.contains(chat.service.endpoint)
            typing = true
        }) { item in
            sheet(item).preferredColorScheme(theme.scheme)
        }
        .alert("请先退出全屏，再切换窗口模式。", isPresented: $fullScreenNotice) {
            Button("知道了", role: .cancel) {}
        }
        .alert("重命名对话", isPresented: presented($renaming), presenting: renaming) { item in
            TextField("对话名称", text: $newName)
            Button("保存") { store.rename(item.id, name: newName) }
            Button("取消", role: .cancel) {}
        }
        .alert("删除对话？", isPresented: presented($deleting), presenting: deleting) { item in
            Button("删除", role: .destructive) { store.delete(item.id); drafts[item.id] = nil }
            Button("取消", role: .cancel) {}
        } message: { item in Text("“\(item.title)”的消息和图片将从本机删除，无法撤销。") }
        .environment(\.inkPalette, palette)
        .foregroundStyle(palette.ink)
        .tint(palette.accent)
        .disabled(store.locked)
    }

    @ViewBuilder private func sheet(_ item: Panel) -> some View {
        switch item {
        case .search:
            HistorySearch(chats: ordered, compact: mini, select: store.select)
        case .appearance:
            AppearanceSettings(compact: mini, models: { panel = .models }, pi: { panel = .pi })
        case .pi:
            PiSetup(compact: mini, done: { panel = nil }).background(palette.canvas)
        case .welcome, .models:
            ModelSettings(store: store, compact: mini, welcome: item == .welcome,
                          resume: pending?.chat == chat.id) { connected in
                seenGuide = true
                let queued = pending
                pending = nil
                panel = nil
                if connected, let queued, queued.chat == chat.id {
                    submit(retry: queued.retry, suggestion: queued.suggestion)
                }
            }.background(palette.canvas)
        }
    }

    private var header: some View {
        HStack(spacing: mini ? 5 : 10) {
            if folded && !mini {
                IconControl(symbol: "sidebar.left", title: "展开侧栏", action: toggleSidebar)
            }
            Menu {
                Button("新对话", action: store.create)
                Button("搜索对话…") { panel = .search }
                Divider()
                ForEach(ordered) { item in
                    Button { store.select(item.id) } label: {
                        if item.id == chat.id { Label(item.title, systemImage: "checkmark") }
                        else { Text(item.title) }
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Text(chat.title).font(.inkTitle(mini ? 16 : 23)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(palette.muted)
                }
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: mini ? 165 : 370, alignment: .leading)
            .help("切换对话")
            Spacer(minLength: mini ? 8 : 18)
            tools.fixedSize()
        }
        .padding(.leading, mini ? 82 : (folded ? 89 : 34))
        .padding(.trailing, mini ? 10 : 26)
        .frame(height: mini ? 52 : 74)
        .background(WindowDragArea())
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.rule).frame(height: 1).padding(.horizontal, mini ? 12 : 32)
        }
    }

    private var tools: some View {
        HStack(spacing: 1) {
            if mini || folded {
                IconControl(symbol: "square.and.pencil", title: "新对话", size: buttonSize, action: store.create)
            }
            if mini {
                IconControl(symbol: pinned ? "pin.fill" : "pin", title: pinned ? "取消窗口置顶" : "窗口置顶",
                            size: buttonSize) { pinned.toggle() }
                    .foregroundStyle(pinned ? palette.accent : palette.ink)
            } else {
                IconControl(symbol: palette.dark ? "sun.max" : "moon", title: palette.dark ? "浅色模式" : "深色模式",
                            size: buttonSize) { theme = palette.dark ? .light : .dark }
            }
            IconControl(symbol: mini ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left",
                        title: mini ? "恢复标准窗口（⇧⌘M）" : "迷你窗口（⇧⌘M）",
                        size: buttonSize, action: toggleMode)
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Menu {
                ConversationActions(store: store, chat: chat, rename: rename, delete: { deleting = $0 })
                Divider()
                Button("设置…") { panel = .appearance }
                Button("模型与密钥…") { panel = .models }
            } label: {
                Image(systemName: "ellipsis").frame(width: buttonSize, height: buttonSize).contentShape(Rectangle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: buttonSize)
                .accessibilityLabel("更多选项")
        }.padding(mini ? 3 : 4).floatingSurface(24)
    }

    private var conversation: some View {
        Transcript(chat: chat, running: store.running(chat.id), palette: palette, compact: mini,
                   failure: store.failures[chat.id], retry: { submit(retry: true) },
                   suggest: { submit(suggestion: $0) }, seed: seed, addImage: { importing = true })
            .id(chat.id)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                composer(for: chat)
                    .padding(.horizontal, mini ? 14 : 34)
                    .padding(.bottom, mini ? 12 : 24)
                    .padding(.top, 10)
                    .frame(maxWidth: .infinity)
                    .background(LinearGradient(colors: [.clear, palette.canvas.opacity(mini ? 0.52 : 0.94)],
                                               startPoint: .top, endPoint: .bottom))
            }
    }

    private func composer(for item: Conversation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !hasKey && !store.locked {
                Button { panel = .models } label: {
                    Label("连接模型后即可发送", systemImage: "key")
                }.buttonStyle(.link)
            }
            if let warning { Text(warning).foregroundStyle(.red) }
            Composer(draft: Binding(
                get: { drafts[item.id] ?? Draft() },
                set: { drafts[item.id] = $0 }
            ), importing: $importing, typing: $typing, compact: mini,
                     service: item.service, services: store.library.services,
                     running: store.running(item.id), palette: palette,
                     configure: { store.configure($0); warning = nil },
                     settings: { panel = .models }, send: { submit() },
                     stop: { store.stop(item.id) })
                .id(item.id)
        }.frame(maxWidth: 732)
    }

    private func submit(retry: Bool = false, suggestion: String? = nil) {
        guard !store.running(chat.id) else { return }
        do {
            let key = try Keychain.read(chat.service.endpoint)
            guard !key.isEmpty else {
                hasKey = false
                pending = (chat.id, retry, suggestion)
                panel = .models
                return
            }
            warning = nil
            if retry { store.retry(key: key) }
            else if let suggestion { store.send(text: suggestion, images: [], key: key) }
            else {
                let draft = drafts[chat.id] ?? Draft()
                if store.send(text: draft.text, images: draft.images, key: key) { drafts[chat.id] = nil }
            }
            typing = true
        } catch { warning = "钥匙串读取失败，\(error.localizedDescription)" }
    }

    private func seed(_ text: String) {
        drafts[chat.id, default: Draft()].text += text
        typing = true
    }

    private func toggleSidebar() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { folded.toggle() }
    }

    private func toggleMode() {
        guard let window = desktop.window, let screen = window.screen ?? NSScreen.main else { return }
        guard !window.styleMask.contains(.fullScreen) else { fullScreenNotice = true; return }
        let frame = layout.toggle(from: window.frame, visibleScreens: NSScreen.screens.map(\.visibleFrame),
                                  currentScreen: screen.visibleFrame)
        desktop.apply(layout, frame: frame, pinned: pinned)
        typing = true
    }

    private func rename(_ item: Conversation) { newName = item.title; renaming = item }

    private func presented(_ binding: Binding<Conversation?>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue != nil }, set: { if !$0 { binding.wrappedValue = nil } })
    }
}
