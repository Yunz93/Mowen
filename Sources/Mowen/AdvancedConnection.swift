// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

@MainActor
struct AdvancedConnection: View {
    let store: ChatStore
    let compact: Bool
    let resume: Bool
    let back: () -> Void
    let finish: (Bool) -> Void

    @State private var api = CustomAPI.openAI
    @State private var address = ""
    @State private var model = ""
    @State private var key = ""
    @State private var connection = UUID()
    @State private var verified: ModelDirectory.PendingSave?
    @State private var task: Task<Void, Never>?
    @State private var status = ""
    @State private var storage = KeyStorage.keychain
    @State private var prompt: KeyStoragePrompt?
    @Environment(\.inkPalette) private var palette

    private var service: Service? { api.service(address: address, model: model, id: connection) }
    private var input: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            DialogHeading(title: tr("高级连接"), symbol: "network", compact: compact)
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 10 : 14) {
                    PanelGroup {
                        PanelSetting(title: tr("接口协议"), symbol: "arrow.left.arrow.right", compact: compact) {
                            InkChoice(title: tr("接口协议"), selection: $api, options: CustomAPI.allCases,
                                      segmented: true, compact: compact, showsMenuTitle: false) { $0.name }
                                .frame(maxWidth: InkLayout.panelControlWidth(compact))
                        }
                        InkRule()
                        PanelInput(title: tr("API 地址"), symbol: "link", prompt: compact ? "https://…/v1" : "https://api.example.com/v1",
                                   compact: compact, text: $address)
                        InkRule()
                        PanelInput(title: tr("模型 ID"), symbol: "cpu", prompt: tr("输入模型 ID"),
                                   compact: compact, text: $model)
                    }
                    PanelGroup {
                        PanelInput(title: tr("API 密钥"), symbol: "key", prompt: tr("粘贴专用密钥"),
                                   compact: compact, secure: true, text: $key)
                        InkRule()
                        Button {
                            prompt = KeyStoragePrompt(initial: storage)
                        } label: {
                            HStack(spacing: 8) {
                                Label(tr("密钥存储"), systemImage: "lock.shield")
                                    .labelStyle(SettingsLabelStyle()).fontWeight(.medium)
                                Spacer(minLength: 0)
                                Text(storage.title).foregroundStyle(palette.muted)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.muted)
                            }.frame(minHeight: compact ? 34 : 42).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        if let service {
                            Text(verbatim: service.endpoint).font(.inkCode(12)).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            PanelNote(text: tr("请输入 HTTPS 地址和模型 ID。仅本机回环地址允许 HTTP。"))
                        }
                        PanelNote(text: tr("验证仅向上方地址发送密钥和固定短句，可能计费。保存后继续对话会发送历史内容。"))
                    }.padding(.horizontal, 4)
                }
            }.disabled(task != nil)
            if !status.isEmpty {
                Text(verbatim: status).font(.callout).textSelection(.enabled)
                    .foregroundStyle(verified != nil ? palette.accent : task == nil ? palette.warning : palette.muted)
                    .lineLimit(3).help(status)
            }
            PanelActions(confirm: verified == nil ? tr("验证连接") : (resume ? tr("保存并发送") : tr("保存并使用")),
                         enabled: service != nil && !input.isEmpty && task == nil && !store.running(store.library.selected),
                         busy: task != nil, back: back, action: submit)
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth, height: compact ? 386 : 480)
        .onChange(of: service) { invalidate() }
        .onChange(of: key) { invalidate() }
        .onChange(of: address) { key = ""; invalidate() }
        .onChange(of: api) { key = ""; invalidate() }
        .onDisappear { task?.cancel(); key = "" }
        .inkSheet(item: $prompt) { item in
            KeyStorageDialog(vault: store.vault, compact: compact, prompt: item) { storage = $0 }
        }
    }

    private func invalidate() {
        verified = nil
        status = ""
    }

    private func submit() {
        guard let service, let host = service.url?.host, task == nil else { return }
        let chat = store.library.selected
        let access = VerifiedModels(store, storage: storage)
        do {
            guard let fingerprint = try access.fingerprint(service, key: input) else { return }
            if let verified, verified.service == service, verified.chat == chat, verified.fingerprint == fingerprint {
                let name = api.name + " · " + host + " · " + service.model
                try access.record(service, name: name, verifiedWith: fingerprint, newKey: input)
                guard store.configure(service) else { throw SetupError("保存模型失败。") }
                finish(true)
                return
            }
            status = tr("正在验证…")
            let token = input
            task = Task {
                defer { task = nil }
                do {
                    try await store.verify(service, key: token)
                    try Task.checkCancellation()
                    verified = ModelDirectory.PendingSave(service: service, chat: chat, fingerprint: fingerprint)
                    status = tr("验证通过，确认保存后生效。")
                } catch { status = error.localizedDescription }
            }
        } catch {
            status = error.localizedDescription
            if (error as? SetupError)?.keychainStatus != nil {
                prompt = KeyStoragePrompt(initial: .encrypted, failure: status)
            }
        }
    }
}
