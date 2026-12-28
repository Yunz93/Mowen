// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

struct ToolApproval: View {
    @Environment(\.inkPalette) private var palette
    let request: ToolRequest
    let compact: Bool
    let decide: (Bool, Int?) -> Void

    var explanation: String {
        if request.isExtension { return tr("以下内容来自扩展，请核对后再选择。") }
        if request.webTurn == true {
            return tr("本轮可读取多个公开网站，搜索词会发给 Bing。结果会发给当前模型。")
        }
        if request.sandboxed == true {
            return tr("仅在项目沙箱中执行，无法联网或监听本机端口。结果会发给当前模型。")
        }
        return tr("以你的本机权限运行，结果会发给当前模型。请核对参数。")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(request.isExtension ? tr("Pi 扩展请求确认") :
                    request.webTurn == true ? tr("允许本轮检索公开网页？") : tr("允许执行 %@？", request.name),
                  systemImage: "hand.raised").font(.inkTitle(14)).lineLimit(2)
            Text(explanation)
                .font(.system(size: 12)).foregroundStyle(palette.muted)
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
                .background(palette.bubble, in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 10) {
                Spacer()
                Button(request.isExtension ? tr("取消") : tr("拒绝")) { decide(false, nil) }
                    .buttonStyle(DialogButtonStyle(kind: .cancel))
                if request.options == nil {
                    Button(request.isExtension ? tr("确认") : request.webTurn == true ? tr("允许本轮检索") : tr("允许这一次")) { decide(true, nil) }
                        .buttonStyle(DialogButtonStyle(kind: .primary))
                }
            }
        }.padding(compact ? 12 : 16)
            .inkSurface()
    }
}
