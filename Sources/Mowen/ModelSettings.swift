import SwiftUI
import Security
import ChatCore

enum Keychain {
    private static func query(_ endpoint: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.yunz93.mowen.chat",
         kSecAttrAccount as String: endpoint]
    }

    static func contains(_ endpoint: String) -> Bool {
        !endpoint.isEmpty && SecItemCopyMatching(query(endpoint) as CFDictionary, nil) == errSecSuccess
    }

    static func read(_ endpoint: String) throws -> String {
        var parameters = query(endpoint)
        parameters[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(parameters as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return value
    }

    static func save(_ key: String, for endpoint: String) throws {
        let parameters = query(endpoint)
        let values = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(parameters as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            let item = parameters.merging(values) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func remove(_ endpoint: String) throws {
        let status = SecItemDelete(query(endpoint) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

@MainActor
struct ModelSettings: View {
    @Environment(\.inkPalette) private var palette
    let store: ChatStore
    let compact: Bool
    let welcome: Bool
    let resume: Bool
    let finish: (Bool) -> Void
    @State private var choosing: Bool
    @State private var showingPi = false
    @State private var showingCatalog = false
    @State private var endpoint: String
    @State private var directory = ModelDirectory()
    @State private var key = ""
    @State private var hasKey: Bool
    @State private var advanced = false
    @State private var error = ""
    @State private var confirmDelete = false
    @State private var verification: Task<Void, Never>?
    @FocusState private var enteringKey: Bool

    init(store: ChatStore, compact: Bool, welcome: Bool, resume: Bool, finish: @escaping (Bool) -> Void) {
        self.store = store
        self.compact = compact
        self.welcome = welcome
        self.resume = resume
        self.finish = finish
        let current = store.library.current.service
        _choosing = State(initialValue: welcome)
        _showingCatalog = State(initialValue: current.catalog != nil)
        _endpoint = State(initialValue: current.catalog == nil ? current.endpoint : Service.presets[0].endpoint)
        _hasKey = State(initialValue: Keychain.contains(current.catalog == nil ? current.endpoint : Service.presets[0].endpoint))
    }

    private var service: Service { Service(endpoint: endpoint, model: directory.selected) }
    private var provider: Provider { .matching(service) }
    private var busy: Bool { verification != nil }

    var body: some View {
        Group {
            if showingCatalog {
                PiCatalogView(store: store, compact: compact, back: { showingCatalog = false }, finish: finish, resume: resume)
            } else if showingPi {
                PiSetup(store: store, compact: compact, done: { showingPi = false })
            } else if choosing {
                welcomePage
            } else {
                credentials
            }
        }
        .interactiveDismissDisabled()
        .onDisappear { verification?.cancel() }
    }

    private var welcomePage: some View {
        VStack(spacing: 14) {
            InkMark(size: 40).frame(maxWidth: .infinity)
                .overlay(alignment: .trailing) { LanguagePicker() }
            Text(tr("你好，我是墨问")).font(.inkTitle(23))
            Text(tr("选择服务商填写密钥，或在 Pi 模型目录中登录。"))
                .font(.callout).foregroundStyle(palette.muted)
            PanelGroup {
                ForEach(Provider.allCases) { item in
                    Button {
                        choose(item)
                        choosing = false
                    } label: {
                        HStack {
                            Text(tr(item.rawValue)).fontWeight(.medium)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.muted)
                        }.frame(height: 40).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    InkRule()
                }
                Button { showingCatalog = true } label: {
                    HStack {
                        Label(tr("Pi 模型目录与登录"), systemImage: "square.grid.2x2")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }.foregroundStyle(palette.accent).frame(height: 42).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.padding(.vertical, 4)
            HStack {
                Button(tr("Pi 引擎与扩展")) { showingPi = true }.buttonStyle(.link)
                Spacer()
                Button(tr("稍后设置")) { finish(false) }.keyboardShortcut(.cancelAction)
            }
        }.padding(InkLayout.panelInset(false)).frame(width: ChatLayout.panelWidth)
    }

    private func choose(_ item: Provider) {
        guard choosing || item != provider else { return }
        key = ""
        error = ""
        endpoint = item.service.endpoint
        directory.reset()
        hasKey = Keychain.contains(endpoint)
        advanced = item == .custom
    }

    private var credentials: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 16) {
            PanelHeader(title: tr("连接模型"), symbol: "link", compact: compact) {
                Button(tr("Pi 模型目录")) { showingCatalog = true }.disabled(busy)
                if welcome {
                    Button(tr("返回")) { choosing = true; key = ""; error = "" }.disabled(busy)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Picker(tr("服务商"), selection: Binding(get: { provider }, set: { choose($0) })) {
                        ForEach(Provider.allCases) { Text(tr($0.rawValue)).tag($0) }
                    }
                    InkRule()
                    if provider == .custom { fields }
                    else {
                        DisclosureGroup(tr("高级设置"), isExpanded: $advanced) { fields.padding(.top, 8) }
                    }
                    HStack {
                        Text(tr("API 密钥")).fontWeight(.medium)
                        Spacer()
                        if let url = provider.keyPage {
                            Link(tr("获取密钥 ↗"), destination: url)
                        }
                    }
                    SecureField(tr("API 密钥"), text: Binding(get: { key }, set: { key = $0; directory.reset(); error = "" }),
                                prompt: Text(hasKey ? tr("留空使用已保存的密钥") : tr("粘贴服务商提供的密钥")))
                        .labelsHidden().inkField().focused($enteringKey)
                        .onSubmit { loadModels() }
                    HStack {
                        if directory.phase == .ready {
                            Picker(tr("模型"), selection: $directory.selected) {
                                ForEach(directory.entries) { Text(verbatim: $0.id).tag($0.id) }
                            }.lineLimit(1).truncationMode(.middle)
                        } else {
                            DirectoryStatus(phase: directory.phase)
                        }
                        Button(directory.phase == .waiting ? tr("加载模型") : tr("刷新"), action: loadModels)
                            .disabled(directory.phase == .loading || service.url == nil || (!hasKey && key.isEmpty))
                    }
                    if hasKey {
                        Button(tr("移除此接口的密钥"), role: .destructive) { confirmDelete = true }
                            .inkConfirmation(tr("移除接口密钥"), isPresented: $confirmDelete, symbol: "key",
                                             confirm: tr("移除密钥"), destructive: true, compact: compact,
                                             detail: service.url?.host, message: tr("移除后，使用此接口的所有模型都需要重新连接。")) {
                                do {
                                    try Keychain.remove(service.endpoint)
                                    directory.reset(); key = ""; hasKey = false; error = ""
                                } catch { self.error = error.localizedDescription }
                            }
                    }
                    PanelGroup {
                        VStack(alignment: .leading, spacing: 7) {
                            Label(tr("验证成功后，密钥保存在本机钥匙串。"), systemImage: "lock")
                            Text(tr("Pi 会向 %@ 发送「只回复 OK」，可能产生少量费用。聊天时会发送当前会话的历史和附件。", service.url?.host ?? tr("所填接口")))
                                .fixedSize(horizontal: false, vertical: true)
                        }.font(.callout).foregroundStyle(palette.muted).padding(.vertical, 12)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
            }.disabled(busy)
            if !error.isEmpty { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(busy ? tr("停止验证") : (welcome ? tr("稍后设置") : tr("取消"))) {
                    if busy { verification?.cancel() } else { finish(false) }
                }.keyboardShortcut(.cancelAction)
                Spacer()
                if busy {
                    ProgressView().controlSize(.small)
                    Text(tr("正在验证…"))
                } else {
                    Button(resume ? tr("验证并发送") : (welcome ? tr("验证并开始") : tr("验证并保存"))) { verify() }
                        .keyboardShortcut(resume ? nil : .defaultAction).buttonStyle(.borderedProminent)
                        .disabled(directory.selection == nil || store.running(store.library.selected))
                }
            }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth, height: compact ? 345 : 448)
        .onAppear {
            enteringKey = provider != .custom && !hasKey
            if hasKey && key.isEmpty { loadModels() }
        }
        .onDisappear { directory.reset(); key = "" }
        .onChange(of: endpoint) {
            directory.reset()
            key = ""; error = ""; hasKey = service.url != nil && Keychain.contains(service.endpoint)
            if hasKey { loadModels() }
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr("完整 HTTPS 接口")).font(.caption)
            TextField("https://…/v1/chat/completions", text: $endpoint).inkField()
        }
    }

    private func loadModels() {
        guard !busy, service.url != nil, hasKey || !key.isEmpty else { return }
        let current = store.library.current.service
        let preferred = directory.selection?.id ?? (current.endpoint == service.endpoint ? current.model : provider.service.model)
        error = ""
        directory.request(store.installer, account: service.endpoint, input: key, preferred: preferred)
    }

    private func verify() {
        guard !busy, !store.running(store.library.selected) else { return }
        guard store.installer.ready else { showingPi = true; return }
        let target = service
        guard target.url != nil, directory.selection != nil else { return }
        error = ""
        let input = key.trimmingCharacters(in: .whitespacesAndNewlines)
        verification = Task { @MainActor in
            defer { verification = nil }
            do {
                let token = try input.isEmpty ? Keychain.read(target.endpoint) : input
                guard !token.isEmpty else { error = tr("请先粘贴 API 密钥。"); enteringKey = true; return }
                try await store.verify(target, key: token)
                try Task.checkCancellation()
                if !input.isEmpty { try Keychain.save(token, for: target.endpoint); hasKey = true }
                guard store.configure(target) else {
                    error = (store.commandError ?? store.storageError).map { tr($0) } ?? tr("模型设置未保存，请重试。")
                    return
                }
                key = ""
                finish(true)
            } catch is CancellationError { self.error = tr("已停止验证，尚未保存。") }
            catch { self.error = error.localizedDescription }
        }
    }
}
