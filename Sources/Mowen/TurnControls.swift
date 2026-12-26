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

struct QueueBar: View {
    let store: ChatStore
    let chat: Conversation
    let edit: (Message) -> Void
    let resume: () -> Void
    @State private var open = false
    @Environment(\.inkPalette) private var palette

    var body: some View {
        let messages = chat.queued ?? []
        if let first = messages.first {
            HStack {
                Button { open.toggle() } label: {
                    Label(tr("待发送 %@", String(messages.count)), systemImage: "text.line.first.and.arrowtriangle.forward")
                }.popover(isPresented: $open) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(messages) { message in
                                HStack {
                                    Text(verbatim: title(message)).lineLimit(3)
                                    Spacer()
                                    if store.steering.contains(message.id) {
                                        Text(tr("补充中")).foregroundStyle(palette.muted)
                                    } else {
                                        IconControl(symbol: "pencil", title: tr("移回输入框编辑"), size: 25) {
                                            open = false
                                            edit(message)
                                        }
                                        IconControl(symbol: "xmark", title: tr("取消排队"), size: 25) { store.unqueue(message.id) }
                                    }
                                }
                            }
                        }.padding(12)
                    }.frame(width: 282, height: min(260, CGFloat(messages.count) * 68 + 8))
                        .inkOutline(WindowCorners.popover).presentationCornerRadius(WindowCorners.popover)
                }
                Text(verbatim: title(first)).lineLimit(1).foregroundStyle(palette.muted)
                Spacer()
                if !store.running(chat.id) {
                    Button(tr("继续发送"), action: resume)
                }
            }.font(.callout).buttonStyle(.plain).foregroundStyle(palette.accent)
        }
    }

    private func title(_ message: Message) -> String {
        message.text.isEmpty ? message.files?.first?.name ?? tr("图片") : message.text
    }
}
