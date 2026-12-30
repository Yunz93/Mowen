// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct ReleaseNotice {
    let version: ReleaseVersion
    static let installed = ReleaseVersion.installed(Bundle.main.infoDictionary).map(ReleaseNotice.init)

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
                    feature("person.3", tr("让 Bot 组队协作"),
                            tr("为每位 Bot 配置模型和技能，由主理人拆分任务、安排分工。"))
                    feature("rectangle.3.group", tr("在看板跟进项目"),
                            tr("按工作目录归档群聊，查看成员问答、并行任务与自动验证结果。"))
                    feature("flask", tr("按需接收 Beta 更新"),
                            tr("在设置的「软件更新」中开启。关闭后只检查正式版，不会降级。"))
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
