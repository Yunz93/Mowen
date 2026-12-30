// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

struct ToolSummary: View {
    static func elapsed(_ milliseconds: Double) -> String {
        if milliseconds < 1 { return tr("不足 1 毫秒") }
        if milliseconds < 1000 { return tr("%@ 毫秒", String(Int(milliseconds))) }
        return String(format: tr("%.1f 秒"), milliseconds / 1000)
    }

    let steps: [ToolStep]
    var compact = false
    var waitingForReply = false
    @State private var expanded = false
    @Environment(\.inkPalette) private var palette

    static func toolName(_ name: String) -> String {
        switch name {
        case "read": tr("读取文件")
        case "write": tr("写入文件")
        case "edit": tr("编辑文件")
        case "bash": tr("运行命令")
        case "grep": tr("搜索内容")
        case "ls": tr("列出目录")
        case "mowen_web": tr("网页检索")
        case "find": tr("查找文件")
        case "压缩上下文": tr("压缩上下文")
        default: name
        }
    }

    static func commandText(_ command: String) -> String {
        command == "[REDACTED]" ? tr("已隐藏可能包含凭据的命令") : command
    }

    var summaryTitle: String {
        let seconds = steps.reduce(0.0) { $0 + Double($1.ms) } / 1000
        let duration = seconds.formatted(.number.precision(.fractionLength(0...(seconds < 1 ? 3 : 1))))
        return steps.count == 1
            ? tr("1 个步骤 · 共 %@ 秒", duration)
            : tr("%@ 个步骤 · 共 %@ 秒", String(steps.count), duration)
    }

    private func stepRow(_ step: ToolStep) -> some View {
        let blocked = step.blocked == true
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: blocked ? "nosign" : step.failed ? "exclamationmark.circle" : "checkmark")
                .foregroundStyle(step.failed ? palette.ink : palette.accent)
                .accessibilityLabel(blocked ? tr("未执行") : step.failed ? tr("失败") : tr("已完成"))
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 4) {
                if let command = step.command {
                    Text(verbatim: Self.commandText(command))
                        .font(.inkCode(compact ? 11 : 12)).foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } else {
                    Text(verbatim: Self.toolName(step.name)).foregroundStyle(palette.ink)
                }
                if blocked || step.failed || step.approval != nil {
                    HStack(spacing: 6) {
                        if blocked { Text(tr("未执行")).fontWeight(.medium) }
                        else if step.failed { Text(tr("失败")).fontWeight(.medium) }
                        if let approval = step.approval { Text(tr(approval)) }
                    }.font(.caption)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !blocked {
                Text(Self.elapsed(Double(step.ms))).font(.caption).monospacedDigit().fixedSize()
            }
        }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(steps.indices, id: \.self) { i in
                    if i > 0 { InkRule() }
                    stepRow(steps[i])
                }
            }.padding(.bottom, 4)
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: summaryTitle)
                if waitingForReply {
                    ProgressView().controlSize(.small).fixedSize().allowsHitTesting(false)
                }
            }
        }
        .disclosureGroupStyle(InkDisclosureStyle())
        .font(.callout).foregroundStyle(palette.muted)
    }
}

struct TurnQueue {
    let messages: [Message]
    let running: Bool
    let compacting: Bool
    let steering: Set<UUID>

    var canSteer: Bool {
        running && !compacting && !messages.contains { steering.contains($0.id) }
    }

    func canSteer(_ message: Message) -> Bool {
        canSteer && message.images.isEmpty && (message.files ?? []).isEmpty
    }
}

struct QueueBar: View {
    let queue: TurnQueue
    let compact: Bool
    let badgeOnly: Bool
    let steer: (Message) -> Void
    let edit: (Message) -> Void
    let remove: (Message) -> Void
    let resume: () -> Void
    @State private var open = false
    @Environment(\.inkPalette) private var palette

