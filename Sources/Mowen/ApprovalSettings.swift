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
        case .always: return "除已信任的文件操作外，每次都先询问。"
        case .ai: return "AI 帮我审核低风险操作，拿不准时询问我。"
        case .risk: return "额外放行会话目录内的普通文件读取，无需 AI。"
        case .disabled: return "关闭本对话的所有工具，包括已信任的文件操作。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 16) {
            PanelHeader(title: "如何批准工具操作？", compact: compact) {
                IconControl(symbol: "xmark", title: "关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Text("工具模式")
                Spacer()
                Picker("工具模式", selection: Binding(get: { chat.mode }, set: setMode)) {
                    ForEach(ToolMode.allCases.filter { chat.supervisor == nil || $0 == .read || $0 == .chat }, id: \.self) {
                        Text($0.label).tag($0)
                    }
                }.labelsHidden().fixedSize()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let project {
                        Label(project.name + (project.trusted ? " · 已信任普通文件操作" : " · 未信任文件夹"),
                              systemImage: project.trusted ? "checkmark.shield" : "folder")
                            .lineLimit(1).truncationMode(.middle).help(project.directory)
                            .font(.callout).foregroundStyle(palette.muted)
                    }
                    PanelGroup {
                        ForEach(ApprovalPolicy.allCases, id: \.self) { item in
                            if item != .always { InkRule().padding(.leading, 34) }
                            option(item)
                        }
                    }
                    if chat.mode == .chat {
                        Text("纯聊天不会启用工具。").font(.callout)
                    }
                    Text("AI 审核会用当前模型单独判断，可能增加用量。删除、跨目录访问和对外发送仍需你确认。")
                        .font(.callout).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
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
            HStack(spacing: 12) {
                Image(systemName: item.symbol).font(.system(size: 18)).frame(width: 22)
                    .foregroundStyle(chat.policy == item ? palette.accent : palette.ink)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.label).font(.inkTitle(14))
                    Text(explanation(item)).font(.system(size: 12)).foregroundStyle(palette.muted)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if item == chat.policy {
                    Image(systemName: "checkmark").font(.headline).foregroundStyle(palette.accent)
                }
            }.padding(.vertical, 11).contentShape(Rectangle()).navigationHighlight()
        }.buttonStyle(.plain).accessibilityAddTraits(chat.policy == item ? .isSelected : [])
    }
}
