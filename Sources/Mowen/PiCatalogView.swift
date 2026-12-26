import SwiftUI
import ChatCore

@MainActor
struct PiCatalogView: View {
    @Environment(\.inkPalette) private var palette
    let store: ChatStore
    let compact: Bool
    let back: () -> Void
    let finish: (Bool) -> Void
    @State private var providers: [PiCatalog.Vendor] = []
    @State private var provider = "openai"
    @State private var search = ""
    @State private var selected = ""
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

    private struct LoginEvent: Decodable {
        let url, code, prompt: String?
        let choices: [String]?
        let done: Bool?
    }

    private var vendor: PiCatalog.Vendor? { providers.first { $0.id == provider } }
    private var models: [PiCatalog.Entry] {
        (vendor?.models ?? []).filter { search.isEmpty || $0.id.localizedCaseInsensitiveContains(search)
            || $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: tr("Pi 模型目录"), symbol: "square.grid.2x2", compact: compact) {
                Button(task != nil ? tr("取消") : tr("返回")) {
                    if task != nil { cancel() } else { back() }
                }
            }
            if login != nil { loginForm }
            else if let vendor {
                Picker(tr("服务商"), selection: $provider) {
                    ForEach(providers) { Text($0.name).tag($0.id) }
                }.disabled(task != nil)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
                    TextField(tr("搜索模型"), text: $search).textFieldStyle(.plain)
                }.inkField()
                InkRule()
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(models) { item in
                            Button { selected = item.id } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: item.id).lineLimit(1).fontWeight(.medium).help(item.id)
                                        Text((item.images ? tr("图文") : tr("文本")) + " · " + item.levels.map(\.label).joined(separator: " / "))
                                            .font(.caption).foregroundStyle(palette.muted).lineLimit(2)
                                    }
                                    Spacer()
                                    if selected == item.id { Image(systemName: "checkmark").foregroundStyle(palette.accent) }
                                }.padding(7).contentShape(Rectangle())
                                    .inkRow(selected: selected == item.id)
                            }.buttonStyle(.plain)
                        }
                    }
                }
                .overlay { if models.isEmpty { Text(tr("没有匹配的模型")).foregroundStyle(palette.muted) } }
                InkRule()
                if vendor.oauth {
                    HStack {
                        Button(vendor.signed ? tr("退出账号") : tr("浏览器登录")) {
                            if vendor.signed { signingOut = true } else { signIn(vendor.id) }
                        }.disabled(task != nil || store.busy)
                        Text(vendor.signed ? tr("已登录") : tr("由 Pi 在本机保存登录凭据")).font(.caption)
                    }
                }
                if vendor.apiKey && !vendor.signed {
                    HStack {
                        SecureField(saved ? tr("留空使用此服务商已保存的密钥") : tr("API 密钥"), text: $key)
                            .inkField()
                        if saved { Button(tr("删除密钥")) { removeKey = true } }
                    }.disabled(task != nil)
                }
                HStack {
                    Text(tr("验证会向所选服务发送简短请求，可能计费。")).font(.caption).foregroundStyle(palette.muted)
                    Spacer()
                    Button(tr("验证并使用")) { connect(vendor) }.buttonStyle(.borderedProminent)
                        .disabled(selected.isEmpty || task != nil || (!vendor.signed && !vendor.apiKey))
                }
            } else if status.isEmpty { ProgressView(tr("正在读取内置模型…")) }
            if !status.isEmpty { Text(status).font(.callout).lineLimit(3) }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth, height: compact ? 356 : 480)
        .task {
            if let current = store.library.current.service.catalog { provider = current.provider }
            await reload()
        }
        .onChange(of: provider, initial: true) {
            key = ""; search = ""; selected = ""; status = ""
            saved = Keychain.contains("pi:" + provider)
        }
        .onChange(of: search) { selected = "" }
        .onDisappear { cancel() }
        .inkConfirmation(tr("删除密钥"), isPresented: $removeKey, symbol: "key",
                         confirm: tr("删除密钥"), destructive: true, compact: compact,
                         detail: vendor?.name, message: tr("将删除此服务商保存在本机钥匙串中的密钥。")) {
            do {
                try Keychain.remove("pi:" + provider)
                key = ""; saved = false; status = tr("密钥已删除。")
            } catch { status = tr("删除失败，请检查钥匙串。") }
        }
        .inkConfirmation(tr("退出 Pi 登录"), isPresented: $signingOut, symbol: "rectangle.portrait.and.arrow.right",
                         confirm: tr("退出账号"), destructive: true, compact: compact,
                         detail: vendor?.name, message: tr("将退出此服务商的 Pi 账号。")) {
            task = Task {
                defer { task = nil }
                do { try await store.installer.logout(provider); await reload() }
                catch { status = tr("退出失败，请重试。") }
            }
        }
    }

    private func reload() async {
        do {
            providers = try await store.installer.catalog().providers.sorted { $0.name < $1.name }
            if vendor == nil { provider = providers.first?.id ?? "" }
        } catch { status = tr("无法读取内置 Pi 模型。") }
    }

    private func connect(_ vendor: PiCatalog.Vendor) {
        guard let entry = models.first(where: { $0.id == selected }) else { return }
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
                guard store.configure(service) else { status = tr("保存模型失败。"); return }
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
                    if event.done == true { status = tr("已登录"); await reload(); return }
                    if let address = event.url, let url = URL(string: address), url.scheme == "https" {
                        link = url
                        code = event.code ?? ""
                    }
                    if event.prompt != nil { prompt = event }
                }
            } catch { if login?.isRunning == true { login?.terminate() } }
            status = Task.isCancelled ? tr("登录已取消。") : tr("登录失败，请重试。")
        }
    }
}
