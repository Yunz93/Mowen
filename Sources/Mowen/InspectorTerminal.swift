// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import WebKit
import CMowen
import ChatCore

extension Palette {
    // macOS WebKit and xterm both paint a backing. Composite the local terminal
    // as one layer so the window material shows through without black gutters.
    var terminalOpacity: Double { glass ? 0.88 : 1 }

    var terminalTheme: [String: String] {
        func hex(_ color: Color) -> String {
            let rgb = color.resolve(in: EnvironmentValues())
            return "#" + [rgb.red, rgb.green, rgb.blue].map {
                String(format: "%02x", Int(($0 * 255).rounded()))
            }.joined()
        }
        let background = hex(canvas)
        let cursor = hex(accent)
        return [
            "background": background, "foreground": hex(ink),
            "cursor": cursor, "cursorAccent": background,
            "selectionBackground": cursor + (dark ? "55" : "33"),
            "selectionInactiveBackground": cursor + "26",
            "scrollbarSliderBackground": hex(muted) + "55",
            "red": dark ? "#f69c91" : "#aa3f36",
            "green": hex(InkAccent.pine.color(dark: dark)),
            "yellow": dark ? "#e9c17e" : "#835b13",
            "blue": hex(InkAccent.ocean.color(dark: dark)),
            "magenta": hex(InkAccent.violet.color(dark: dark)),
            "cyan": dark ? "#80cccd" : "#226d72"
        ]
    }
}

// Only the local terminal document receives the message handler. Never share
// its content controller, web view or navigation policy with the browser.
private final class ShellBridge: NSObject, WKScriptMessageHandler {
    weak var target: TerminalSession?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
        target?.receive(body)
    }
}

@MainActor
final class TerminalSession: NSObject, ObservableObject, WKNavigationDelegate {
    let number: Int
    let root: URL
    let view: WKWebView
    private let bridge = ShellBridge()
    private let page: URL
    private var pageReady = false
    private var palette: Palette?
    private let writer = DispatchQueue(label: "mowen.terminal.input")
    private var handle: FileHandle?
    private var pid: Int32 = 0
    enum State: Equatable { case opening, running, failed, exited(Int32) }
    @Published private(set) var state = State.opening
    var status: String {
        switch state {
        case .opening: tr("正在打开终端…")
        case .running: ""
        case .failed: tr("无法启动终端")
        case .exited(let code): tr("已退出 · %@", String(code))
        }
    }

    init(root: URL, number: Int) {
        self.number = number
        self.root = root
        let kit = Bundle.main.url(forResource: "TerminalKit", withExtension: nil)
            ?? Bundle.module.url(forResource: "TerminalKit", withExtension: nil)!
        page = kit.appendingPathComponent("index.html")
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(bridge, name: "shell")
        view = WKWebView(frame: .zero, configuration: config)
        super.init()
        bridge.target = self
        view.navigationDelegate = self
        view.loadFileURL(page, allowingReadAccessTo: kit)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url?.standardizedFileURL == page.standardizedFileURL ? .allow : .cancel)
    }

    func updateTheme(_ palette: Palette) {
        self.palette = palette
        view.underPageBackgroundColor = NSColor(palette.canvas)
        guard pageReady else { return }
        view.callAsyncJavaScript("window.applyTheme(theme, dark, glass)",
                                 arguments: ["theme": palette.terminalTheme, "dark": palette.dark, "glass": palette.glass],
                                 in: nil, in: .page, completionHandler: nil)
    }

    func receive(_ body: [String: Any]) {
        if let input = body["input"] as? String { write(input); return }
        guard let cols = body["cols"] as? UInt16, let rows = body["rows"] as? UInt16 else { return }
        if body["ready"] as? Bool == true {
            pageReady = true
            if let palette { updateTheme(palette) }
            if pid == 0 { start(cols: cols, rows: rows) }
        } else if let handle {
            mw_resize(handle.fileDescriptor, cols, rows)
        }
    }

    func write(_ text: String) {
        guard let handle else { return }
        writer.async { try? handle.write(contentsOf: Data(text.utf8)) }
    }

    func start(cols: UInt16 = 80, rows: UInt16 = 24) {
        guard pid == 0 else { return }
        var fd: Int32 = -1
        let child = mw_shell(root.path, &fd, cols, rows)
        guard child > 0 else { state = .failed; return }
        pid = child
        state = .running
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        handle = file
        file.readabilityHandler = { [weak self] source in
            // A PTY stays open between keystrokes. Read only what is available.
            var bytes = [UInt8](repeating: 0, count: 16384)
            let count = Darwin.read(source.fileDescriptor, &bytes, bytes.count)
            if count < 0 && (errno == EINTR || errno == EAGAIN) { return }
            guard count > 0 else { source.readabilityHandler = nil; return }
            let payload = Data(bytes.prefix(count)).base64EncodedString()
            DispatchQueue.main.async { [weak self] in
                self?.view.evaluateJavaScript("window.output('\(payload)')", completionHandler: nil)
            }
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var result: Int32 = 0
            while waitpid(child, &result, 0) < 0 && errno == EINTR {}
            let exitCode = (result & 127) == 0 ? (result >> 8) & 255 : 128 + (result & 127)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pid == child else { return }
                self.pid = 0
                self.handle?.readabilityHandler = nil
                self.handle = nil
                self.state = .exited(exitCode)
            }
        }
    }

    func clear() { view.evaluateJavaScript("window.resetScreen()", completionHandler: nil) }
    func stop() {
        bridge.target = nil
        handle?.readabilityHandler = nil
        try? handle?.close()
        handle = nil
        if pid > 0 { kill(pid, SIGHUP) }
    }

    deinit {
        handle?.readabilityHandler = nil
        try? handle?.close()
    }
}

