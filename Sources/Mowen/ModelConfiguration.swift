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
    @State private var changed = false

    private var chat: Conversation { store.library.current }
    private var rowHeight: CGFloat { compact ? 30 : 38 }
    private var group: VerifiedModels.Group? { groups.first { $0.id == provider } }
    private var access: VerifiedModels { VerifiedModels(store.installer) }

    private func reload() {
        groups = access.groups(current: chat.service)
        if group == nil { provider = groups.first?.id ?? "" }
        changed = !groups.contains { $0.services.contains(chat.service) } && !groups.isEmpty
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
                    HStack {
                        Text(tr("已连接服务商")).font(.inkTitle(13))
                        Spacer(minLength: 8)
                        Picker(tr("服务商"), selection: $provider) {
                            ForEach(groups) { item in Text(verbatim: item.name).tag(item.id) }
                        }.labelsHidden().lineLimit(1)
                    }
                    PanelGroup {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(group.services, id: \.self) { model in
                                    modelRow(model)
                                }
                            }
                        }
                        .id(provider)
                        .frame(height: rowHeight * CGFloat(min(group.services.count, compact ? 3 : 4)))
                        .padding(.vertical, 4)
                    }
                    if group.services.contains(chat.service) {
                        if chat.service.levels.count > 1 { thinkingControl }
                        if store.fastAvailable { fastControl }
                    }
                } else if loaded {
                    Label(tr("还没有已验证的模型"), systemImage: "link.badge.plus")
                        .foregroundStyle(palette.muted).frame(maxWidth: .infinity, minHeight: 56)
                }
                if changed { Text(tr("当前模型尚未验证或授权已失效。请选择可用模型或重新连接。")).font(.callout).foregroundStyle(palette.muted) }
                InkRule()
                Button {
                    more(group?.services.first(where: { $0 == chat.service }) ?? group?.services.first)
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
        .background(palette.canvas)
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reload() }
    }

    private func modelRow(_ model: Service) -> some View {
        let selected = model == chat.service
        return Button {
            guard access.allows(model) else { changed = true; reload(); return }
            changed = false
            if !selected { configure(model) }
        } label: {
            HStack(spacing: 8) {
                Text(model.displayName).fontWeight(selected ? .semibold : .regular)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if group?.services.contains(where: { $0.oauth != model.oauth || $0.account != model.account }) == true {
                    Text(model.oauth ? "OAuth" : (model.catalog == nil ? tr("兼容接口") : tr("API 密钥")))
                        .font(.system(size: 11)).foregroundStyle(palette.muted).fixedSize()
                }
                Image(systemName: "checkmark").fontWeight(.semibold)
                    .foregroundStyle(palette.accent).fixedSize().opacity(selected ? 1 : 0)
            }
            .lineLimit(1).frame(height: rowHeight).contentShape(Rectangle())
            .navigationHighlight()
        }
        .buttonStyle(.plain).help(model.model + " · " + model.endpoint)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var thinkingControl: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr("思考强度")).font(.inkTitle(13))
            HStack(spacing: 2) {
                ForEach(chat.service.levels, id: \.self) { level in
                    let selected = level == (chat.thinking ?? .off)
                    Button { store.think(level) } label: {
                        Text(level.label).font(.system(size: compact ? 12 : 13, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? palette.accent : palette.ink)
                            .frame(maxWidth: .infinity, minHeight: compact ? 26 : 30)
                            .contentShape(Rectangle()).navigationHighlight(selected: selected)
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(3).inkSurface()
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
