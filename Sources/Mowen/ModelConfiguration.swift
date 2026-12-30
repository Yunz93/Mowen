// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

struct ModelConfiguration: View {
    let store: ChatStore
    let compact: Bool
    let more: (Service?) -> Void
    let configure: (Service) -> Void
    @Environment(\.inkPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var groups: [VerifiedModels.Group] = []
    @State private var provider = ""
    @State private var loaded = false
    @State private var notice: String?
    @State private var unlockPrompt: KeyStoragePrompt?
    @State private var lockedKeys = false
    @State private var remembered = false
    @State private var removing: Service?

    private var chat: Conversation { store.library.current }
    private var group: VerifiedModels.Group? { groups.first { $0.id == provider } }
    private var access: VerifiedModels { VerifiedModels(store) }

    private func reload() {
        lockedKeys = store.vault.hasLockedKeys
        remembered = store.vault.unlocked && store.vault.unlockAccount.flatMap(Keychain.silentUnlock) != nil
        groups = access.groups(current: chat.service)
        if group == nil { provider = groups.first?.id ?? "" }
        notice = !groups.isEmpty && !groups.contains { $0.selection(for: chat.service) != nil }
            ? "当前模型尚未验证或授权已失效。请选择可用模型或重新连接。" : nil
        if lockedKeys && !chat.service.oauth && store.vault.storage(for: chat.service.account) == .encrypted {
            notice = nil
        }
        if !chat.service.supportedProvider { notice = "此服务商已停用，请切换模型后继续。" }
        loaded = true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 16) {
            PanelHeader(title: chat.assistant == nil ? tr("模型配置") : "仅更换本对话的模型", symbol: "slider.horizontal.3", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Group {
                if let group {
                    let current = group.selection(for: chat.service)
                    HStack {
                        Text(tr("已连接服务商")).font(.inkTitle(13))
                        Spacer(minLength: 8)
                        ConfigurationChoice(title: tr("服务商"), value: group.name, compact: compact,
                                            items: groups.map { option in
                            .init(option.name, selected: option.id == provider, symbol: "server.rack") {
                                provider = option.id
                            }
                        })
                    }
                    modelMenu(group, current: current)
                    if current != nil {
                        if chat.service.levels.count > 1 { thinkingControl }
                        if store.fastAvailable { fastControl }
                    }
                } else if loaded && !lockedKeys {
                    Label(tr("还没有已验证的模型"), systemImage: "link.badge.plus")
                        .foregroundStyle(palette.muted).frame(maxWidth: .infinity, minHeight: 56)
                }
                if let notice { Text(tr(notice)).font(.callout).foregroundStyle(palette.muted) }
                if store.vault.unlocked, let account = store.vault.unlockAccount {
                    PanelGroup {
                        AutomaticUnlockRow(remember: Binding(get: { remembered }, set: { enabled in
                            do {
                                if enabled { try store.vault.rememberUnlock(using: Keychain.rememberUnlock) }
                                else { try Keychain.forgetUnlock(account) }
                                remembered = enabled
                                notice = nil
                            } catch { notice = error.localizedDescription }
                        }))
                    }
                }
                if lockedKeys {
                    Button {
                        unlockPrompt = KeyStoragePrompt(initial: .encrypted, unlockOnly: true)
                    } label: {
                        Label(tr("解锁本地密钥"), systemImage: "lock.open")
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(palette.accent)
                }
                InkRule()
                Button {
                    more(group?.selection(for: chat.service) ?? group?.services.first)
                } label: {
                    HStack {
                        Label(tr("连接或验证新模型"), systemImage: "plus")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(palette.accent)
            }.disabled(store.running(chat.id))
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : 454)
        .onAppear(perform: reload)
        .alert(tr("删除自定义连接"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { service in
            Button(tr("删除"), role: .destructive) {
                do {
                    let storage = store.vault.storage(for: service.account)
                    try store.vault.replace(service.account, with: "", in: storage, replacing: true)
                    try VerifiedModels(store, storage: storage).forget(account: service.account, oauth: false)
                    reload()
                } catch { notice = error.localizedDescription }
            }
            Button(tr("取消"), role: .cancel) {}
        } message: { service in
            Text(verbatim: service.endpoint + " · " + service.model + "\n" + tr("会保留历史对话，使用此连接的项目需重新选择模型。"))
        }
        .inkSheet(item: $unlockPrompt) { prompt in
            KeyStorageDialog(vault: store.vault, compact: compact, prompt: prompt) { _ in reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reload() }
    }

    private func modelMenu(_ group: VerifiedModels.Group, current: Service?) -> some View {
        var items = group.services.map { model in
            InkMenuItem(group.modelTitle(model), selected: model == current,
                        help: model.model + " · " + model.endpoint, symbol: "cpu") {
                guard provider == group.id, !store.running(chat.id) else { return }
                guard access.allows(model) else {
                    reload()
                    notice = "凭据已变化，请重新验证。"
                    return
                }
                notice = nil
                if model != chat.service {
                    configure(model)
                    if chat.service != model {
                        notice = store.commandError ?? store.storageError ?? "未能切换模型，请重试。"
                    }
                }
            }
        }
        items.append(.divider)
        items.append(.init(tr("验证其他模型…"), symbol: "plus.circle") {
            more(current ?? group.services.first)
        })
        if let custom = group.services.first, custom.customAPI != nil {
            items.append(.init(tr("删除自定义连接"), symbol: "trash", destructive: true) {
                removing = custom
            })
        }
        return ConfigurationChoice(title: tr("选择模型"), value: current.map(group.modelTitle),
                                   compact: compact, fullWidth: true, items: items)
            .id(group.id)
    }

    private var thinkingControl: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr("思考强度")).font(.inkTitle(13))
            InkChoice(title: tr("思考强度"), selection: Binding(get: { chat.thinking ?? .off }, set: store.think),
                      options: chat.service.levels, segmented: true, compact: compact, showsMenuTitle: false) { $0.label }
        }
    }

    private var fastControl: some View {
        Toggle(isOn: Binding(get: { chat.fast }, set: store.setFast)) {
            HStack(spacing: 8) {
                Image(systemName: "bolt.fill").foregroundStyle(chat.fast ? palette.accent : palette.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("Fast 模式")).font(.inkTitle(13))
                    Text(tr("优先处理，可能增加用量")).font(.callout).foregroundStyle(palette.muted)
                }
                Spacer(minLength: 0)
            }
        }.toggleStyle(.switch).tint(palette.accent)
    }
}

private struct ConfigurationChoice: View {
    let title: String
    let value: String?
    let compact: Bool
    var fullWidth = false
    let items: [InkMenuItem]
    @Environment(\.inkPalette) private var palette

    var body: some View {
        InkMenu(compact: compact, width: compact ? 268 : (fullWidth ? 368 : 244)) { items } label: {
            HStack(spacing: 8) {
                Text(verbatim: value ?? title)
                    .foregroundStyle(value == nil ? palette.muted : palette.ink)
                if fullWidth { Spacer(minLength: 0) }
                ChoiceChevron()
            }
            .frame(minHeight: fullWidth ? (compact ? 30 : 36) : nil)
            .contentShape(Rectangle())
        }
        .buttonStyle(ChoiceButtonStyle(compact: compact))
        .accessibilityLabel(title).accessibilityValue(value ?? "")
    }
}
