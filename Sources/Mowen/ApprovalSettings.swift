// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

struct ApprovalSettings: View {
    let compact: Bool
    let chat: Conversation
    let project: LocalProject?
    let policy: ApprovalPolicy
    let setMode: (ToolMode) -> Void
    let setPolicy: (ApprovalPolicy) -> Void
    @Environment(\.inkPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var custom = false
    @State private var confirming = false
    @State private var advanced = false

    private var canGrant: Bool {
        chat.supervisor == nil && (chat.mode == .standard || chat.mode == .full)
    }

    private func explanation(_ item: ApprovalPolicy) -> String {
        switch item {
        case .request: return tr("公开网页检索每轮询问一次，其他联网操作单独询问。")
        case .ai: return tr("常规开发任务在沙箱内运行。其他操作由 AI 审核，有风险或存疑时询问。")
        case .unrestricted:
            if !canGrant { return tr("当前工具模式不支持完全访问。") }
            if policy == item { return tr("仅此对话有效。点击恢复「%@」。", chat.policy.label) }
            return tr("允许访问外部文件和网络，风险较高。")
        case .always: return tr("已信任的文件操作除外，其余先询问。")
        case .risk: return tr("自动读取文件、检索公开网页，在已信任项目内运行常规开发任务。")
        case .disabled: return tr("停用工具，包括已信任的文件操作。")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 14) {
            HStack(spacing: 6) {
                if custom {
                    IconControl(symbol: "chevron.left", title: tr("返回")) { custom = false }
                }
                PanelHeader(title: custom ? tr("自定义") : tr("审批模式"),
                            symbol: custom ? "gearshape" : "checkmark.shield", compact: compact) {
                    IconControl(symbol: "xmark", title: tr("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
            DisclosureGroup(isExpanded: $advanced) {
                HStack {
                    Text(tr("工具模式"))
                    Spacer()
                    InkChoice(title: tr("工具模式"), selection: Binding(get: { chat.mode }, set: setMode),
                              options: ToolMode.allCases.filter { chat.supervisor == nil || $0 == .read || $0 == .chat },
                              compact: compact) { $0.label }
                }
            } label: {
                HStack {
                    Text(tr("高级 · 工具范围"))
                    Spacer()
                    if !advanced { Text(chat.mode.label).foregroundStyle(palette.muted) }
                }.font(.callout)
            }
            .disclosureGroupStyle(InkDisclosureStyle())
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 7 : 12) {
                    if let project {
                        Label((chat.worktree?.initialBranch ?? project.name) + (project.trusted ? tr(" · 已信任文件夹") : tr(" · 未信任文件夹")),
                              systemImage: project.trusted ? "checkmark.shield" : "folder")
                            .lineLimit(1).truncationMode(.middle).help(chat.workspace ?? project.directory)
                            .font(.callout).foregroundStyle(palette.muted)
                    }
                    VStack(spacing: 0) {
                        ForEach(custom ? ApprovalPolicy.custom : [.request, .ai, .unrestricted], id: \.self) { item in
                            row(title: item.label, symbol: item.symbol, detail: explanation(item),
                                selected: item == policy, warning: item == .unrestricted) {
                                if item != .unrestricted {
                                    select(item)
                                } else if policy == item {
                                    select(chat.policy)
                                } else {
                                    confirming = true
                                }
                            }.disabled(item == .unrestricted && !canGrant)
                            if item != .disabled { Divider().padding(.leading, compact ? 36 : 46) }
                        }
                        if !custom {
                            row(title: tr("自定义"), symbol: "gearshape",
                                detail: policy.isCustom ? policy.label : tr("每次询问、按风险询问或禁用工具。"),
                                selected: policy.isCustom, more: true) { custom = true }
                        }
                    }.padding(4).inkSurface()
                    if chat.mode == .chat {
                        note(tr("纯聊天不会启用工具。"))
                    } else if !custom && policy == .unrestricted {
                        note(tr("工具审批和命令沙箱已关闭。重启后恢复原审批模式。"))
                    } else if !custom && policy == .ai {
                        note(tr("AI 单独审核可能增加用量。删除、越界和外发仍需你确认。"))
                    }
                }
            }.scrollIndicators(.automatic)
        }.padding(InkLayout.panelInset(compact))
            .frame(width: compact ? ChatLayout.compactWidth : 454,
                   height: custom ? (compact ? 306 : 364) : (compact ? 384 : 436))
            .inkConfirmation(tr("允许完全访问？"), isPresented: $confirming, symbol: "exclamationmark.shield",
                             confirm: tr("允许完全访问"), destructive: true, compact: compact,
                             message: tr("墨问将关闭本对话的工具审批和命令沙箱。AI 可以读写项目外文件、删除数据或联网发送内容，无需再次询问。重启后恢复原审批模式。")) {
                select(.unrestricted)
            }
    }

    private func select(_ item: ApprovalPolicy) {
        setPolicy(item)
        dismiss()
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: compact ? 11 : 12)).foregroundStyle(palette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row(title: String, symbol: String, detail: String, selected: Bool,
                     warning: Bool = false, more: Bool = false, action: @escaping () -> Void) -> some View {
        let tint = warning ? palette.warning : palette.accent
        return Button(action: action) {
            HStack(spacing: compact ? 8 : 12) {
                Image(systemName: symbol).font(.system(size: 18)).frame(width: 22)
                    .foregroundStyle(selected || warning ? tint : palette.muted)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.inkTitle(compact ? 13 : 14)).foregroundStyle(warning ? tint : palette.ink)
                    Text(detail).font(.system(size: compact ? 11 : 12)).foregroundStyle(warning ? palette.ink : palette.muted)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if selected {
                    ChoiceMark(warning: warning)
                }
                if more {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.muted)
                }
            }
            .padding(.horizontal, compact ? 6 : 12).padding(.vertical, compact ? 6 : 10)
            .contentShape(Rectangle()).navigationHighlight(selected: selected && !warning)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
