// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct ReleaseNotice {
    let version: ReleaseVersion
    static let installed = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
        .flatMap(ReleaseVersion.init).map(ReleaseNotice.init)

    private var key: String { "whatsNew.seen." + version.value }

    func shouldPresent(ready: Bool, defaults: UserDefaults = .standard) -> Bool {
        ready && !defaults.bool(forKey: key)
    }

    func markPresented(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: key)
    }
}

struct WhatsNew: View {
    let notice: ReleaseNotice
    let compact: Bool
    let close: () -> Void
    @Environment(\.inkPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 18) {
            DialogHeading(title: tr("墨问 %@ 新特性", notice.version.value), symbol: "sparkles", compact: compact)
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 14 : 18) {
                    feature("chart.bar", tr("任务与用量"),
                            tr("按项目查看任务和用量。用量以 MToken 显示，API 等值费用按币种分别估算。"))
                    feature("terminal", tr("命令明细与网页检索"),
                            tr("展开工具步骤查看命令、审批方式和耗时。请求批准时，公开网页检索每轮只问一次。"))
                    feature("shield", tr("按项目启用扩展"),
                            tr("可为每个插件和 MCP 服务指定项目。新导入的可执行扩展默认停用。"))
                    feature("link", tr("模型连接范围"),
                            tr("支持 OpenAI、Gemini、Claude、Kimi、DeepSeek、GLM 和 MiniMax。其他服务商的旧对话可换模型继续。"))
                    feature("folder.badge.minus", tr("移除项目"),
                            tr("确认移除项目后，会同时删除关联对话和草稿。保留本地文件和 Git 工作树。"))
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
            }.scrollBounceBehavior(.basedOnSize)
            HStack {
                Spacer()
                Button(tr("知道了"), action: close)
                    .buttonStyle(DialogButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
            }
        }
        .foregroundStyle(palette.ink)
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth, height: compact ? 330 : 310)
        .onAppear { notice.markPresented() }
    }

    private func feature(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                .foregroundStyle(palette.accent).frame(width: 25, height: 20)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
