// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

struct ConnectionStart: View {
    let recommended: ConnectionProvider
    let localDetected: Bool
    let compact: Bool
    let start: () -> Void
    let other: () -> Void
    let importPi: () -> Void
    @Environment(\.inkPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 18) {
            Text(tr("选择连接方式")).font(.inkTitle(compact ? 16 : 19))
            Text(tr("先授权服务商，再验证一个模型。之后可以选择项目文件夹或直接聊天。"))
                .foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
            PanelGroup {
                if localDetected {
                    option(tr("从本地 Pi 导入"), symbol: "arrow.down.doc", action: importPi)
                    InkRule()
                }
                option(tr("使用 %@", recommended.name), symbol: "person.crop.circle", action: start)
                InkRule()
                option(tr("API 密钥或其他服务商"), symbol: "key", action: other)
            }
        }
    }

    private func option(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(palette.accent).frame(width: 20)
                Text(title).lineLimit(1).truncationMode(.middle).help(title)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.muted)
            }.padding(.vertical, compact ? 10 : 14).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
