import ChatCore
import SwiftUI

struct TurnChanges: View {
    let folder: URL
    let root: URL
    let reply: UUID
    let compact: Bool
    let busy: Bool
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
            if available {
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
        }
    }

    private func details(_ report: TurnReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("包含同期手动修改。忽略隐藏项、依赖和敏感路径。")).foregroundStyle(.secondary)
            if report.partial { Text(tr("扫描不完整，仅展示部分变化，已禁用恢复。")).foregroundStyle(.orange) }
            ForEach(report.changes.prefix(limit)) { item in
                HStack {
                    Image(systemName: item.kind == "added" ? "plus" : item.kind == "deleted" ? "minus" : "pencil")
                    Text(verbatim: item.path).truncationMode(.middle).lineLimit(1).help(item.path)
                    Spacer()
                    if restored.contains(item.path) { Text(tr("已恢复")) }
                    else if report.canRestore(item) {
                        Button(tr("恢复…")) { pending = item }.disabled(busy)
                    }
                }
            }
            if report.changes.count > limit {
                Button(tr("显示更多文件")) { limit += 30 }.buttonStyle(.link)
            }
            if busy && report.copies {
                Text(tr("请先结束运行中的任务并保存文件草稿，再恢复。")).foregroundStyle(.secondary)
            }
            if let issue { Text(issue).foregroundStyle(.red) }
        }.padding(.vertical, 6)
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

struct ProjectActions: View {
    let project: LocalProject
    let runtime: PiRuntime
    let compact: Bool
    let busy: Bool
    let insert: (String) -> Void
    @State private var clearing = false
    @State private var confirmClear = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inkPalette) private var palette
    @State private var checkpoints = false
    @State private var custom = ""
    @State private var error: String?
    private var folder: URL { TurnReport.folder(runtime, project: project.id) }
    private var flag: URL { folder.appendingPathComponent("enabled") }
    private var actions: URL { folder.appendingPathComponent("actions.txt") }
    private var root: URL { URL(fileURLWithPath: project.directory, isDirectory: true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: tr("项目常用操作"), symbol: "bolt", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(verbatim: project.name).font(.headline).lineLimit(1)
            Toggle(tr("保存本项目的任务检查点"), isOn: Binding(get: { checkpoints }, set: change))
            Text(tr("默认关闭。开启后将变动前的普通文本保存在本机，每个文件最多 512 KB，每轮最多 8 MB。关闭后不再保存新副本。"))
                .font(.caption).foregroundStyle(palette.muted)
            Button(tr("清除本项目的变化记录和检查点…")) { confirmClear = true }
                .buttonStyle(.link).disabled(busy || clearing)
            Divider()
            Text(tr("常用命令会填入输入框，发送前可以修改。")).font(.callout)
            HStack {
                ForEach([tr("构建项目"), tr("运行测试"), tr("启动项目")], id: \.self) { item in
                    Button(item) { choose(item) }
                }
            }
            TextField(tr("自定义命令，每行一条"), text: $custom, axis: .vertical)
                .lineLimit(2...4).inkField()
            HStack {
                Menu(tr("使用命令")) {
                    ForEach(Array(custom.split(separator: "\n").prefix(12).enumerated()), id: \.offset) { _, line in
                        Button(String(line)) { choose(String(line)) }
                    }
                }.disabled(custom.isEmpty)
                Button(tr("保存")) { save() }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : 454)
        .background(palette.canvas)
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
            custom = (try? String(contentsOf: actions)) ?? ""
        }
    }

    private func choose(_ value: String) { dismiss(); insert(value) }
    private func prepare() throws {
        guard folder.resolvingSymlinksInPath().path == folder.path else { throw SetupError("工作目录已失效，请重新选择。") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    private func save() {
        do { try prepare(); try custom.write(to: actions, atomically: true, encoding: .utf8); dismiss() }
        catch { self.error = error.localizedDescription }
    }
    private func change(_ enabled: Bool) {
        do {
            try prepare()
            if enabled { try TurnReport.folderID(root).write(to: flag, atomically: true, encoding: .utf8) }
            else { try FileManager.default.removeItem(at: flag) }
            checkpoints = enabled
        } catch { self.error = error.localizedDescription }
    }
}
