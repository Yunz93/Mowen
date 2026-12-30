// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

private struct DeliveryBusyKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var deliveryBusy: Bool {
        get { self[DeliveryBusyKey.self] }
        set { self[DeliveryBusyKey.self] = newValue }
    }
}

struct DeliverySheet: View {
    let store: ChatStore
    let chat: Conversation
    let run: ProjectRun
    let project: LocalProject?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deliveryBusy) private var busy
    @State private var patch: Delivery?
    @State private var selection = Set<String>()
    @State private var comparison: TurnReport.Change?
    @State private var pending: Destination?
    @State private var working = false
    @State private var issue: String?
    @State private var applied: URL?
    @State private var exported: URL?
    private enum Destination: String, Identifiable {
        case root = "应用到项目"
        case branch = "应用到新分支"
        var id: String { rawValue }
    }

    private var blocked: Bool {
        working || busy || store.library.selected != chat.id || store.library.currentProject != project ||
        !store.workspaceRuns(for: chat).isEmpty ||
        store.library.current.group?.projects?.first(where: { $0.id == run.id }) != run
    }
    private var branch: URL {
        store.installer.parent.resolvingSymlinksInPath().appendingPathComponent("Deliveries/\(run.id.uuidString)/v\(run.plan)", isDirectory: true)
    }
    private func report(_ patch: Delivery, _ project: LocalProject) -> URL {
        TurnReport.folder(store.installer, project: project.id)
            .appendingPathComponent(patch.id.uuidString.lowercased() + ".json")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("交付差异 · v\(run.plan)").font(.title3.bold())
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("关闭") { dismiss() }.disabled(working).keyboardShortcut(.cancelAction)
            }
            if let patch {
                Text("仅列出任务修改的文件。重命名会同时处理新旧路径。选取部分任务后，原检查结果不再代表所选组合。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if patch.items.isEmpty { Text("没有文件差异。") }
                        ForEach(patch.items) { item in
                            HStack(alignment: .top) {
                                Toggle(item.id, isOn: Binding(get: { selection.contains(item.id) }, set: {
                                    if $0 { selection.insert(item.id) } else { selection.remove(item.id) }
                                })).toggleStyle(.checkbox).disabled(working)
                                VStack(spacing: 6) {
                                    ForEach(item.changes) { file in
                                        HStack {
                                            Text(file.kind == "added" ? "新增" : file.kind == "deleted" ? "删除" : "修改")
                                                .foregroundStyle(.secondary)
                                            Text(verbatim: file.path).truncationMode(.middle).lineLimit(1).help(file.path)
                                            Spacer()
                                            Button("对比") { comparison = file }.buttonStyle(.link)
                                        }
                                    }
                                }
                            }
                            Divider()
                        }
                        if let applied, let project {
                            Button("打开应用目录") { NSWorkspace.shared.open(applied) }
                            DisclosureGroup("查看检查点与逐项撤销") {
                                TurnChanges(folder: report(patch, project).deletingLastPathComponent(),
                                            root: applied, reply: patch.id, compact: false, busy: blocked || !project.trusted)
                            }
                        }
                    }.padding(4)
                }
                if let exported { Button("打开导出目录") { NSWorkspace.shared.open(exported) } }
                if applied == nil {
                    Text(run.phase != "accepted" ? "验收后可应用到可信项目。" :
                         project?.trusted != true ? "需要关联可信项目才能应用。" :
                         blocked ? "项目忙碌、有未保存的修改或版本已变更。" : project?.directory ?? "")
                        .foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
                HStack {
                    Button("导出所选文件…") { export(patch) }
                        .disabled(working || !patch.items.contains { selection.contains($0.id) && $0.changes.contains { $0.result != nil } })
                        .help("另存到新目录，仅包含所选结果，不执行删除。")
                    Spacer()
                    if applied == nil {
                        HStack {
                            if !run.input.base.isEmpty { Button("应用到新分支…") { pending = .branch } }
                            Button("应用到项目…") { pending = .root }
                        }.disabled(blocked || selection.isEmpty || run.phase != "accepted" || project?.trusted != true)
                    }
                }
            }
            if let issue { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
        }
        .padding(20).frame(width: 590, height: 455)
        .interactiveDismissDisabled(working)
        .onAppear {
            do {
                let value = try Delivery(run: run)
                patch = value
                selection = Set(value.items.map(\.id))
                if let project { locate(value, project) }
            } catch { issue = error.localizedDescription }
        }
        .inkSheet(item: $comparison) { item in
            TurnComparison(item: item, compact: false) { comparison = nil }
        }
        .alert(item: $pending) { target in
            let location = target == .branch ? branch.path : project?.directory ?? ""
            return Alert(title: Text(target.rawValue + "？"),
                         message: Text("将写入所选 \(selection.count) 项任务的变更，包括勾选的删除操作。保留本地检查点，不提交或推送。\n" + location),
                         primaryButton: .destructive(Text("确认应用")) { apply(target) }, secondaryButton: .cancel(Text("取消")))
        }
    }

    private func locate(_ value: Delivery, _ project: LocalProject) {
        let file = report(value, project)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let root = URL(fileURLWithPath: project.directory, isDirectory: true)
        if let snapshot = try? TurnReport.read(file),
           let match = [root, branch].first(where: { (try? TurnReport.folderID($0)) == snapshot.identity }) {
            applied = match
        } else { issue = "已有检查点，目标目录已变化，请人工核对。" }
    }

    private func apply(_ destination: Destination) {
        guard !blocked, let patch, let project else { issue = "项目状态已变化，请重新核对。"; return }
        let file = report(patch, project)
        let tree = destination == .branch ? branch : nil
        let ids = selection
        working = true
        issue = nil
        Task {
            defer { working = false }
            do {
                try await Task.detached {
                    try patch.apply(ids, to: project, checkpoint: file, branch: tree)
                }.value
            } catch { issue = error.localizedDescription }
            locate(patch, project)
        }
    }

    private func export(_ patch: Delivery) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "另存到新目录，仅导出所选结果，不执行删除。"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let destination = folder.resolvingSymlinksInPath().appendingPathComponent("墨问交付-v\(run.plan)-\(UUID().uuidString.prefix(8))")
        let ids = selection
        working = true
        issue = nil
        Task {
            defer { working = false }
            do {
                try await Task.detached { try patch.export(ids, to: destination) }.value
                exported = destination
            } catch { issue = error.localizedDescription }
        }
    }
}