    var body: some View {
        if let first = queue.messages.first {
            HStack(spacing: compact ? 6 : 9) {
                Button { open.toggle() } label: {
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Image(systemName: "text.line.first.and.arrowtriangle.forward")
                            Text(String(queue.messages.count)).monospacedDigit()
                        }.foregroundStyle(palette.accent).fixedSize()
                        if !badgeOnly {
                            Text(verbatim: title(first)).lineLimit(1).truncationMode(.tail)
                                .frame(maxWidth: compact ? 148 : 238, alignment: .leading)
                            Image(systemName: "chevron.down").font(.caption2).foregroundStyle(palette.muted)
                        }
                    }.frame(minHeight: 26).contentShape(Rectangle())
                }
                .accessibilityLabel(tr("待发送 %@", String(queue.messages.count)))
                .help(tr("查看待发送消息"))
                .popover(isPresented: $open) { details }
                if !badgeOnly {
                    if !queue.running { resumeButton }
                    else { guide(first) }
                    if !compact { actions(first) }
                }
            }
            .font(.callout).buttonStyle(.plain)
            .padding(.leading, badgeOnly ? 3 : 10)
            .padding(.trailing, badgeOnly ? 3 : compact ? 10 : 5)
            .padding(.vertical, badgeOnly ? 0 : 4)
            .background(palette.bubble, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(tr("待发送 %@", String(queue.messages.count))).font(.inkTitle(13))
                Spacer()
                if !queue.running { resumeButton }
            }
            InkRule()
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(queue.messages) { message in
                        HStack(spacing: 5) {
                            Text(verbatim: title(message)).lineLimit(3).help(title(message))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            guide(message)
                            actions(message)
                        }
                        .frame(minHeight: 30)
                    }
                }
            }.frame(height: min(254, CGFloat(queue.messages.count) * 54))
        }
        .font(.callout).buttonStyle(.plain).foregroundStyle(palette.ink)
        .padding(13).frame(width: compact ? 294 : 360)
        .windowSurface(.sheet)
    }

    private var resumeButton: some View {
        Button(tr("继续发送")) { open = false; resume() }
            .foregroundStyle(palette.accent).fixedSize()
    }

    @ViewBuilder
    private func guide(_ message: Message) -> some View {
        if queue.steering.contains(message.id) {
            Text(tr("引导中")).font(.caption).foregroundStyle(palette.muted).fixedSize()
        } else if queue.canSteer(message) {
            Button(tr("引导")) { open = false; steer(message) }
                .fontWeight(.medium).foregroundStyle(palette.accent).fixedSize()
                .help(tr("将这条消息用于引导本轮"))
        }
    }

    @ViewBuilder
    private func actions(_ message: Message) -> some View {
        if !queue.steering.contains(message.id) {
            IconControl(symbol: "pencil", title: tr("移回输入框编辑"), size: 25) {
                open = false
                edit(message)
            }
            IconControl(symbol: "xmark", title: tr("取消排队"), size: 25) { remove(message) }
        }
    }

    private func title(_ message: Message) -> String {
        message.text.isEmpty ? message.files?.first?.name ?? tr("图片") : message.text
    }
}

struct ToolProgress: View {
    let tool: ToolActivity
    let compact: Bool
    @State private var began = Date()
    @State private var expanded = false
    @Environment(\.inkPalette) private var palette

    private var title: String {
        if tool.reviewing { return tr("AI 正在审核 %@", tool.name) }
        switch tool.name {
        case "bash": return tr("正在执行命令")
        case "mowen_web": return tr("网页检索")
        case "压缩上下文": return tr("压缩上下文")
        default: return tr("正在执行 ") + ToolSummary.toolName(tool.name)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Label(title, systemImage: tool.name == "mowen_web" ? "globe" : "wrench.and.screwdriver")
                    .lineLimit(1)
                Text(began, style: .timer).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                if tool.command != nil || tool.output != nil {
                    Button(expanded ? tr("收起") : tool.output == nil ? tr("查看命令") : tr("查看输出")) {
                        expanded.toggle()
                    }.buttonStyle(.link).fixedSize()
                }
            }.font(.callout)
            if expanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        if let command = tool.command { Text(verbatim: ToolSummary.commandText(command)) }
                        if let output = tool.output {
                            Divider()
                            Text(verbatim: output).foregroundStyle(palette.muted)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(maxHeight: compact ? 64 : 116)
            } else if let command = tool.command {
                Text(verbatim: ToolSummary.commandText(command)).lineLimit(compact ? 1 : 2)
                    .textSelection(.enabled)
            }
        }.font(.inkCode(compact ? 11 : 12))
    }
}
