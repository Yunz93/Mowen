import ChatCore
import SwiftUI
import WebKit

struct WebSurface: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

@MainActor
final class BrowserSession: NSObject, ObservableObject, WKNavigationDelegate {
    let view: WKWebView
    @Published var address = ""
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
        view.load(URLRequest(url: target))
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

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        failure = nil
        current = webView.url
        address = current?.absoluteString ?? ""
        back = webView.canGoBack
        forward = webView.canGoForward
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failure = tr("无法打开网页，请检查地址或服务状态。") }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }
}

struct InspectorBrowser: View {
    @ObservedObject var session: BrowserSession
    @Environment(\.inkPalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                IconControl(symbol: "chevron.left", title: tr("后退"), size: 26) { session.view.goBack() }
                    .disabled(!session.back)
                IconControl(symbol: "chevron.right", title: tr("前进"), size: 26) { session.view.goForward() }
                    .disabled(!session.forward)
                IconControl(symbol: "arrow.clockwise", title: tr("重新载入"), size: 26) {
                    if session.failure != nil { session.navigate() } else { session.view.reload() }
                }.disabled(session.current == nil)
                TextField(tr("输入网址或 localhost:端口"), text: $session.address)
                    .inkField().onSubmit(session.navigate)
                IconControl(symbol: "arrow.up.right.square", title: tr("用默认浏览器打开"), size: 28) {
                    if let url = session.current { NSWorkspace.shared.open(url) }
                }.disabled(session.current == nil)
            }.inspectorBar()
            if let failure = session.failure {
                Text(failure).font(.callout).foregroundStyle(.red).padding(10)
            }
            if session.current != nil {
                WebSurface(view: session.view)
            } else {
                ContentUnavailableView(tr("预览网页"), systemImage: "globe", description: Text(tr("输入网址，按回车打开。")))
                    .foregroundStyle(palette.muted)
            }
        }
    }
}
