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
                    feature("arrow.down.doc", tr("从本地 Pi 同步"),
                            tr("在「Pi 引擎与扩展」中选择模型偏好、授权、技能、模板、插件、MCP 和历史会话。墨问继续使用独立引擎。"))
                    feature("arrow.clockwise", tr("更新后重启"),
                            tr("修复了点击重启无响应的问题。取消退出后可以再次重启，无需重新下载。"))
                    feature("text.bubble", tr("更顺畅的对话"),
                            tr("快速回复不再滚出视野，上滑可暂停跟随。Mini 标题会给按钮留出空间。"))
                    feature("doc.on.clipboard", tr("输入与粘贴"),
                            tr("用 Ctrl+V 或 ⌘V 粘贴文字、图片和文件。思考强度紧跟模型名称。"))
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
