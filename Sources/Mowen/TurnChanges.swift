// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct TurnChanges: View {
    @Environment(\.inkPalette) private var palette
    let folder: URL
    let root: URL
    let reply: UUID
    let compact: Bool
    let busy: Bool
    var inHistory = false
    @State private var comparison: TurnReport.Change?
    @State private var report: TurnReport?
    @State private var pending: TurnReport.Change?
    @State private var restored: Set<String> = []
    @State private var issue: String?

    @State private var available = false
    @State private var expanded = false
    @State private var limit = 30
    private var file: URL { folder.appendingPathComponent(reply.uuidString.lowercased() + ".json") }

    var body: some View {
        Group {
            if inHistory {
                if let report { details(report) }
                else if let issue { Text(issue).foregroundStyle(.red) }
                else { ProgressView().controlSize(.small) }
            } else if available {
                DisclosureGroup(isExpanded: $expanded) {
                    if let report {
                        details(report)
                    } else if let issue {
                        Text(issue).foregroundStyle(.red)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                } label: {
                    Text(report.map { tr("本轮文件变化 · %@", String($0.changes.count)) } ?? tr("本轮文件变化"))
                }
                .font(.callout)
                .task(id: expanded) {
                    guard expanded else { report = nil; return }
                    let url = file
                    let value = await Task.detached(priority: .utility) {
                        try? TurnReport.read(url)
                    }.value
                    guard !Task.isCancelled else { return }
                    report = value
                    issue = value == nil ? tr("无法读取文件变化记录。") : nil
                }
            } else { Color.clear.frame(height: 0) }
        }
        .task(id: reply) {
            let url = file
            if inHistory {
                let value = await Task.detached(priority: .utility) { try? TurnReport.read(url) }.value
                guard !Task.isCancelled else { return }
                report = value
                issue = value == nil ? tr("无法读取文件变化记录。") : nil
                return
            }
            let found = await Task.detached(priority: .utility) {
                FileManager.default.fileExists(atPath: url.path)
            }.value
            if !Task.isCancelled { available = found }
        }
        .onReceive(NotificationCenter.default.publisher(for: .reportsCleared)) { event in
            guard event.object as? URL == folder else { return }
            available = false
            report = nil
            pending = nil
            comparison = nil
        }
    }

    private func details(_ report: TurnReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("包含同期手动修改。忽略隐藏项、依赖和敏感路径。")).foregroundStyle(.secondary)
            if report.partial { Text(tr("扫描不完整，仅展示部分变化，已禁用恢复。")).foregroundStyle(palette.warning) }
            if !report.copies && !report.partial {
                Text(tr("本轮未开启检查点，仅记录文件列表。")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(report.changes.prefix(limit)) { item in
                HStack {
                    Image(systemName: item.kind == "added" ? "plus" : item.kind == "deleted" ? "minus" : "pencil")
                    Text(verbatim: item.path).truncationMode(.middle).lineLimit(1).help(item.path)
                    Spacer()
                    if item.comparable {
                        Button(tr("对比")) { comparison = item }.buttonStyle(.link)
                    }
                    if restored.contains(item.path) { Text(tr("已恢复")) }
                    else if report.canRestore(item) {
                        Button(tr("恢复…")) { pending = item }.disabled(busy)
                    }
                }
            }
            if report.changes.count > limit {
                Button(tr("显示更多文件")) { limit += 30 }.buttonStyle(.link)
            }
            if report.copies && report.changes.contains(where: { !$0.comparable }) {
                Text(tr("部分文件缺少完整文本快照，无法对比。")).font(.caption).foregroundStyle(.secondary)
            }
            if busy && report.copies {
                Text(tr("请先结束运行中的任务并保存文件草稿，再恢复。")).foregroundStyle(.secondary)
            }
            if let issue { Text(issue).foregroundStyle(.red) }
        }.padding(.vertical, 6)
        .inkSheet(item: $comparison) { item in
            TurnComparison(item: item, compact: compact) { comparison = nil }
        }
        .inkSheet(item: $pending) { item in
            ActionDialog(title: tr("恢复这个文件？"), symbol: "clock.arrow.circlepath",
                         confirm: tr("确认恢复"), destructive: true, compact: compact, action: {
                pending = nil
                guard !busy else { return }
                do {
                    try report.restore(item, root: root)
                    restored.insert(item.path)
                    issue = nil
                    NotificationCenter.default.post(name: .fileRestored, object: root)
                } catch { issue = error.localizedDescription }
            }) {
                Text(verbatim: item.path).font(.headline)
                Text(item.kind == "added" ? tr("本轮新增的文件将移到废纸篓。") : tr("恢复到任务开始前的内容。后续已修改的文件不会被覆盖。"))
                if let text = item.original { DialogDetail(String(text.prefix(1800))) }
            }
        }
    }
}

