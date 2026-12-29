// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

/// Only an explicitly checked, nonempty set can reach the native updater.
struct SharedSkillUpdates: View {
    struct Selection: Identifiable {
        let id = UUID()
        let report: SkillUpdateTool.Report
        let names: [String]
    }
    let selection: Selection
    let tool: SkillUpdateTool
    let completed: ([SkillUpdateTool.Row]) -> Void
    @State private var selected: Set<String> = []
    @State private var busy = false
    @State private var error: String?
    @Environment(\.inkPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ActionDialog(title: tr("技能更新"), symbol: "arrow.triangle.2.circlepath",
                     confirm: busy ? tr("正在更新技能…") : tr("更新所选 %@ 项", String(selected.count)),
                     enabled: !selected.isEmpty && error == nil, action: apply) {
            Text(tr("将备份选中技能和安装记录，再用上游版本替换。全局技能可能有未识别的本地修改，使用共享目录的其他客户端也会受到影响。"))
                .foregroundStyle(palette.warning)
            if selection.names.count > 1 {
                Toggle(tr("全选"), isOn: Binding(get: { selected.count == selection.names.count }, set: {
                    selected = $0 ? Set(selection.names) : []
                })).toggleStyle(.checkbox)
            }
            ForEach(selection.names, id: \.self) { name in
                Toggle(isOn: Binding(get: { selected.contains(name) }, set: { on in
                    if on { selected.insert(name) } else { selected.remove(name) }
                })) {
                    HStack {
                        Text(verbatim: name).fontWeight(.medium)
                        if let row = selection.report.rows[name] {
                            if row.modified == true { Text(tr("本地修改")).foregroundStyle(palette.warning) }
                            Spacer()
                            Text(verbatim: row.displaySource ?? "Skills CLI").foregroundStyle(palette.muted).lineLimit(1)
                        }
                    }
                }.toggleStyle(.checkbox)
            }
            if let error { Text(error).foregroundStyle(palette.warning) }
            if busy { ProgressView().controlSize(.small) }
        }
        .onAppear { selected = Set(selection.names.filter { selection.report.rows[$0]?.modified != true }) }
        .disabled(busy).interactiveDismissDisabled(busy)
    }

    private func apply() {
        guard !busy, !selected.isEmpty else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let results = try await tool.apply(selection.report, selecting: selected)
                completed(results)
                dismiss()
            } catch {
                self.error = (error as? SetupError)?.errorDescription ?? tr("更新未完成，请检查备份目录和网络后重试。")
            }
        }
    }
}

struct RestoreSkillBackup: View {
    let record: SkillBackups.Record
    let backups: SkillBackups
    let completed: () -> Void
    @State private var busy = false
    @State private var error: String?
    @Environment(\.inkPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ActionDialog(title: tr("恢复技能备份"), symbol: "clock.arrow.circlepath", confirm: tr("恢复备份"),
                     destructive: true, enabled: error == nil, action: restore) {
            Text(tr("恢复本次更新前的技能及全局安装记录。若更新后有其他改动，将停止恢复。"))
            Text(record.date.formatted()).foregroundStyle(palette.muted)
            DialogDetail(record.names.joined(separator: "\n"))
            if let error { Text(error).foregroundStyle(palette.warning) }
            if busy { ProgressView().controlSize(.small) }
        }.disabled(busy).interactiveDismissDisabled(busy)
    }

    private func restore() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await Task.detached(priority: .userInitiated) { [backups, record] in
                    try backups.restore(record)
                }.value
                completed()
                dismiss()
            } catch {
                self.error = (error as? SetupError)?.errorDescription ?? tr("无法恢复，请在访达中检查技能备份。")
            }
        }
    }
}
