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

    private var chat: Conversation { store.library.current }
    private var group: VerifiedModels.Group? { groups.first { $0.id == provider } }
    private var access: VerifiedModels { VerifiedModels(store) }

    private func reload() {
        lockedKeys = store.vault.hasLockedKeys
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
            PanelHeader(title: tr("模型配置"), symbol: "slider.horizontal.3", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Group {
                if let group {
                    let current = group.selection(for: chat.service)
                    HStack {
                        Text(tr("已连接服务商")).font(.inkTitle(13))
                        Spacer(minLength: 8)
                        InkChoice(title: tr("服务商"), selection: $provider, options: groups.map(\.id),
                                  compact: compact) { id in groups.first { $0.id == id }?.name ?? id }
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
        .inkSheet(item: $unlockPrompt) { prompt in
            KeyStorageDialog(vault: store.vault, compact: compact, prompt: prompt) { _ in reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reload() }
    }

    private func modelMenu(_ group: VerifiedModels.Group, current: Service?) -> some View {
        let title = current.map(group.modelTitle) ?? tr("选择模型")
        return Menu {
            ForEach(group.services, id: \.self) { model in
                Button {
                    guard provider == group.id, !store.running(chat.id) else { return }
                    guard access.allows(model) else {
                        reload()
                        notice = "凭据已变化，请重新验证。"
                        return
                    }
                    notice = nil
                    if model != chat.service { configure(model) }
                } label: {
                    if model == current {
                        Label(group.modelTitle(model), systemImage: "checkmark")
                    } else {
                        Text(verbatim: group.modelTitle(model))
                    }
                }
                .help(model.model + " · " + model.endpoint)
            }
            Divider()
            Button(tr("验证其他模型…")) { more(current ?? group.services.first) }
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: title)
                    .foregroundStyle(current == nil ? palette.muted : palette.ink)
                Spacer(minLength: 0)
                ChoiceChevron()
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 30 : 36)
            .contentShape(Rectangle())
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(ChoiceButtonStyle(compact: compact))
        .accessibilityLabel(tr("选择模型")).accessibilityValue(title)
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