extension Notification.Name {
    static let reportsCleared = Notification.Name("MowenReportsCleared")
    static let fileRestored = Notification.Name("MowenFileRestored")
}

struct ProjectCheckpoints: View {
    let project: LocalProject
    let runtime: PiRuntime
    let compact: Bool
    let chat: Conversation
    let busy: Bool
    @State private var clearing = false
    @State private var confirmClear = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inkPalette) private var palette
    @State private var checkpoints = false
    @State private var error: String?
    private var folder: URL { TurnReport.folder(runtime, project: project.id) }
    private var flag: URL {
        folder.appendingPathComponent(chat.worktree.map { "enabled-" + $0.id.uuidString.lowercased() } ?? "enabled")
    }
    private var root: URL { URL(fileURLWithPath: chat.workspace ?? project.directory, isDirectory: true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: tr("任务检查点"), symbol: "clock.arrow.circlepath", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(verbatim: chat.worktree?.initialBranch ?? project.name).font(.headline).lineLimit(1).help(root.path)
            Toggle(isOn: Binding(get: { checkpoints }, set: change)) {
                Text(tr("保存当前工作目录的任务检查点")).frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.switch).controlSize(.small).tint(palette.accent)
            Text(tr("默认关闭。开启后保存变动前后的文本，每份最多 512 KB，每轮合计最多 8 MB。优先保留恢复所需的原文。"))
                .font(.caption).foregroundStyle(palette.muted)
            Button(tr("清除本项目的变化记录和检查点…")) { confirmClear = true }
                .buttonStyle(.link).disabled(busy || clearing)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : 454)
        .inkConfirmation(tr("清除文件变化记录？"), isPresented: $confirmClear, symbol: "trash",
                         confirm: tr("清除"), destructive: true, compact: compact,
                         message: tr("将永久删除本项目的变化记录与检查点，不影响项目文件和对话。")) {
            guard !busy else { return }
            clearing = true
            let directory = folder
            Task {
                defer { clearing = false }
                do {
                    try await Task.detached(priority: .utility) { try TurnReport.clear(in: directory) }.value
                    NotificationCenter.default.post(name: .reportsCleared, object: directory)
                    error = nil
                } catch { self.error = error.localizedDescription }
            }
        }
        .onAppear {
            if let id = try? TurnReport.folderID(root) { checkpoints = (try? String(contentsOf: flag)) == id }
        }
    }

    private func prepare() throws {
        guard folder.resolvingSymlinksInPath().path == folder.path else { throw SetupError("工作目录已失效，请重新选择。") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    private func change(_ enabled: Bool) {
        do {
            try prepare()
            if enabled {
                let id = try TurnReport.folderID(root)
                guard chat.worktree == nil || (try? runtime.workspace(for: chat)) != nil else {
                    throw SetupError("工作树已被替换，请检查目录。")
                }
                try id.write(to: flag, atomically: true, encoding: .utf8)
            }
            else { try FileManager.default.removeItem(at: flag) }
            checkpoints = enabled
        } catch { self.error = error.localizedDescription }
    }
}
