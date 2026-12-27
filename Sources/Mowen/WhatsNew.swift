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
                    feature("arrow.triangle.branch", tr("独立工作树与对话分支"),
                            tr("为并行任务创建独立工作树，或从某轮回复分出新对话，继续使用原目录。"))
                    feature("checkmark.rectangle", tr("逐块选择提交内容"),
                            tr("在 Git 分屏里按文件或片段暂存。提交只包含已暂存的改动。开启检查点后，还能按轮对比文件。"))
                    feature("switch.2", tr("直接切换模型"),
                            tr("在主窗口或 Mini 中点模型名称，切换到同一服务商下已验证的其他模型。"))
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
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth, height: compact ? 350 : 368)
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
