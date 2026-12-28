// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct SharedSkillUpdates: View {
    let tool: SkillUpdateTool
    let changed: () -> Void
    @Environment(\.inkPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var report: SkillUpdateTool.Report?
    @State private var failure: String?
    @State private var task: Task<Void, Never>?

    private var finished: Bool {
        if let report { return report.applied || report.updates.isEmpty }
        return false
    }

    var body: some View {
        ActionDialog(title: tr("本机技能更新"), symbol: "arrow.triangle.2.circlepath",
                     confirm: finished ? tr("关闭") : report == nil ? tr("检查更新") : tr("更新受管技能"),
                     enabled: task == nil, notice: finished, action: proceed) {
            Text(verbatim: "~/.local/bin/skills-safe-update").font(.inkCode(12)).foregroundStyle(palette.muted)
            if task != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(report == nil ? tr("正在检查更新…") : tr("正在更新技能…"))
                }
            } else if let report {
                if !report.updates.isEmpty {
                    Text(report.applied ? tr("已更新") : tr("可更新技能")).fontWeight(.medium)
                    DialogDetail(report.updates.joined(separator: "\n"))
                } else if report.conflicts.isEmpty {
                    Text(tr("已是最新版本。"))
                }
                if !report.conflicts.isEmpty {
                    Text(tr("以下冲突项保留本地版本")).foregroundStyle(palette.warning)
                    DialogDetail(report.conflicts.joined(separator: "\n"))
                }
                if !finished {
                    Text(tr("将重新检查并更新整组可合并项，包括其他客户端共享的副本。"))
                }
            } else {
                Text(tr("使用上方本机工具联网检查它管理的技能。检查不会写入，更新前需再次确认。"))
                if let failure { Text(failure).foregroundStyle(palette.warning) }
            }
        }
        .disabled(task != nil && report != nil)
        .interactiveDismissDisabled(task != nil && report != nil)
        .onDisappear { if report == nil { task?.cancel() } }
    }

    private func proceed() {
        if finished { dismiss(); return }
        guard task == nil else { return }
        failure = nil
        task = Task {
            let preview = report
            defer { task = nil }
            do {
                if let preview {
                    report = try await tool.apply(after: preview)
                    changed()
                } else {
                    report = try await tool.check()
                }
            } catch {
                report = nil
                failure = (error as? SetupError)?.errorDescription ?? tr("技能更新工具未完成操作，请在终端检查。")
                if preview != nil { changed() }
            }
        }
    }
}