@MainActor
final class TerminalTabs: ObservableObject {
    let root: URL
    @Published var selected = 1
    @Published private(set) var sessions: [TerminalSession] = []
    private var serial = 0

    init(root: URL) { self.root = root; add() }
    func add() {
        serial += 1
        sessions.append(TerminalSession(root: root, number: serial))
        selected = serial
    }
    func close(_ session: TerminalSession) {
        guard let index = sessions.firstIndex(where: { $0 === session }) else { return }
        session.stop()
        sessions.remove(at: index)
        if selected == session.number, !sessions.isEmpty {
            selected = sessions[min(index, sessions.count - 1)].number
        }
    }
    func stop() { sessions.forEach { $0.stop() } }
}

struct TerminalPanel: View {
    @ObservedObject var tabs: TerminalTabs
    @Environment(\.inkPalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            if let session = tabs.sessions.first(where: { $0.number == tabs.selected }) {
                InspectorTerminal(session: session, tabs: tabs).id(session.number)
            } else {
                Button(action: tabs.add) {
                    Label(tr("新建终端"), systemImage: "plus")
                        .padding(.horizontal, 12).frame(height: 32)
                }.buttonStyle(.plain).foregroundStyle(palette.accent).glassToolbar()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

struct InspectorTerminal: View {
    @ObservedObject var session: TerminalSession
    @ObservedObject var tabs: TerminalTabs
    @State private var closing = false
    @Environment(\.inkPalette) private var palette
    var body: some View {
        InspectorWorkspace {
            HStack(spacing: 3) {
                InkChoice(title: tr("终端"), selection: $tabs.selected, options: tabs.sessions.map(\.number),
                          compact: true, symbol: "terminal", summary: "zsh · \(session.number)") { number in
                    "zsh · \(number)  " + (tabs.sessions.first { $0.number == number }?.status ?? "")
                }.fixedSize().help(tr("切换终端"))
                IconControl(symbol: "plus", title: tr("新建终端"), size: 28, action: tabs.add)
                Spacer(minLength: 0)
                if !session.status.isEmpty {
                    Text(session.status).font(.caption).lineLimit(1).help(session.status)
                    if session.state != .opening {
                        IconControl(symbol: "arrow.clockwise", title: tr("重启"), size: 28) { session.start() }
                            .foregroundStyle(palette.accent)
                    }
                } else {
                    IconControl(symbol: "stop.circle", title: tr("中断（Ctrl C）"), size: 28) { session.write("\u{03}") }
                    IconControl(symbol: "clear", title: tr("清屏"), size: 28, action: session.clear)
                }
                IconControl(symbol: "xmark", title: tr("关闭终端"), size: 28) {
                    if case .exited = session.state { tabs.close(session) } else { closing = true }
                }
                .inkConfirmation(tr("关闭终端"), isPresented: $closing, symbol: "terminal",
                                 confirm: tr("关闭终端"), destructive: true, message: tr("此终端内正在运行的命令可能会中断。")) {
                    tabs.close(session)
                }
            }
        } content: {
            WebSurface(view: session.view)
                .opacity(palette.terminalOpacity)
                .onChange(of: palette, initial: true) { session.updateTheme(palette) }
        }
    }
}
