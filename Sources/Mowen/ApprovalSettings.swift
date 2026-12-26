import SwiftUI
import ChatCore

struct ApprovalSettings: View {
    let compact: Bool
    let chat: Conversation
    let project: LocalProject?
    let setMode: (ToolMode) -> Void
    let setPolicy: (ApprovalPolicy) -> Void
    @Environment(\.inkPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    private func explanation(_ policy: ApprovalPolicy) -> String {
        switch policy {
        case .always: return tr("已信任的文件操作除外，其余先询问。")
        case .ai:
            return project == nil ? tr("AI 审核低风险操作，存疑时询问。")
                : tr("常规命令在沙箱内执行，高风险或存疑时询问。")
        case .risk: return tr("会话目录内的普通文件可直接读取。")
        case .disabled: return tr("停用工具，包括已信任的文件操作。")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 16) {
            PanelHeader(title: tr("操作审批"), symbol: "checkmark.shield", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Text(tr("工具模式")).font(.inkTitle(13))
                Spacer()
                Picker(tr("工具模式"), selection: Binding(get: { chat.mode }, set: setMode)) {
                    ForEach(ToolMode.allCases.filter { chat.supervisor == nil || $0 == .read || $0 == .chat }, id: \.self) {
                        Text($0.label).tag($0)
                    }
                }.labelsHidden().fixedSize()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 6 : 12) {
                    if let project {
                        Label(project.name + (project.trusted ? tr(" · 已信任普通文件操作") : tr(" · 未信任文件夹")),
                              systemImage: project.trusted ? "checkmark.shield" : "folder")
                            .lineLimit(1).truncationMode(.middle).help(project.directory)
                            .font(.callout).foregroundStyle(palette.muted)
                    }
                    VStack(spacing: 2) {
                        ForEach(ApprovalPolicy.allCases, id: \.self) { item in
                            option(item)
                        }
                    }.padding(5).inkSurface()
                    if chat.mode == .chat {
                        Text(tr("纯聊天不会启用工具。")).font(.callout)
                    }
                    Text(tr("AI 单独审核可能增加用量。删除、越界和外发仍需你确认。"))
                        .font(.system(size: compact ? 11 : 12)).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
                }
            }.scrollIndicators(.automatic)
        }.padding(InkLayout.panelInset(compact))
            .frame(width: compact ? ChatLayout.compactWidth : 454, height: compact ? 348 : 460)
            .background(palette.canvas)
    }

    private func option(_ item: ApprovalPolicy) -> some View {
        Button {
            setPolicy(item)
            dismiss()
        } label: {
            HStack(spacing: compact ? 8 : 12) {
                Image(systemName: item.symbol).font(.system(size: 18)).frame(width: 22)
                    .foregroundStyle(chat.policy == item ? palette.accent : palette.muted)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.label).font(.inkTitle(compact ? 13 : 14))
                    Text(explanation(item)).font(.system(size: compact ? 11 : 12)).foregroundStyle(palette.muted)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "checkmark.circle.fill").font(.system(size: 17))
                    .foregroundStyle(palette.accent).opacity(item == chat.policy ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, compact ? 8 : 12).padding(.vertical, compact ? 5 : 10)
            .contentShape(Rectangle()).navigationHighlight(selected: chat.policy == item)
        }.buttonStyle(.plain).accessibilityAddTraits(chat.policy == item ? .isSelected : [])
    }
}
