// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI
import WebKit

struct WebSurface: NSViewRepresentable {
    @Environment(\.inkPalette) private var palette
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ nsView: WKWebView, context: Context) {
        let name: NSAppearance.Name = palette.dark ? .darkAqua : .aqua
        if nsView.appearance?.name != name { nsView.appearance = NSAppearance(named: name) }
    }
}

@MainActor
final class BrowserSession: NSObject, ObservableObject, WKNavigationDelegate {
    let view: WKWebView
    @Published private(set) var address = ""
    @Published private(set) var loading = false
    @Published private(set) var hasPage = false
    private var editing = false
    private var active: WKNavigation?

    func edit(_ text: String) {
        address = text
        editing = true
        failure = nil
    }

    func revert() {
        editing = false
        address = current?.absoluteString ?? ""
        failure = nil
    }
    @Published var failure: String?
    @Published var current: URL?
    @Published var back = false
    @Published var forward = false

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        view = WKWebView(frame: .zero, configuration: config)
        super.init()
        view.navigationDelegate = self
        view.allowsBackForwardNavigationGestures = true
    }

    func navigate() {
        guard let target = WorkspaceFiles.browserURL(address) else {
            failure = tr("请输入有效的 HTTP 或 HTTPS 地址。")
            return
        }
        failure = nil
        current = target
        revert()
        active = view.load(URLRequest(url: target))
        loading = active != nil
    }

    func stop() {
        view.stopLoading()
        loading = false
        active = nil
        current = view.url
        if !editing { revert() }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        active = navigation
        loading = true
        failure = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, ["http", "https"].contains(url.scheme?.lowercased()),
              url.user == nil, url.password == nil else { decisionHandler(.cancel); return }
        if action.targetFrame == nil {
            decisionHandler(.cancel)
            webView.load(action.request)
        } else { decisionHandler(.allow) }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if active === navigation { hasPage = true }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard active === navigation else { return }
        active = nil
        loading = false
        current = webView.url
        if !editing { revert() }
        back = webView.canGoBack
        forward = webView.canGoForward
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard active === navigation else { return }
        active = nil
        loading = false
        if !editing, (error as NSError).code != NSURLErrorCancelled { failure = tr("无法打开网页，请检查地址或服务状态。") }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }
}

struct InspectorBrowser: View {
    @ObservedObject var session: BrowserSession
    @Environment(\.inkPalette) private var palette

    @FocusState private var editingAddress: Bool

    var body: some View {
        InspectorWorkspace {
            HStack(spacing: 2) {
                IconControl(symbol: "chevron.left", title: tr("后退"), size: 26) { session.view.goBack() }
                    .disabled(!session.back)
                IconControl(symbol: "chevron.right", title: tr("前进"), size: 26) { session.view.goForward() }
                    .disabled(!session.forward)
                if session.loading {
                    IconControl(symbol: "xmark", title: tr("停止加载"), size: 26, action: session.stop)
                } else {
                    IconControl(symbol: "arrow.clockwise", title: tr("重新载入"), size: 26) {
                        if session.failure != nil { session.navigate() } else { session.view.reload() }
                    }.disabled(session.current == nil)
                }
                addressField
                IconControl(symbol: "arrow.up.right.square", title: tr("用默认浏览器打开"), size: 28) {
                    if let url = session.current { NSWorkspace.shared.open(url) }
                }.disabled(session.current == nil)
            }
        } content: {
            VStack(spacing: 0) {
                if let failure = session.failure {
                    Label(failure, systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(palette.warning)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(palette.warning.opacity(0.08))
                }
                ZStack {
                    if session.current != nil {
                        WebSurface(view: session.view)
                            .onChange(of: palette, initial: true) {
                                session.view.underPageBackgroundColor = NSColor(palette.canvas)
                            }
                            .opacity(session.hasPage ? 1 : 0)
                            .allowsHitTesting(session.hasPage)
                    }
                    if !session.hasPage {
                        if session.loading {
                            ProgressView().controlSize(.small)
                        } else {
                            Button { editingAddress = true } label: {
                                VStack(spacing: 7) {
                                    Image(systemName: "globe").font(.system(size: 24, weight: .medium))
                                        .foregroundStyle(palette.accent)
                                        .frame(width: 48, height: 48)
                                        .background(palette.accent.opacity(0.1), in: Circle())
                                        .padding(.bottom, 4)
                                    Text(tr("预览网页")).font(.inkTitle(15)).foregroundStyle(palette.ink)
                                    Text(tr("输入网址，按回车打开。")).font(.callout).foregroundStyle(palette.muted)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(palette.canvas.opacity(palette.glass ? 0.81 : 1))
        }
    }

    private var addressField: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return TextField(tr("输入网址或 localhost:端口"),
                         text: Binding(get: { session.address }, set: { session.edit($0) }))
            .textFieldStyle(.plain).font(.callout).foregroundStyle(palette.ink)
            .focused($editingAddress)
            .onSubmit(session.navigate).onExitCommand(perform: session.revert)
            .padding(.horizontal, 10).frame(height: 28)
            .background(palette.canvas.opacity(palette.glass ? 0.62 : 1), in: shape)
            .overlay(shape.strokeBorder(editingAddress ? palette.accent.opacity(0.7) : palette.ink.opacity(0.09)))
            .padding(.horizontal, 2)
    }
}
