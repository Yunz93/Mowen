import AppKit
import SwiftUI
import ChatCore

@MainActor
struct PiCatalogView: View {
    @Environment(\.inkPalette) private var palette
    let store: ChatStore
    let compact: Bool
    let back: () -> Void
    let finish: (Bool) -> Void
    var resume = false
    @State private var providers: [PiCatalog.Vendor] = []
    @State private var provider = "openai"
    @State private var search = ""
    @State private var directory = ModelDirectory()
    @State private var catalogFailed = false
    @State private var key = ""
    @State private var status = ""
    @State private var task: Task<Void, Never>?
    @State private var login: Process?
    @State private var pipe: Pipe?
    @State private var link: URL?
    @State private var code = ""
    @State private var prompt: LoginEvent?
    @State private var answer = ""
    @State private var signingOut = false
    @State private var removeKey = false
    @State private var saved = false

    struct LoginEvent: Decodable {
        let url, code, prompt, error: String?
        let choices: [String]?
        let done: Bool?

        var link: URL? {
            guard let url, let link = URL(string: url), link.scheme == "https", link.host != nil else { return nil }
            return link
        }

        func browserLogin(for provider: String) -> URL? {
            guard provider == "openai" || provider == "openai-codex",
                  code == nil, let link, link.host == "auth.openai.com",
                  link.user == nil, link.password == nil, link.port == nil || link.port == 443 else { return nil }
            return link
        }
    }

    private var vendor: PiCatalog.Vendor? { providers.first { $0.id == provider } }
    private var models: [PiCatalog.Entry] {
        directory.entries.filter { search.isEmpty || $0.id.localizedCaseInsensitiveContains(search)
            || $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            PanelHeader(title: tr("Pi 模型目录"), symbol: "square.grid.2x2", compact: compact) {
                if task != nil {
                    Button(tr("取消"), action: cancel).keyboardShortcut(.cancelAction)
                } else {
                    Button(tr("返回"), action: back)
                    IconControl(symbol: "xmark", title: tr("关闭")) { finish(false) }
                        .keyboardShortcut(.cancelAction)
                }
            }
            Group {
                if login != nil { loginForm }
                else if let vendor {
                    VStack(alignment: .leading, spacing: compact ? 7 : 10) {
                        Picker(tr("服务商"), selection: Binding(get: { provider }, set: { select($0) })) {
                            ForEach(providers) { Text($0.name).tag($0.id) }
                        }.disabled(task != nil)
                        credentials(vendor)
                        InkRule()
                        if directory.phase == .ready { modelList }
                        else { DirectoryStatus(phase: directory.phase) }
                        InkRule()
                        HStack {
                            Text(tr("验证会向所选服务发送简短请求，可能计费。"))
                                .font(.caption).foregroundStyle(palette.muted)
                            Spacer()
                            Button(resume ? tr("验证并发送") : tr("验证并使用")) { connect(vendor) }.buttonStyle(.borderedProminent)
                                .disabled(directory.selection == nil || task != nil || store.running(store.library.selected))
                        }
                    }
                } else if catalogFailed {
                    VStack {
                        Text(tr("无法读取内置 Pi 模型。"))
                        Button(tr("重试")) { Task { await reload() } }
                    }
                } else {
                    ProgressView(tr("正在读取内置模型…")).controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !status.isEmpty { Text(status).font(.callout).lineLimit(2) }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth,
               height: compact ? 356 : 480, alignment: .topLeading)
        .background(palette.canvas)
        .task {
            provider = store.library.current.service.catalog?.provider ?? "openai"
            await reload()
        }
        .onDisappear { cancel(); directory.reset() }
        .inkConfirmation(tr("删除密钥"), isPresented: $removeKey, symbol: "key",
                         confirm: tr("删除密钥"), destructive: true, compact: compact,
                         detail: vendor?.name, message: tr("将删除此服务商保存在本机钥匙串中的密钥。")) {
            do {
                try Keychain.remove("pi:" + provider)
                invalidate(); key = ""; saved = false; status = tr("密钥已删除。")
            } catch { status = tr("删除失败，请检查钥匙串。") }
        }
        .inkConfirmation(tr("退出 Pi 登录"), isPresented: $signingOut, symbol: "rectangle.portrait.and.arrow.right",
                         confirm: tr("退出账号"), destructive: true, compact: compact,
                         detail: vendor?.name, message: tr("将退出此服务商的 Pi 账号。")) {
            task = Task {
                defer { task = nil }
                do {
                    try await store.installer.logout(provider)
                    store.setSignedIn(false, provider: provider)
                    invalidate()
                    providers = []
                    await reload()
                }
                catch { status = tr("退出失败，请重试。") }
            }
        }
    }

    private func credentials(_ vendor: PiCatalog.Vendor) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if vendor.oauth {
                HStack {
                    Button(vendor.signed ? tr("退出账号") : tr("浏览器登录")) {
                        if vendor.signed { signingOut = true } else { signIn(vendor.id) }
                    }.disabled(store.busy)
                    Text(vendor.signed ? tr("已登录") : tr("由 Pi 在本机保存登录凭据"))
                        .font(.caption).foregroundStyle(palette.muted)
                    if vendor.signed { Spacer(); refresh }
                }
            }
            if vendor.apiKey && !vendor.signed {
                HStack {
                    SecureField(saved ? tr("留空使用此服务商已保存的密钥") : tr("API 密钥"),
                                text: Binding(get: { key }, set: { key = $0; invalidate() }))
                        .labelsHidden().inkField().onSubmit(loadModels)
                    if saved { Button(tr("删除密钥")) { removeKey = true } }
                    refresh.disabled(!saved && key.isEmpty)
                }
            }
        }.disabled(task != nil)
    }

