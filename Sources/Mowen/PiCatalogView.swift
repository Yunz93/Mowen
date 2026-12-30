// SPDX-License-Identifier: MPL-2.0
import AppKit
import SwiftUI
import ChatCore

@MainActor
struct PiCatalogView: View {
    @Environment(\.inkPalette) private var palette
    @Environment(\.openURL) private var openURL
    let store: ChatStore
    let compact: Bool
    let welcome: Bool
    let resume: Bool
    let source: Service
    let showPi: () -> Void
    var advanced: (() -> Void)? = nil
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
    enum DeviceRetry { case switchMethod, renew }
    @State private var deviceRetry: DeviceRetry?
    @State private var pipe: Pipe?
    @State private var link: URL?
    @State private var code = ""
    @State private var prompt: LoginEvent?
    @State private var answer = ""
    @State private var signingOut = false
    @State private var removeKey = false
    @State private var saved = false
    @State private var storage: KeyStorage = .keychain
    @State private var storageCheck: UUID?
    @State private var storagePrompt: KeyStoragePrompt?
    @State private var resumeUnlocked = false

    struct LoginEvent: Decodable {
        let url, code, prompt, error: String?
        let choices: [String]?
        let methods: [String]?
        let done: Bool?

        var deviceIndex: Int? {
            guard let methods, methods.count == choices?.count else { return nil }
            return methods.firstIndex(of: "device_code")
        }

        func deviceRetry(provider: String, usedDevice: Bool) -> DeviceRetry? {
            guard provider == "openai-codex" else { return nil }
            if usedDevice {
                return ["device_expired", "code_expired", "token_timeout"].contains(error ?? "") ? .renew : nil
            }
            return error == "token_403" || error == "token_web_403" ? .switchMethod : nil
        }

        func choiceLabel(_ index: Int) -> String {
            if let methods, methods.indices.contains(index) {
                if methods[index] == "browser" { return tr("浏览器登录") }
                if methods[index] == "device_code" { return tr("设备码登录") }
            }
            return choices?[index] ?? ""
        }

