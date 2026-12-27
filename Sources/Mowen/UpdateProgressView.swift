// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

/// Each download owns its state. A delayed callback can never update a retry.
@MainActor @Observable
final class UpdateActivity {
    let name: String
    private(set) var bytes = DownloadProgress()
    var phase: InstallPhase?

    init(name: String) { self.name = name }

    func receive(_ value: DownloadProgress) {
        guard phase == nil, value.received >= bytes.received else { return }
        bytes = value
    }

    var status: String {
        switch phase {
        case nil: tr("正在下载更新…")
        case .checksum: tr("正在校验下载文件…")
        case .unpacking: tr("正在解压更新包…")
        case .signature: tr("正在验证签名和版本…")
        case .engineProbe: tr("正在检查引擎兼容性…")
        case .installing: tr("正在安装更新…")
        }
    }

    var size: String {
        let received = ByteCountFormatter.string(fromByteCount: bytes.received, countStyle: .file)
        guard let total = bytes.total else { return received }
        return received + " / " + ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
}

struct UpdateProgressView: View {
    let activity: UpdateActivity
    let cancel: () -> Void
    @Environment(\.inkPalette) private var palette

    var body: some View {
        let downloading = activity.phase == nil
        let fraction = downloading ? activity.bytes.fraction : nil
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: activity.name).fontWeight(.medium)
                Spacer()
                if downloading {
                    Button(tr("取消"), action: cancel).controlSize(.small)
                }
            }
            if let fraction {
                GeometryReader { proxy in
                    Capsule().fill(palette.muted.opacity(0.18))
                        .overlay(alignment: .leading) {
                            Capsule().fill(palette.accent).frame(width: proxy.size.width * fraction)
                        }
                }
                .frame(height: 6)
                .accessibilityElement()
                .accessibilityLabel(Text(activity.status))
                .accessibilityValue(Text(verbatim: "\(Int(fraction * 100))%"))
            } else {
                ProgressView(value: nil as Double?)
                    .progressViewStyle(.linear).tint(palette.accent)
                    .accessibilityLabel(Text(activity.status))
            }
            HStack {
                if downloading && activity.bytes.received > 0 {
                    Text(verbatim: activity.size).monospacedDigit()
                    Spacer()
                    if let fraction {
                        Text(verbatim: "\(Int(fraction * 100))%").monospacedDigit()
                    }
                } else {
                    Text(activity.status)
                }
            }.font(.caption).foregroundStyle(palette.muted)
        }
    }
}
