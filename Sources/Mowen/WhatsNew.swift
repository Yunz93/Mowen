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
                    feature("arrow.up.arrow.down", tr("长草稿自由滚动"),
                            tr("在标准窗口和 Mini 中，输入框写满后可以上下滚动，继续查看和编辑。"))
                    feature("doc.on.clipboard", tr("长文本折叠粘贴"),
                            tr("一次粘贴达到 1,000 个字符或 12 行时，点击摘要即可查看和编辑全文。发送时保留完整内容。"))
                    feature("list.bullet", tr("步骤进度更紧凑"),
                            tr("等待回复时，加载指示器紧跟步骤耗时，不再另占一行。"))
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
