import ChatCore
import SwiftUI

struct InspectorGit: View {
    let git: WorkspaceGit
    let revision: UUID
    @ObservedObject var review: ReviewSession
    let insert: (String) -> Void
    @Environment(\.inkPalette) private var palette
    @State private var summary: GitSummary?
    @State private var loaded = false
    @State private var busy = false
    @State private var error: String?
    @State private var expanded: GitChange?
    @State private var pending: WorkspaceGit.Action?
    @State private var message = ""
    @State private var needsRefresh = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(summary?.displayBranch ?? "Git", systemImage: "arrow.triangle.branch")
                        .font(.inkTitle(13)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    IconControl(symbol: "arrow.clockwise", title: tr("刷新 Git 状态"), size: 26) { refresh() }
                }
                if let error { Text(error).font(.callout).foregroundStyle(.red) }
                ReviewPanel(review: review, insert: insert)
                if let summary {
                    Text(summary.remote.isEmpty ? tr("尚未设置 origin") : summary.remote)
                        .font(.caption).foregroundStyle(palette.muted).textSelection(.enabled)
                    if summary.changes.isEmpty {
                        Label(tr("工作区干净"), systemImage: "checkmark.circle").foregroundStyle(palette.muted)
                        if !summary.remote.isEmpty { Button(tr("推送…")) { pending = .push } }
                    } else {
                        HStack {
                            Text(tr("未提交 · %@", String(summary.changes.count))).font(.inkTitle(13))
                            Spacer()
                            Button(tr("全部撤销…")) { pending = .restore(summary.changes) }
                        }
                        LazyVStack(spacing: 0) {
                            ForEach(summary.changes) { change in
                                HStack {
                                    Button {
                                        expanded = expanded == change ? nil : change
                                    } label: {
                                        HStack(spacing: 7) {
                                            Image(systemName: expanded == change ? "chevron.down" : "chevron.right").font(.caption)
                                            Text(change.recreated ? tr("重建") : change.untracked ? tr("新") : change.status.trimmingCharacters(in: .whitespaces))
                                                .font(.caption.bold()).foregroundStyle(palette.accent)
                                            Text(verbatim: change.path).lineLimit(1).truncationMode(.middle)
                                            Spacer()
                                        }.frame(minHeight: 32).contentShape(Rectangle())
                                    }.buttonStyle(.plain).help(change.path)
                                    let viewed = review.viewed.contains(change.path)
                                    IconControl(symbol: viewed ? "checkmark.circle.fill" : "circle",
                                                title: viewed ? tr("标记为未查看") : tr("标记为已查看"), size: 25) {
                                        if viewed { review.viewed.remove(change.path) } else { review.viewed.insert(change.path) }
                                    }.foregroundStyle(viewed ? palette.accent : palette.muted)
                                    IconControl(symbol: "arrow.uturn.backward", title: tr("撤销此文件…"), size: 25) {
                                        pending = .restore([change])
                                    }
                                }
                                if expanded == change { GitDiffView(git: git, change: change, review: review) }
                                InkRule()
                            }
                        }
                        TextField(tr("提交说明"), text: $message, axis: .vertical).lineLimit(2...5).inkField()
                        HStack {
                            Button(tr("提交…")) { pending = .commit(message, push: false) }.buttonStyle(.borderedProminent)
                            if !summary.remote.isEmpty {
                                Button(tr("提交并推送…")) { pending = .commit(message, push: true) }
                            }
                        }.disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else if loaded && error == nil {
                    Text(tr("当前文件夹没有 Git 仓库。")).foregroundStyle(palette.muted)
                    Button(tr("初始化仓库…")) { pending = .initialize }
                }
            }.padding(InkLayout.inset).disabled(busy)
        }
        .onAppear { refresh() }
        .onChange(of: revision) {
            needsRefresh = true
            refreshIfReady()
        }
        .onChange(of: busy || pending != nil) { refreshIfReady() }
        .inkSheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            if let action = pending {
                GitConfirmation(action: action, root: git.root, summary: summary) {
                    pending = nil
                    refresh(action)
                }
            }
        }
    }

    // A confirmation must continue to refer to the exact summary the user saw.
    private func refreshIfReady() {
        guard needsRefresh, !busy, pending == nil else { return }
        needsRefresh = false
        refresh(automatic: true)
    }

    private func refresh(_ action: WorkspaceGit.Action? = nil, automatic: Bool = false) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            let previous = summary
            let result = await Task.detached { [git] in
                var failure: String?
                if let action {
                    do { try git.apply(action, expected: previous) }
                    catch { failure = error.localizedDescription }
                }
                do { return (try git.summary(), failure) }
                catch { return (nil, error.localizedDescription) }
            }.value
            if !automatic || previous != result.0 {
                expanded = nil
                if loaded { review.viewed.removeAll() }
            }
            summary = result.0
            error = result.1
            if case .commit = action, error == nil { message = "" }
            loaded = true
            busy = false
        }
    }
}

struct GitConfirmation: View {
    let action: WorkspaceGit.Action
    let root: URL
    let summary: GitSummary?
    let approve: () -> Void
    @Environment(\.inkPalette) private var palette

    var body: some View {
        let prompt = GitPrompt(action, changes: summary?.changes ?? [])
        ActionDialog(title: prompt.title, symbol: prompt.symbol, confirm: prompt.confirm,
                     destructive: prompt.destructive, action: approve) {
            VStack(alignment: .leading, spacing: 8) {
                detail("folder", root.path)
                if let summary {
                    detail("arrow.triangle.branch", summary.displayBranch)
                    if prompt.push { detail("network", summary.remote) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).inkSurface(10)
            Text(prompt.message)
            if let text = prompt.detail {
                DialogDetail(text)
            }
        }
    }

    private func detail(_ icon: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: icon).frame(width: 16).foregroundStyle(palette.muted)
            Text(verbatim: value).textSelection(.enabled)
        }.font(.system(size: 12))
    }
}

struct GitPrompt {
    let title: String
    let symbol: String
    let confirm: String
    let message: String
    var push = false
    var destructive = false
    var detail: String?

    init(_ action: WorkspaceGit.Action, changes: [GitChange]) {
        switch action {
        case .restore(let files):
            title = tr("撤销改动")
            symbol = "arrow.uturn.backward"
            confirm = tr("撤销改动")
            destructive = true
            message = tr("将撤销 %@ 项改动。已跟踪文件的未提交修改将丢失，新文件将移到废纸篓。", String(files.count))
            if files.count == 1 { detail = files[0].path }
        case .initialize:
            title = tr("初始化 Git 仓库")
            symbol = "folder.badge.plus"
            confirm = tr("初始化")
            message = tr("在此目录中创建本地 Git 仓库。")
        case .push:
            title = tr("推送到远端")
            symbol = "arrow.up.circle"
            confirm = tr("推送")
            push = true
            message = tr("将当前分支的本地提交推送到上方远端仓库。")
        case .commit(let text, let publish):
            title = publish ? tr("提交并推送") : tr("提交改动")
            symbol = publish ? "arrow.up.circle" : "checkmark.circle"
            confirm = publish ? tr("提交并推送") : tr("提交")
            push = publish
            let hasNewFiles = changes.contains { $0.untracked || $0.recreated }
            message = tr("将暂存并提交 %@ 项改动", String(changes.count)) + (hasNewFiles ? tr("，包含未跟踪文件。") : tr("。"))
                + (publish ? tr("随后推送到上方远端仓库。") : "")
            detail = text
        }
    }
}
