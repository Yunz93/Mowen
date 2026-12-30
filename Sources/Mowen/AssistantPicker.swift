// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct AssistantPicker: View {
    let store: ChatStore
    let compact: Bool
    let configure: () -> Void
    let manage: () -> Void
    let close: () -> Void
    @Environment(\.inkPalette) private var palette
    @State private var issue: String?

    private var chat: Conversation { store.library.current }
    private var current: BotProfile? { chat.assistant?.bot }
    private var bots: [BotProfile] { store.library.bots ?? [] }
    private var overridden: Bool { current.map { $0.service != chat.service } ?? false }
    private var locked: Bool { store.running(chat.id) || !(chat.queued ?? []).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            PanelHeader(title: "选择 Bot", symbol: "person.crop.circle", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭"), action: close).keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(spacing: 5) {
                    row(nil)
                    if let current, !bots.contains(current) {
                        row(current, snapshot: true)
                    }
                    ForEach(bots) { bot in row(bot) }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: compact ? 212 : 310)
            if locked {
                PanelNote(text: "请先完成当前任务和排队消息。")
            } else if let issue {
                PanelNote(text: issue, warning: true)
            } else if !compact || bots.contains(where: { !($0.capability?.bindings ?? []).isEmpty }) {
                PanelNote(text: "切换后沿用对话历史。绑定的技能会随请求发送给当前模型。")
            }
            InkRule()
            Button(action: configure) {
                HStack(spacing: 7) {
                    Image(systemName: "slider.horizontal.3")
                    Text("本对话模型")
                    Spacer(minLength: 4)
                    Text(verbatim: chat.service.displayName).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(palette.muted)
                    Image(systemName: "chevron.right").font(.caption)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(locked)
            if overridden, let current {
                Button("恢复默认模型 · \(current.service.displayName)") {
                    if store.configure(current.service) { close() } else { reportError() }
                }.buttonStyle(.plain).foregroundStyle(palette.accent).disabled(locked)
                    .lineLimit(1).truncationMode(.middle).help(current.name + " · " + current.service.displayName)
            }
            if !compact {
                Button(action: manage) { Label("管理 Bot", systemImage: "person.crop.square") }
                    .buttonStyle(.plain).foregroundStyle(palette.accent)
            }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : 456)
        .foregroundStyle(palette.ink)
    }

    func displayedService(for bot: BotProfile?) -> Service {
        if bot == current { return chat.service }
        return bot?.service ?? chat.assistant?.general ?? chat.service
    }

    private func row(_ bot: BotProfile?, snapshot: Bool = false) -> some View {
        let selected = bot == current
        let service = displayedService(for: bot)
        let defaultModel = bot?.modelLabel ?? service.displayName
        let detail = selected && overridden ? "本对话使用 \(service.displayName)，默认 \(defaultModel)" : defaultModel
        let pins = bot?.capability?.bindings ?? []
        let id = chat.id
        return Button {
            if selected || store.selectBot(bot?.id, for: id) { close() } else { reportError() }
        } label: {
            HStack(spacing: compact ? 8 : 12) {
                if let bot {
                    BotAvatar(bot: bot, size: compact ? 30 : 38)
                } else {
                    InkMark(size: compact ? 23 : 28)
                        .frame(width: compact ? 30 : 38, height: compact ? 30 : 38)
                        .background(palette.muted.opacity(0.08), in: Circle())
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(verbatim: bot?.name ?? "通用助手").fontWeight(.medium)
                        if snapshot {
                            Text("本对话快照").font(.caption).foregroundStyle(palette.muted)
                        } else if let bot {
                            Text(verbatim: bot.role).font(.caption).foregroundStyle(palette.muted)
                        }
                    }
                    HStack(spacing: 6) {
                        Text(verbatim: service.displayName).truncationMode(.middle)
                        if !pins.isEmpty { Text("· \(pins.count) 项技能").fixedSize() }
                    }.font(.caption).foregroundStyle(palette.muted)
                }.lineLimit(1)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.accent)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, compact ? 7 : 10)
            .contentShape(Rectangle())
            .background(selected ? palette.accent.opacity(0.09) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .navigationHighlight()
        }.buttonStyle(.plain).disabled(locked)
            .help(([detail] + pins.map(\.name)).joined(separator: " · "))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func reportError() {
        issue = store.commandError ?? store.storageError ?? "切换失败，请重试。"
        store.dismissCommandError()
    }
}
