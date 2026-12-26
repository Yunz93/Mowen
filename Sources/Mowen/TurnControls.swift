import SwiftUI
import ChatCore

struct ToolSummary: View {
    static func elapsed(_ milliseconds: Double) -> String {
        if milliseconds < 1 { return "不足 1 毫秒" }
        if milliseconds < 1000 { return "\(Int(milliseconds)) 毫秒" }
        return String(format: "%.1f 秒", milliseconds / 1000)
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
                    Text(verbatim: ["read":"读取文件", "write":"写入文件", "edit":"编辑文件",
                                    "bash":"运行命令", "grep":"搜索内容", "ls":"列出目录",
                                    "find":"查找文件"][step.name] ?? step.name)
                    Spacer()
                    if let approval = step.approval { Text(approval).font(.caption) }
                    Text(Self.elapsed(Double(step.ms))).monospacedDigit()
                }.padding(.vertical, 3)
            }
        } label: {
            let elapsed = Self.elapsed(steps.reduce(0.0) { $0 + Double($1.ms) })
            Text("执行了 \(steps.count) 个步骤 · 共\(elapsed)")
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
                    Label("待发送 \(messages.count)", systemImage: "text.line.first.and.arrowtriangle.forward")
                }.popover(isPresented: $open) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(messages) { message in
                                HStack {
                                    Text(verbatim: title(message)).lineLimit(3)
                                    Spacer()
                                    if store.steering.contains(message.id) {
                                        Text("补充中").foregroundStyle(palette.muted)
                                    } else {
                                        IconControl(symbol: "pencil", title: "移回输入框编辑", size: 25) {
                                            open = false
                                            edit(message)
                                        }
                                        IconControl(symbol: "xmark", title: "取消排队", size: 25) { store.unqueue(message.id) }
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
                    Button("继续发送", action: resume)
                }
            }.font(.callout).buttonStyle(.plain).foregroundStyle(palette.accent)
        }
    }

    private func title(_ message: Message) -> String {
        message.text.isEmpty ? message.files?.first?.name ?? "图片" : message.text
    }
}
