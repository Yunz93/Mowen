import SwiftUI
import ChatCore

struct ModelConfiguration: View {
    let store: ChatStore
    let compact: Bool
    let more: () -> Void
    let configure: (Service) -> Void
    @Environment(\.inkPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [Service]

    @MainActor
    init(store: ChatStore, compact: Bool, more: @escaping () -> Void, configure: @escaping (Service) -> Void) {
        self.store = store
        self.compact = compact
        self.more = more
        self.configure = configure
        // Size the menu using the initial snapshot, then keep its rows in place.
        _choices = State(initialValue: store.library.current.service.modelChoices(from: store.library.services))
    }

    private var chat: Conversation { store.library.current }
    private var rowHeight: CGFloat { compact ? 30 : 38 }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 16) {
            PanelHeader(title: tr("模型配置"), symbol: "slider.horizontal.3", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Group {
                modelList
                if chat.service.levels.count > 1 { thinkingControl }
                if store.fastAvailable { fastControl }
            }.disabled(store.running(chat.id))
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : 454)
        .background(palette.canvas)
    }

    private var modelList: some View {
        PanelGroup {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(choices, id: \.self) { model in
                        modelRow(model)
                    }
                }
            }
            .frame(height: rowHeight * CGFloat(min(choices.count, compact ? 3 : 4)))
            .padding(.vertical, 4)
            InkRule()
            Button(action: more) {
                HStack {
                    Text(tr("更多模型"))
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption)
                }.foregroundStyle(palette.muted).frame(height: rowHeight).contentShape(Rectangle())
            }.buttonStyle(.plain).help(tr("打开模型与密钥设置"))
        }
    }

    private func modelRow(_ model: Service) -> some View {
        let selected = model == chat.service
        return Button {
            if !selected { configure(model) }
        } label: {
            HStack(spacing: 8) {
                Text(model.displayName).fontWeight(selected ? .semibold : .regular)
                    .truncationMode(.middle).layoutPriority(1)
                Spacer(minLength: 0)
                Text(model.catalog?.provider ?? model.url?.host ?? "")
                    .font(.system(size: 11)).foregroundStyle(palette.muted)
                Image(systemName: "checkmark").fontWeight(.semibold)
                    .foregroundStyle(palette.accent).opacity(selected ? 1 : 0)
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
