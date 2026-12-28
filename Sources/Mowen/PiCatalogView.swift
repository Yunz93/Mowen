// SPDX-License-Identifier: MPL-2.0
import AppKit
import SwiftUI
import ChatCore

@MainActor
struct PiCatalogView: View {
    @Environment(\.inkPalette) private var palette
    let store: ChatStore
    let compact: Bool
    let welcome: Bool
    let resume: Bool
    let source: Service
    let showPi: () -> Void
    let finish: (Bool) -> Void
    @State private var choosingPath = true
    @State private var recommendedID = ""
    @State private var localDetected = false
    @State private var importingPi = false
    @State private var imported = PiSyncState()
    @State private var providers: [ConnectionProvider] = []
    @State private var provider = ""
    @State private var method = ConnectionMethod.apiKey
    private var endpoint: String { selected?.endpoint ?? "" }
    @State private var search = ""
    @State private var directory = ModelDirectory()
    @State private var catalogFailed = false
    @State private var revision = 0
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

    private var selected: ConnectionProvider? { providers.first { $0.id == provider } }
    private var access: VerifiedModels { VerifiedModels(store.installer) }
    private var compatible: Service { Service(endpoint: endpoint, model: directory.selected) }
    private var account: String { method == .compatible ? compatible.endpoint : "pi:" + provider }
    private var signed: Bool { method == .oauth && selected?.vendor?.signed == true }
    private var canLoad: Bool {
        if method == .oauth { return signed }
        return (method != .compatible || compatible.supportedProvider) &&
            (saved || !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    private var models: [PiCatalog.Entry] {
        directory.entries.filter { search.isEmpty || $0.id.localizedCaseInsensitiveContains(search)
            || $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 12) {
            PanelHeader(title: tr("连接模型"), symbol: "link", compact: compact) {
                if task != nil {
                    Button(tr("取消"), action: cancel).keyboardShortcut(.cancelAction)
                } else if welcome {
                    if !compact { LanguagePicker().fixedSize() }
                    Button(tr("稍后设置")) { finish(false) }.fixedSize().keyboardShortcut(.cancelAction)
                } else {
                    IconControl(symbol: "xmark", title: tr("关闭")) { finish(false) }.keyboardShortcut(.cancelAction)
                }
            }
            if welcome && compact && task == nil {
                HStack {
                    Text(tr("语言")).font(.callout).foregroundStyle(palette.muted)
                    Spacer()
                    LanguagePicker().fixedSize()
                }
            }
            if welcome && !choosingPath && login == nil {
                HStack {
                    Button(tr("返回")) {
                        invalidate()
                        provider = recommendedID
                        choosingPath = true
                    }.buttonStyle(.link).disabled(task != nil)
                    Spacer()
                    Text(directory.phase == .ready ? tr("2/2  选择并验证模型") : tr("1/2  授权服务商"))
                        .font(.callout).foregroundStyle(palette.muted)
                }
            }
            Group {
                if login != nil { loginForm }
                else if welcome, choosingPath, let selected {
                    ConnectionStart(recommended: selected, localDetected: localDetected, compact: compact,
                                    start: { beginConnection(selected) }, other: {
                        choosingPath = false
                        let item = providers.first { $0.id == "openai" && $0.methods.contains(.apiKey) }
                            ?? providers.first { $0.methods.contains(.apiKey) }
                        if let item { provider = item.id; choose(.apiKey) } else { select(selected.id) }
                    }, importPi: { importingPi = true })
                }
                else if let selected { connection(selected) }
                else if catalogFailed {
                    VStack {
                        Text(tr("无法读取内置 Pi 模型。"))
                        Button(tr("重试")) { revision += 1 }
                        Button(tr("Pi 引擎与扩展"), action: showPi).buttonStyle(.link)
                    }
                } else {
                    ProgressView(tr("正在读取内置模型…")).controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !status.isEmpty { Text(status).font(.callout).lineLimit(2).help(status) }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth,
               height: compact ? 356 : 480, alignment: .topLeading)
        .task { if welcome { localDetected = await Task.detached { LocalPi.standard.detected }.value } }
        .inkSheet(isPresented: $importingPi) {
            LocalPiView(store: store, compact: compact, close: { importingPi = false })
        }
        .onChange(of: importingPi) { if !importingPi { providers = []; provider = ""; revision += 1 } }
        .task(id: revision) { await reload() }
        .onDisappear { cancel(); directory.reset() }
        .inkConfirmation(tr("删除密钥"), isPresented: $removeKey, symbol: "key",
                         confirm: tr("删除密钥"), destructive: true, compact: compact,
                         detail: selected?.name, message: tr("移除后，使用此接口的所有模型都需要重新连接。")) {
            do {
                try Keychain.remove(account)
                invalidate()
                saved = false
                try access.forget(account: account, oauth: false)
                status = tr("密钥已删除。")
            } catch { status = tr("删除失败，请检查钥匙串。") }
        }
        .inkConfirmation(tr("退出 Pi 登录"), isPresented: $signingOut, symbol: "rectangle.portrait.and.arrow.right",
                         confirm: tr("退出账号"), destructive: true, compact: compact,
                         detail: selected?.name, message: tr("将退出此服务商的 Pi 账号。")) {
            task = Task {
                defer { task = nil }
                do {
                    try await store.installer.logout(provider)
                    store.setSignedIn(false, provider: provider)
                    refreshSession()
                    try access.forget(account: account, oauth: true)
                } catch { status = tr("退出失败，请重试。") }
            }
        }
    }

    private func connection(_ item: ConnectionProvider) -> some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 10) {
            HStack {
                Text(tr("服务商")).font(.inkTitle(13))
                Spacer(minLength: 6)
                InkChoice(title: tr("服务商"), selection: Binding(get: { provider }, set: { select($0) }),
                          options: providers.map(\.id), compact: compact) { id in
                    providers.first { $0.id == id }?.name ?? id
                }
                if welcome { IconControl(symbol: "puzzlepiece.extension", title: tr("Pi 引擎与扩展"), action: showPi) }
            }
            if item.methods.count > 1 {
                HStack {
                    if !compact {
                        Text(tr("连接方式")).font(.inkTitle(13))
                        Spacer()
                    }
                    InkChoice(title: tr("连接方式"), selection: Binding(get: { method }, set: { choose($0) }),
                              options: item.methods, segmented: true, compact: compact) { $0.title }
                }.frame(maxWidth: .infinity)
            }
            if method == .oauth, let vendor = item.vendor, !signed {
                OAuthPrompt(vendor: vendor, compact: compact) { signIn(vendor.id) }.disabled(store.busy)
            } else {
                credentials(item)
                InkRule()
                if directory.phase == .ready { modelList }
                else { DirectoryStatus(phase: directory.phase) }
                InkRule()
                HStack {
                    Text(tr("验证会发送简短请求，可能计费。"))
                        .font(.caption).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(resume ? tr("验证并发送") : tr("验证并使用")) { connect(item) }
                        .buttonStyle(.borderedProminent)
                        .disabled(directory.selection == nil || store.running(store.library.selected))
                }
            }
        }.disabled(task != nil)
    }

    @ViewBuilder
    private func credentials(_ item: ConnectionProvider) -> some View {
        if signed {
            HStack {
                Label(tr("已登录"), systemImage: "checkmark.circle").foregroundStyle(palette.muted)
                Button(tr("重新登录")) { signIn(item.id) }.buttonStyle(.link).disabled(store.busy)
                Button(tr("退出账号")) { signingOut = true }.buttonStyle(.link).disabled(store.busy)
                Spacer()
                refresh
            }
        } else {
            HStack(spacing: 6) {
                SecureField(saved ? tr("留空使用已保存的密钥") : tr("API 密钥"),
                            text: Binding(get: { key }, set: { value in
                                directory.reset()
                                key = value
                                status = ""
                            }))
                    .labelsHidden().inkField().onSubmit(loadModels)
                if saved {
                    IconControl(symbol: "trash", title: tr("删除密钥")) { removeKey = true }
                } else if let url = item.preset?.keyPage, method != .compatible || account == item.endpoint {
                    Link(destination: url) { Image(systemName: "key") }.help(tr("获取密钥 ↗"))
                }
                refresh.disabled(!canLoad)
            }
        }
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
                                Text(verbatim: item.id).lineLimit(1).truncationMode(.middle).fontWeight(.medium).help(item.id)
                                Spacer()
                                Text(item.images ? tr("图文") : tr("文本"))
                                    .font(.caption).foregroundStyle(palette.muted).fixedSize()
                                ChoiceMark().opacity(directory.selected == item.id ? 1 : 0)
                            }.padding(7).contentShape(Rectangle())
                                .navigationHighlight(selected: directory.selected == item.id)
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(directory.selected == item.id ? .isSelected : [])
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
        key = ""
        saved = false
    }

    private func beginConnection(_ item: ConnectionProvider) {
        choosingPath = false
        if imported.preferredID != item.id, item.methods.contains(.oauth),
           item.vendor?.signed == true || !access.allows(source) {
            choose(.oauth)
        } else {
            select(item.id)
        }
    }

    private func select(_ id: String) {
        guard let item = providers.first(where: { $0.id == id }) else { return }
        provider = id
        if imported.preferredID == id, let pref = imported.preference {
            if imported.endpoints[pref.provider] != nil && item.methods.contains(.compatible) { choose(.compatible); return }
            if item.vendor?.signed == true { choose(.oauth); return }
            if item.vendor?.apiKey == true && Keychain.contains("pi:" + id) { choose(.apiKey); return }
        }
        choose(item.preferred(for: source, hasKey: item.vendor?.apiKey == true && Keychain.contains("pi:" + id)))
    }

    private func choose(_ value: ConnectionMethod) {
        invalidate()
        method = value
        saved = method != .oauth && Keychain.contains(account)
        if canLoad { loadModels() }
    }

    private func loadModels() {
        guard canLoad else { return }
        let service = source
        let suggested = imported.preferredID == provider ? imported.preference?.model : nil
        let keepCurrent = service.account == account && !welcome && access.allows(service)
        let preferred = directory.selection?.id ?? (keepCurrent ? service.model : suggested ?? "")
        search = ""
        status = ""
        directory.request(store.installer, account: account, provider: method == .compatible ? "" : provider,
                          oauth: signed, input: key, preferred: preferred)
    }

    private func refreshSession() {
        invalidate()
        providers = []
        revision += 1
    }

    private func reload() async {
        catalogFailed = false
        do {
            let catalog = try await store.installer.catalog()
            try Task.checkCancellation()
            for item in catalog.providers where item.oauth { store.setSignedIn(item.signed, provider: item.id) }
            let current = source
            var checked = Set<String>()
            let legacy = ModelProviders.deepSeekEndpoints.map { Service(endpoint: $0, model: "") }
            let saved = ([current] + store.library.services + legacy).filter {
                guard $0.supportedProvider, $0.catalog == nil, checked.insert($0.endpoint).inserted else { return false }
                return Keychain.contains($0.endpoint)
            }
            imported = (try? PiSyncState.read(store.installer)) ?? PiSyncState()
            providers = ConnectionProvider.list(catalog, saved: saved + Array(imported.endpoints.values))
            guard !providers.isEmpty else { catalogFailed = true; return }
            if revision > 0, (!welcome || !choosingPath), selected?.methods.contains(.oauth) == true {
                choose(.oauth)
            } else {
                let hasSavedKey = !current.oauth && current.supportedProvider &&
                    (Keychain.contains(current.account) || saved.contains { $0.providerID == current.providerID }
                        || Keychain.contains("pi:" + current.providerID))
                let onboarding = !hasSavedKey && (welcome || !access.allows(current))
                let id = ConnectionProvider.suggested(providers, current: current.providerID,
                                                      imported: imported.preferredID, onboarding: onboarding)
                recommendedID = id
                provider = id
                if !welcome || !choosingPath { select(id) }
            }
        } catch { if !Task.isCancelled { catalogFailed = true } }
    }

    private func connect(_ item: ConnectionProvider) {
        guard task == nil, !store.running(store.library.selected), let entry = directory.selection else { return }
        let service: Service
        let name: String
        if method == .compatible {
            service = compatible
            guard service.supportedProvider else { return }
            name = service.compatibleName
        } else if let vendor = item.vendor {
            service = Service(vendor: vendor, entry: entry, oauth: signed)
            name = item.name
        } else { return }
        let input = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let chat = store.library.selected
        status = tr("正在验证…")
        task = Task {
            defer { task = nil }
            do {
                let token = try service.oauth ? "oauth" : (input.isEmpty ? Keychain.read(service.account) : input)
                guard !token.isEmpty, let binding = try access.fingerprint(service, key: token) else {
                    status = service.oauth ? tr("请重新登录 Pi 模型服务。") : tr("请填写密钥或登录。")
                    return
                }
                do {
                    try await store.verify(service, key: token)
                } catch let error as SetupError {
                    if !Task.isCancelled, (try? access.fingerprint(service)) == binding {
                        access.handleDenial(error.key, for: service)
                    }
                    throw error
                }
                try Task.checkCancellation()
                guard store.library.selected == chat, !store.running(chat) else {
                    status = tr("模型设置未保存，请重试。")
                    return
                }
                try access.record(service, name: name, verifiedWith: binding, newKey: input)
                saved = !service.oauth
                guard store.configure(service) else {
                    status = (store.commandError ?? store.storageError).map { tr($0) } ?? tr("保存模型失败。")
                    return
                }
                if imported.preferredID == service.providerID, imported.preference?.model == service.model,
                   let level = imported.preference?.thinking, service.levels.contains(level) {
                    store.think(level)
                }
                key = ""
                finish(true)
            } catch is CancellationError {
                status = tr("连接验证已取消。")
            } catch {
                status = (error as? SetupError)?.errorDescription ?? tr("连接验证异常，请重试。")
            }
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
                try Task.checkCancellation()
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
                        refreshSession()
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

private struct OAuthPrompt: View {
    @Environment(\.inkPalette) private var palette
    let vendor: PiCatalog.Vendor
    let compact: Bool
    let signIn: () -> Void

    var body: some View {
        VStack(spacing: compact ? 10 : 14) {
            Image(systemName: "person.crop.circle.badge.checkmark")
                .font(.system(size: compact ? 26 : 34)).foregroundStyle(palette.accent)
            Button(tr("登录 %@", vendor.name), action: signIn)
                .buttonStyle(.borderedProminent).controlSize(compact ? .regular : .large)
            Text(tr("登录后选择模型并验证。"))
            Text(tr("由 Pi 在本机保存登录凭据")).font(.caption).foregroundStyle(palette.muted)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