    private var refresh: some View {
        Button(directory.phase == .waiting ? tr("加载模型") : tr("刷新"), action: loadModels)
            .disabled(directory.phase == .loading)
    }

    private var modelList: some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
                TextField(tr("搜索模型"), text: $search).textFieldStyle(.plain)
            }.inkField()
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(models) { item in
                        Button { directory.selected = item.id } label: {
                            HStack {
                                Text(verbatim: item.id).lineLimit(1).fontWeight(.medium).help(item.id)
                                Spacer()
                                Text(item.images ? tr("图文") : tr("文本"))
                                    .font(.caption).foregroundStyle(palette.muted).lineLimit(1)
                                Image(systemName: "checkmark").foregroundStyle(palette.accent)
                                    .opacity(directory.selected == item.id ? 1 : 0)
                            }.padding(7).contentShape(Rectangle())
                                .inkRow(selected: directory.selected == item.id)
                        }.buttonStyle(.plain)
                    }
                }
            }.id(search)
            .overlay { if models.isEmpty { Text(tr("没有匹配的模型")).foregroundStyle(palette.muted) } }
        }
        .disabled(task != nil)
        .onChange(of: search) {
            if !models.contains(where: { $0.id == directory.selected }) { directory.selected = "" }
        }
    }

    private func invalidate() {
        directory.reset()
        search = ""
        status = ""
    }

    private func select(_ id: String) {
        invalidate()
        provider = id
        key = ""
        guard let vendor else { return }
        saved = !vendor.signed && vendor.apiKey && Keychain.contains("pi:" + id)
        if vendor.signed || saved { loadModels() }
    }

    private func loadModels() {
        guard let vendor, vendor.signed || saved || !key.isEmpty else { return }
        let service = store.library.current.service
        let preferred = directory.selection?.id ?? (service.catalog?.provider == provider ? service.model : "")
        search = ""
        status = ""
        directory.request(store.installer, account: "pi:" + provider, provider: provider, oauth: vendor.signed,
                          input: key, preferred: preferred)
    }

    private func reload() async {
        catalogFailed = false
        do {
            let list = try await store.installer.catalog().providers.sorted { $0.name < $1.name }
            try Task.checkCancellation()
            for item in list where item.oauth { store.setSignedIn(item.signed, provider: item.id) }
            providers = list
            guard let first = list.first else { catalogFailed = true; return }
            select(vendor == nil ? first.id : provider)
        } catch { if !Task.isCancelled { catalogFailed = true } }
    }

    private func connect(_ vendor: PiCatalog.Vendor) {
        guard task == nil, !store.running(store.library.selected), let entry = directory.selection else { return }
        let service = Service(vendor: vendor, entry: entry, oauth: vendor.signed)
        let input = key.trimmingCharacters(in: .whitespacesAndNewlines)
        status = tr("正在验证…")
        task = Task {
            defer { task = nil }
            do {
                let token = try service.oauth ? "oauth" : (input.isEmpty ? Keychain.read(service.account) : input)
                guard !token.isEmpty else { status = tr("请填写密钥或登录。"); return }
                try await store.verify(service, key: token)
                try Task.checkCancellation()
                if !service.oauth && !input.isEmpty { try Keychain.save(token, for: service.account) }
                guard store.configure(service) else {
                    status = (store.commandError ?? store.storageError).map { tr($0) } ?? tr("保存模型失败。")
                    return
                }
                key = ""
                finish(true)
            } catch { status = (error as? SetupError)?.errorDescription ?? tr("验证已取消或连接失败。") }
        }
    }

    private var loginForm: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let link { Link(tr("在浏览器中继续登录 ↗"), destination: link) }
                if !code.isEmpty { Text(tr("设备码 ") + code).textSelection(.enabled) }
                if let prompt {
                    Text(verbatim: prompt.prompt ?? "")
                    if let choices = prompt.choices {
                        ForEach(choices.indices, id: \.self) { i in
                            Button(choices[i]) { respond(["index":i]) }
                        }
                    } else {
                        SecureField(tr("粘贴服务商返回的内容"), text: $answer)
                            .onSubmit { if !answer.isEmpty { respond(["text":answer]) } }
                        Button(tr("提交")) { respond(["text":answer]) }.disabled(answer.isEmpty)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func respond(_ value: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: value) else { return }
        data.append(10)
        try? pipe?.fileHandleForWriting.write(contentsOf: data)
        answer = ""
        prompt = nil
    }

    private func cancel() {
        task?.cancel()
        if login?.isRunning == true { login?.terminate() }
    }

    private func signIn(_ id: String) {
        status = tr("正在等待服务商授权…")
        task = Task {
            defer {
                task = nil; login = nil; pipe = nil; prompt = nil
                link = nil; code = ""; answer = ""
            }
            do {
                let p = try store.installer.process("login", id)
                let input = Pipe(), output = Pipe()
                p.standardInput = input
                p.standardOutput = output
                try p.run()
                login = p
                pipe = input
                for try await line in output.fileHandleForReading.bytes.lines {
                    try Task.checkCancellation()
                    let event = try JSONDecoder().decode(LoginEvent.self, from: Data(line.utf8))
                    if let error = event.error {
                        switch error {
                        case "callback_busy": status = tr("登录端口 1455 正被占用。请结束其他登录后重试。")
                        case "callback_invalid": status = tr("授权回调无效。请重新登录并粘贴本次完整回调地址。")
                        case "token_exchange": status = tr("未能完成授权。请检查与服务商的网络连接后重新登录。")
                        default: status = tr("登录失败，请重试。")
                        }
                        return
                    }
                    if event.done == true {
                        store.setSignedIn(true, provider: id)
                        invalidate()
                        providers = []
                        login = nil
                        await reload()
                        return
                    }
                    if let url = event.link {
                        link = url
                        code = event.code ?? ""
                        if let loginURL = event.browserLogin(for: id), !NSWorkspace.shared.open(loginURL) {
                            status = tr("未能打开默认浏览器，请点击登录链接继续。")
                        }
                    }
                    if event.prompt != nil { prompt = event }
                }
            } catch { if login?.isRunning == true { login?.terminate() } }
            status = Task.isCancelled ? tr("登录已取消。") : tr("登录失败，请重试。")
        }
    }
}
