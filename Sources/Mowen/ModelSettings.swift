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
    @State private var endpoint: String
    @State private var model: String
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
        _endpoint = State(initialValue: current.endpoint)
        _model = State(initialValue: current.model)
        _hasKey = State(initialValue: Keychain.contains(current.endpoint))
    }

    private var service: Service { Service(endpoint: endpoint, model: model) }
    private var provider: Provider { .matching(service) }
    private var busy: Bool { verification != nil }

    var body: some View {
        Group {
            if showingPi {
                PiSetup(compact: compact, done: { showingPi = false })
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
        VStack(spacing: 16) {
            InkMark(size: 54)
            Text("你好，我是墨问").font(.inkTitle(25))
            Text("选择一个服务，使用自己的 API 密钥开始聊天。")
                .foregroundStyle(palette.muted)
            VStack(spacing: 0) {
                ForEach(Provider.allCases) { item in
                    Button {
                        choose(item)
                        choosing = false
                    } label: {
                        HStack {
                            Text(item.rawValue).font(.system(size: 15, weight: .medium))
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(palette.muted)
                        }.padding(.horizontal, 18).frame(height: 45).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if item != .custom { Divider().padding(.horizontal, 18) }
                }
            }.floatingSurface(18)
            HStack {
                Button("安装 Pi（可选）") { showingPi = true }.buttonStyle(.link)
                Spacer()
                Button("稍后设置") { finish(false) }.keyboardShortcut(.cancelAction)
            }
        }.padding(30).frame(width: 460)
    }

    private func choose(_ item: Provider) {
        key = ""
        error = ""
        endpoint = item.service.endpoint
        model = item.service.model
        hasKey = Keychain.contains(endpoint)
        advanced = item == .custom
    }

    private var credentials: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 16) {
            HStack {
                InkMark(size: 32)
                Text("连接模型").font(.inkTitle(21))
                Spacer()
                if welcome {
                    Button("返回") { choosing = true; key = ""; error = "" }.disabled(busy)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    Picker("服务商", selection: Binding(get: { provider }, set: choose)) {
                        ForEach(Provider.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if provider == .custom { fields }
                    else {
                        DisclosureGroup("高级设置", isExpanded: $advanced) { fields.padding(.top, 8) }
                    }
                    HStack {
                        Text("API 密钥").fontWeight(.medium)
                        Spacer()
                        if let url = provider.keyPage {
                            Link("获取密钥 ↗", destination: url)
                        }
                    }
                    SecureField("API 密钥", text: $key,
                                prompt: Text(hasKey ? "留空使用已保存的密钥" : "粘贴服务商提供的密钥"))
                        .labelsHidden().focused($enteringKey)
                        .onSubmit { verify() }
                    if hasKey {
                        Button("移除此接口的密钥", role: .destructive) { confirmDelete = true }
                            .confirmationDialog("移除后，使用此接口的所有模型都需要重新连接。", isPresented: $confirmDelete) {
                                Button("移除密钥", role: .destructive) {
                                    do {
                                        try Keychain.remove(service.endpoint)
                                        key = ""; hasKey = false; error = ""
                                    } catch { self.error = error.localizedDescription }
                                }
                            }
                    }
                    Label("验证通过后，密钥保存在本机钥匙串。", systemImage: "lock")
                    Text("验证会向 \(service.url?.host ?? "所填接口") 发送「只回复 OK」，可能产生少量费用。聊天时会一并发送本对话的历史和图片。")
                        .foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
            }.disabled(busy)
            if !error.isEmpty { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(busy ? "停止验证" : (welcome ? "稍后设置" : "取消")) {
                    if busy { verification?.cancel() } else { finish(false) }
                }.keyboardShortcut(.cancelAction)
                Spacer()
                if busy {
                    ProgressView().controlSize(.small)
                    Text("正在验证…")
                } else {
                    Button(resume ? "验证并发送" : (welcome ? "验证并开始" : "验证并保存")) { verify() }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(compact ? 14 : 24)
        .frame(width: compact ? 326 : 474, height: compact ? 345 : 458)
        .onAppear { enteringKey = provider != .custom }
        .onChange(of: endpoint) {
            key = ""; error = ""; hasKey = Keychain.contains(service.endpoint)
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("完整 HTTPS 接口").font(.caption)
            TextField("https://…/v1/chat/completions", text: $endpoint)
            Text("模型名称").font(.caption)
            TextField("模型名称", text: $model)
        }
    }

    private func verify() {
        guard !busy else { return }
        let target = service
        guard target.url != nil, !target.model.isEmpty else {
            advanced = true
            error = "请填写完整的 HTTPS 接口和模型名称。"
            return
        }
        error = ""
        let input = key.trimmingCharacters(in: .whitespacesAndNewlines)
        verification = Task { @MainActor in
            defer { verification = nil }
            do {
                let token = try input.isEmpty ? Keychain.read(target.endpoint) : input
                guard !token.isEmpty else { error = "请先粘贴 API 密钥。"; enteringKey = true; return }
                try await store.verify(target, key: token)
                try Task.checkCancellation()
                if !input.isEmpty { try Keychain.save(token, for: target.endpoint); hasKey = true }
                guard store.configure(target) else {
                    error = store.storageError ?? "模型设置未保存，请重试。"
                    return
                }
                key = ""
                finish(true)
            } catch is CancellationError { self.error = "已停止验证，尚未保存。" }
            catch { self.error = error.localizedDescription }
        }
    }
}
