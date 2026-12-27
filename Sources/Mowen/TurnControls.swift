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
    @State private var expanded = false
    @Environment(\.inkPalette) private var palette

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ForEach(steps.indices, id: \.self) { i in
                let step = steps[i]
                HStack(spacing: 7) {
                    Image(systemName: step.failed ? "exclamationmark.circle" : "checkmark")
                        .foregroundStyle(step.failed ? .red : palette.accent)
                    Text(verbatim: ["read":tr("读取文件"), "write":tr("写入文件"), "edit":tr("编辑文件"),
                                    "bash":tr("运行命令"), "grep":tr("搜索内容"), "ls":tr("列出目录"),
                                    "find":tr("查找文件")][step.name] ?? step.name)
                    Spacer()
                    if let approval = step.approval { Text(tr(approval)).font(.caption) }
                    Text(Self.elapsed(Double(step.ms))).monospacedDigit()
                }.padding(.vertical, 3)
            }
        } label: {
            let elapsed = Self.elapsed(steps.reduce(0.0) { $0 + Double($1.ms) })
            Text(tr("执行了 %@ 个步骤 · 共%@", String(steps.count), elapsed))
                .contentShape(Rectangle()).onTapGesture { expanded.toggle() }
        }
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
        .background { WindowBackdrop(surface: .sheet) }
        .inkOutline(WindowCorners.popover).presentationCornerRadius(WindowCorners.popover)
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
    let status: String
    let compact: Bool
    @State private var began = Date()
    @State private var expanded = false
    var body: some View {
        let parts = status.split(separator: "\n", maxSplits: 1)
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(String(parts.first ?? ""), systemImage: "wrench.and.screwdriver").lineLimit(1)
                Text(began, style: .timer).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                if parts.count == 2 {
                    Button(expanded ? tr("收起") : tr("查看输出")) { expanded.toggle() }.buttonStyle(.link)
                }
            }.font(.callout)
            if expanded && parts.count == 2 {
                ScrollView { Text(verbatim: String(parts[1])).textSelection(.enabled).font(.inkCode(11)) }
                    .frame(maxHeight: compact ? 52 : 100)
            }
        }.onChange(of: parts.first) { began = Date(); expanded = false }
    }
}
