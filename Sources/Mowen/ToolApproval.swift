import SwiftUI
import ChatCore

struct ToolApproval: View {
    @Environment(\.inkPalette) private var palette
    let request: ToolRequest
    let compact: Bool
    let decide: (Bool, Int?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(request.isExtension ? "Pi 扩展请求确认" : "允许执行 " + request.name + "？",
                  systemImage: "hand.raised").font(.headline).lineLimit(2)
            Text(request.isExtension ? "以下内容来自扩展，请核对后再选择。" : "以你的本机权限运行，结果会发给当前模型。请核对参数。")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if request.isExtension {
                        Text(verbatim: request.name).fontWeight(.medium).textSelection(.enabled)
                    }
                    if !request.detail.isEmpty {
                        Text(verbatim: request.detail)
                            .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    }
                    if let options = request.options {
                        ForEach(options.indices, id: \.self) { index in
                            Button { decide(true, index) } label: {
                                Text(verbatim: options[index]).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: compact ? 72 : 96)
                .background(palette.ink.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button(request.isExtension ? "取消" : "拒绝") { decide(false, nil) }
                Spacer()
                if request.options == nil {
                    Button(request.isExtension ? "确认" : "允许这一次") { decide(true, nil) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }.padding(compact ? 12 : 16)
            .inkSurface()
    }
}