        var failureMessage: String? {
            guard let error else { return nil }
            switch error {
            case "callback_busy": return tr("登录端口 1455 正被占用。请结束其他登录后重试。")
            case "callback_invalid": return tr("授权回调无效。请重新登录并粘贴本次完整回调地址。")
            case "code_expired": return tr("授权码已失效，请重新登录并使用新打开的页面。")
            case "token_400": return tr("授权请求无效（400），请重新登录。")
            case "token_401": return tr("服务商拒绝授权（401），请检查账号后重新登录。")
            case "token_403": return tr("换取登录令牌时收到 403，未能确定拒绝原因。")
            case "token_web_403": return tr("换取令牌时返回了拦截网页（403）。请检查网络或系统代理。")
            case "token_region_403": return tr("OpenAI 不支持当前请求所在的国家或地区（403）。")
            case "token_denied_403": return tr("OpenAI 拒绝了授权（403）。请确认账号有权使用该服务。")
            case "token_workspace_403": return tr("工作区或组织已停用（403）。请联系管理员。")
            case "device_unavailable": return tr("设备码登录不可用。请检查 ChatGPT 安全设置或工作区权限。")
            case "device_expired": return tr("设备码已过期，请获取新码后再登录。")
            case "token_407": return tr("代理要求认证（407），请检查系统代理设置。")
            case "token_429": return tr("登录请求过多（429），请稍后重试。")
            case "token_server": return tr("授权服务暂时异常（5xx），请稍后重试。")
            case "token_invalid": return tr("授权响应缺少账号或令牌信息，请重新登录。")
            case "token_tls": return tr("授权服务的证书验证失败，请检查系统时间和证书信任设置。")
            case "token_dns": return tr("无法解析授权服务的域名，请检查 DNS 设置。")
            case "token_timeout": return tr("授权服务连接超时，请检查网络和代理设置。")
            case "token_proxy": return tr("无法通过系统代理连接授权服务，请检查代理后重新登录。")
            case "token_network": return tr("无法连接授权服务，请检查网络和系统代理设置。")
            case "token_exchange": return tr("凭据交换失败，请重新登录。")
            case "login_storage": return tr("无法保存登录凭据，请检查目录权限和磁盘空间。")
            case "login_sync": return tr("已保存登录凭据，请重新打开「连接模型」刷新。")
            default: return tr("登录失败，请重试。")
            }
        }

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
    private var codexLogin: Bool { provider == "openai-codex" && (login != nil || deviceRetry == .renew) }
    private var access: VerifiedModels { VerifiedModels(store, storage: storage) }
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
                if task != nil || deviceRetry == .renew {
                    Button(tr("取消"), action: cancel).keyboardShortcut(.cancelAction)
                } else if welcome {
                    if !compact { LanguagePicker().fixedSize() }
                    Button(tr("稍后设置")) { finish(false) }.fixedSize().keyboardShortcut(.cancelAction)
                } else {
                    IconControl(symbol: "xmark", title: tr("关闭")) { finish(false) }.keyboardShortcut(.cancelAction)
                }
            }
            if let advanced, login == nil && !codexLogin && task == nil {
                Button(tr("高级连接"), action: advanced).buttonStyle(.link)
            }
            if welcome && compact && task == nil && !codexLogin {
                HStack {
                    Text(tr("语言")).font(.callout).foregroundStyle(palette.muted)
                    Spacer()
                    LanguagePicker().fixedSize()
                }
            }
            if welcome && !choosingPath && login == nil && !codexLogin {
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
                if codexLogin { codexForm }
                else if login != nil { loginForm }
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
            if !status.isEmpty && !codexLogin { Text(status).font(.callout).lineLimit(3).help(status) }
            if deviceRetry == .switchMethod && provider == "openai-codex" && method == .oauth {
                Button(tr("改用设备码登录")) { signIn(provider, retryWithDevice: true) }
                    .buttonStyle(.link).disabled(store.busy || task != nil)
            }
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
        .task(id: storageCheck) { [storageCheck] in
            guard let request = storageCheck else { return }
            do {
                try await Task.detached { try Keychain.requireDefault() }.value
            } catch {
                guard !Task.isCancelled, self.storageCheck == request,
                      storagePrompt == nil, task == nil else { return }
                showFailure(error)
            }
        }
        .onDisappear { cancel(); directory.reset() }
        .inkSheet(item: $storagePrompt, onDismiss: {
            if resumeUnlocked {
                resumeUnlocked = false
                finish(true)
            }
        }) { prompt in
            let canResume = resume && source == store.library.current.service && account == source.account
                && !source.oauth && key.isEmpty && store.vault.contains(account)
            KeyStorageDialog(vault: store.vault, compact: compact, prompt: prompt, account: account,
                             resume: canResume) { choice in
                if canResume, choice == .encrypted, VerifiedModels(store).allows(source) {
                    resumeUnlocked = true
                } else {
                    selectStorage(choice)
                }
            }
        }
        .inkConfirmation(tr("删除密钥"), isPresented: $removeKey, symbol: "key",
                         confirm: tr("删除密钥"), destructive: true, compact: compact,
                         detail: selected?.name, message: tr("移除后，使用此接口的所有模型都需要重新连接。")) {
            do {
                try store.vault.replace(account, with: "", in: storage, replacing: true)
                invalidate()
                saved = false
                try access.forget(account: account, oauth: false)
                status = tr("密钥已删除。")
            } catch { status = (error as? SetupError)?.errorDescription ?? tr("删除失败，请检查钥匙串。") }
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
                    Text(directory.pendingSave == nil ? tr("验证会发送简短请求，可能计费。") : tr("模型已验证，重试不再验证。"))
                        .font(.caption).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(directory.pendingSave == nil ? (resume ? tr("验证并发送") : tr("验证并使用"))
                           : (resume ? tr("保存并发送") : tr("重新保存"))) { connect(item) }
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
            Button {
                storagePrompt = KeyStoragePrompt(initial: storage)
            } label: {
                HStack(spacing: 5) {
                    Text(tr("密钥存储")).foregroundStyle(palette.muted)
                    Spacer()
                    Label(storage.title, systemImage: storage == .session ? "clock" : "lock")
                    ChoiceChevron()
                }.font(.callout).contentShape(Rectangle())
            }.buttonStyle(.plain)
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
        storageCheck = nil
        directory.reset()
        deviceRetry = nil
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
        if resume, source.providerID == id, !source.oauth {
            if source.catalog == nil, item.endpoint == source.endpoint { choose(.compatible); return }
            if item.methods.contains(.apiKey) { choose(.apiKey); return }
        }
        if imported.preferredID == id, let pref = imported.preference {
            if imported.endpoints[pref.provider] != nil && item.methods.contains(.compatible) { choose(.compatible); return }
            if item.vendor?.signed == true { choose(.oauth); return }
            if item.vendor?.apiKey == true && store.vault.hasKey("pi:" + id) { choose(.apiKey); return }
        }
        choose(item.preferred(for: source, hasKey: item.vendor?.apiKey == true && store.vault.hasKey("pi:" + id)))
    }

    private func choose(_ value: ConnectionMethod) {
        invalidate()
        method = value
        if method == .oauth {
            if canLoad { loadModels() }
        } else {
            selectStorage(store.vault.storage(for: account))
        }
    }

    private func selectStorage(_ choice: KeyStorage) {
        storageCheck = nil
        storage = choice
        status = ""
        saved = false
        if choice == .encrypted && !store.vault.unlocked {
            storagePrompt = KeyStoragePrompt(initial: .encrypted)
            return
        }
        do {
            saved = try choice == .keychain ? Keychain.check(account) : store.vault.hasKey(account, in: choice)
            if choice == .keychain && !saved { storageCheck = UUID() }
            // Preserve the typed key, model list and pending verification when switching destinations.
            guard key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            directory.reset()
            if saved { loadModels() }
        } catch { showFailure(error) }
    }

    private func showFailure(_ error: Error) {
        status = (error as? SetupError)?.errorDescription ?? tr("连接验证异常，请重试。")
        if (error as? SetupError)?.keychainStatus != nil {
            storagePrompt = KeyStoragePrompt(initial: .session, failure: status)
        }
    }

    private func loadModels() {
        if method != .oauth && storage == .encrypted && !store.vault.unlocked {
            storagePrompt = KeyStoragePrompt(initial: .encrypted)
            return
        }
        guard canLoad else { return }
        let service = source
        let suggested = imported.preferredID == provider ? imported.preference?.model : nil
        let keepCurrent = service.account == account && !welcome && access.allows(service)
        let preferred = directory.selection?.id ?? (keepCurrent ? service.model : suggested ?? "")
        search = ""
        status = ""
        do {
            try directory.request(store, storage: storage, account: account, provider: method == .compatible ? "" : provider,
                                  oauth: signed, input: key, preferred: preferred)
        } catch { showFailure(error) }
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
                return store.vault.hasKey($0.endpoint)
            }
            imported = (try? PiSyncState.read(store.installer)) ?? PiSyncState()
            providers = ConnectionProvider.list(catalog, saved: saved + Array(imported.endpoints.values))
            guard !providers.isEmpty else { catalogFailed = true; return }
            if revision > 0, (!welcome || !choosingPath), selected?.methods.contains(.oauth) == true {
                choose(.oauth)
            } else {
                let hasSavedKey = !current.oauth && current.supportedProvider &&
                    (store.vault.hasKey(current.account) || saved.contains { $0.providerID == current.providerID }
                        || store.vault.hasKey("pi:" + current.providerID))
                let onboarding = !hasSavedKey && !resume && (welcome || !VerifiedModels(store).allows(current))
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
        status = directory.pendingSave == nil ? tr("正在验证…") : tr("正在保存…")
        task = Task {
            defer { task = nil }
            do {
                let token = try service.oauth ? "oauth" : (input.isEmpty ? store.vault.token(service.account, in: storage) : input)
                guard !token.isEmpty, let binding = try access.fingerprint(service, key: token) else {
                    status = service.oauth ? tr("请重新登录 Pi 模型服务。") : tr("请填写密钥或登录。")
                    return
                }
                let candidate = ModelDirectory.PendingSave(service: service, chat: chat, fingerprint: binding)
                try await directory.verifyAndSave(candidate, hasNewKey: !input.isEmpty) {
                    do {
                        try await store.verify(service, key: token)
                    } catch let error as SetupError {
                        if !Task.isCancelled, (try? access.fingerprint(service)) == binding {
                            access.handleDenial(error.key, for: service)
                        }
                        throw error
                    }
                } save: {
                    guard store.library.selected == chat, !store.running(chat) else {
                        throw SetupError("模型设置未保存，请重试。")
                    }
                    try access.record(service, name: name, verifiedWith: binding, newKey: input)
                }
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
            } catch { showFailure(error) }
        }
    }

    private var codexForm: some View {
        GeometryReader { area in
            ScrollView {
                VStack(spacing: compact ? 12 : 20) {
                    if deviceRetry == .renew {
                        codexHeading("clock.arrow.circlepath", tr("设备码登录"))
                        Text(status).foregroundStyle(palette.muted)
                        Button(tr("重新获取设备码")) { signIn(provider, retryWithDevice: true) }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .disabled(store.busy || task != nil)
                    } else if let prompt, let choices = prompt.choices {
                        codexHeading("person.badge.key", tr("选择 Codex 登录方式"))
                        PanelGroup {
                            ForEach(choices.indices, id: \.self) { index in
                                if index > 0 { InkRule() }
                                codexOption(prompt, index: index)
                            }
                        }
                    } else if link != nil || prompt != nil {
                        if code.isEmpty {
                            codexHeading("safari", tr("在浏览器中完成登录"))
                        } else {
                            codexHeading("number.square", tr("设备码登录"))
                            Text(verbatim: code)
                                .font(.system(size: compact ? 23 : 29, weight: .semibold, design: .monospaced))
                                .tracking(2).textSelection(.enabled)
                                .padding(.vertical, compact ? 8 : 12)
                                .frame(maxWidth: .infinity).inkSurface()
                            Text(tr("仅在官方登录页面输入设备码，请勿分享。"))
                                .font(.callout).foregroundStyle(palette.muted)
                        }
                        if let link {
                            Button {
                                openCodexPage(link)
                            } label: {
                                Label(tr("打开登录页面"), systemImage: "arrow.up.right.square")
                            }.buttonStyle(.borderedProminent).controlSize(.large)
                        }
                        if !status.isEmpty {
                            Text(status).font(.callout).foregroundStyle(palette.warning)
                        }
                        if prompt != nil {
                            InkRule()
                            HStack {
                                SecureField(tr("粘贴授权码或回调地址"), text: $answer)
                                    .inkField().onSubmit { if !answer.isEmpty { respond(["text": answer]) } }
                                Button(tr("确认")) { respond(["text": answer]) }.disabled(answer.isEmpty)
                            }
                        }
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(tr("正在等待服务商授权…")).font(.callout).foregroundStyle(palette.muted)
                        }
                    } else {
                        ProgressView(tr("正在准备登录…"))
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 350)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func codexHeading(_ symbol: String, _ title: String) -> some View {
        VStack(spacing: compact ? 6 : 10) {
            Image(systemName: symbol).font(.system(size: compact ? 24 : 32))
                .foregroundStyle(palette.accent).accessibilityHidden(true)
            Text(title).font(.inkTitle(compact ? 17 : 21))
        }
    }

    private func codexOption(_ event: LoginEvent, index: Int) -> some View {
        let device = event.deviceIndex == index
        return Button { respond(["index": index]) } label: {
            HStack(spacing: 12) {
                Image(systemName: device ? "number.square" : "safari")
                    .font(.title2).foregroundStyle(palette.accent).frame(width: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(event.choiceLabel(index)).font(.inkTitle(14))
                    if event.deviceIndex != nil {
                        Text(device ? tr("在登录页面输入一次性设备码") : tr("使用本机默认浏览器授权"))
                            .font(.callout).foregroundStyle(palette.muted)
                    }
                }.multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.muted)
            }
            .padding(.vertical, compact ? 12 : 16).padding(.horizontal, 6)
            .contentShape(Rectangle()).navigationHighlight()
        }.buttonStyle(.plain)
    }

    private func openCodexPage(_ url: URL) {
        guard let attempt = login else { return }
        openURL(url) { accepted in
            guard login === attempt else { return }
            status = accepted ? "" : tr("无法打开登录页面，请检查默认浏览器设置。")
        }
    }

    private var loginForm: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let link { Link(tr("在浏览器中继续登录 ↗"), destination: link) }
                if !code.isEmpty {
                    Text(tr("设备码 ") + code).textSelection(.enabled)
                    Text(tr("仅在官方登录页面输入设备码，请勿分享。")).font(.callout)
                }
                if let prompt {
                    Text(verbatim: prompt.deviceIndex == nil ? prompt.prompt ?? "" : tr("选择 Codex 登录方式"))
                    if let choices = prompt.choices {
                        ForEach(choices.indices, id: \.self) { i in
                            Button(prompt.choiceLabel(i)) { respond(["index":i]) }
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
        if deviceRetry == .renew {
            deviceRetry = nil
            status = ""
        }
        task?.cancel()
        if login?.isRunning == true { login?.terminate() }
    }

    private func signIn(_ id: String, retryWithDevice: Bool = false) {
        guard task == nil else { return }
        deviceRetry = nil
        status = id == "openai-codex" ? "" : tr("正在等待服务商授权…")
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
                var selectDevice = retryWithDevice
                var usedDevice = false
                for try await line in output.fileHandleForReading.bytes.lines {
                    try Task.checkCancellation()
                    let event = try JSONDecoder().decode(LoginEvent.self, from: Data(line.utf8))
                    if let message = event.failureMessage {
                        status = message
                        deviceRetry = event.deviceRetry(provider: id, usedDevice: usedDevice)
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
                        usedDevice = !code.isEmpty
                        if let loginURL = event.browserLogin(for: id) {
                            if id == "openai-codex" { openCodexPage(loginURL) }
                            else if !NSWorkspace.shared.open(loginURL) {
                                status = tr("未能打开默认浏览器，请点击登录链接继续。")
                            }
                        }
                    }
                    if event.prompt != nil {
                        if selectDevice, id == "openai-codex", let index = event.deviceIndex {
                            selectDevice = false
                            usedDevice = true
                            respond(["index": index])
                        } else { prompt = event }
                    }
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
