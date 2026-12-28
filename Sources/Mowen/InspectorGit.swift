// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct InspectorGit: View {
    let git: WorkspaceGit
    let revision: UUID
    @ObservedObject var review: ReviewSession
    let insert: (String) -> Void
    @Environment(\.inkPalette) private var palette
    @State private var pending: WorkspaceGit.Action?
    @State private var editingOrigin = false
    @State private var needsRefresh = false
    @State private var parent: URL?
    @State private var useParent = false
    @StateObject private var parentReview = ReviewSession()

    var body: some View {
        if useParent, let parent {
            VStack(alignment: .leading) {
                Button(tr("返回项目目录")) { useParent = false; refresh() }.buttonStyle(.link)
                Text(tr("Git 操作范围：%@", parent.path)).font(.caption).foregroundStyle(palette.warning)
                ParentRepository(root: parent, revision: revision, review: parentReview, insert: insert)
            }.padding(.top, 8)
        } else { content }
    }

    private var content: some View {
        let summary = review.summary
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(summary?.displayBranch ?? "Git", systemImage: "arrow.triangle.branch")
                        .font(.inkTitle(13)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if review.busy { ProgressView().controlSize(.small) }
                    IconControl(symbol: "arrow.clockwise", title: tr("刷新 Git 状态"), size: 26) { refresh() }
                }
                if let error = review.error { Text(error).font(.callout).foregroundStyle(.red) }
                ReviewPanel(review: review, insert: insert)
                if let summary {
                    remoteRow(summary.origin)
                    if summary.changes.isEmpty {
                        Label(tr("工作区干净"), systemImage: "checkmark.circle").foregroundStyle(palette.muted)
                        if !summary.origin.pushAddresses.isEmpty { Button(tr("推送…")) { pending = .push } }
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
                                        review.expanded = review.expanded == change ? nil : change
                                    } label: {
                                        HStack(spacing: 7) {
                                            Image(systemName: review.expanded == change ? "chevron.down" : "chevron.right").font(.caption)
                                            Text(change.recreated ? tr("重建") : change.untracked ? tr("新") : change.status.trimmingCharacters(in: .whitespaces))
                                                .font(.caption.bold()).foregroundStyle(palette.accent)
                                            Text(verbatim: change.path).lineLimit(1).truncationMode(.middle)
                                            Spacer()
                                        }.frame(minHeight: 32).contentShape(Rectangle())
                                    }.buttonStyle(.plain).help(change.path)
                                    if change.unstaged && !change.path.hasSuffix("/") {
                                        IconControl(symbol: "plus.circle", title: tr("暂存文件"), size: 25) {
                                            refresh(index: .file(change, stage: true))
                                        }
                                    }
                                    if change.staged {
                                        IconControl(symbol: "minus.circle", title: tr("取消暂存文件"), size: 25) {
                                            refresh(index: .file(change, stage: false))
                                        }
                                    }
                                    let viewed = review.viewed.contains(change.path)
                                    IconControl(symbol: viewed ? "checkmark.circle.fill" : "circle",
                                                title: viewed ? tr("标记为未查看") : tr("标记为已查看"), size: 25) {
                                        if viewed { review.viewed.remove(change.path) } else { review.viewed.insert(change.path) }
                                    }.foregroundStyle(viewed ? palette.accent : palette.muted)
                                    IconControl(symbol: "arrow.uturn.backward", title: tr("撤销此文件…"), size: 25) {
                                        pending = .restore([change])
                                    }
                                }
                                if review.expanded == change {
                                    GitDiffView(git: git, change: change, review: review) { refresh(index: .hunk(change, $0)) }
                                        .id(review.diffVersion)
                                }
                                InkRule()
                            }
                        }
                        let count = summary.changes.filter(\.staged).count
                        let conflicts = summary.changes.contains(where: \.conflicted)
                        Text(conflicts ? tr("请在终端处理冲突、目录或子模块。") :
                                count == 0 ? tr("点 ＋ 暂存文件，或展开差异选择片段。") : tr("仅提交已暂存的 %@ 个文件", String(count)))
                            .font(.caption).foregroundStyle(palette.muted)
                        TextField(tr("提交说明"), text: $review.message, axis: .vertical).lineLimit(2...5).inkField()
                        HStack {
                            Button(tr("提交…")) { pending = .commit(review.message, push: false) }.buttonStyle(.borderedProminent)
                            if !summary.origin.pushAddresses.isEmpty {
                                Button(tr("提交并推送…")) { pending = .commit(review.message, push: true) }
                            }
                        }.disabled(count == 0 || conflicts || review.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else if review.loaded && review.error == nil {
                    if let parent {
                        Text(tr("当前项目位于已有仓库内。"))
                        Text(verbatim: parent.path).font(.caption).textSelection(.enabled)
                        Button(tr("查看整个仓库")) { useParent = true }
                    } else {
                        Text(tr("当前文件夹没有 Git 仓库。")).foregroundStyle(palette.muted)
                        Button(tr("初始化仓库…")) { pending = .initialize }
                    }
                }
            }.padding(InkLayout.inset).disabled(review.busy)
        }
        .onAppear { refresh() }
        .onChange(of: revision) {
            needsRefresh = true
            refreshIfReady()
        }
        .onChange(of: review.busy || pending != nil) { refreshIfReady() }
        .inkSheet(isPresented: $editingOrigin, onDismiss: {
            needsRefresh = true
            refreshIfReady()
        }) {
            if let summary {
                GitOriginEditor(git: git, origin: summary.origin)
            }
        }
        .inkSheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            if let action = pending {
                GitConfirmation(action: action, root: git.root, summary: summary) {
                    pending = nil
                    refresh(action)
                }
            }
        }
    }

    private func remoteRow(_ origin: GitOrigin) -> some View {
        Button { editingOrigin = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "network").foregroundStyle(palette.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("origin").font(.inkCode(12))
                    Text(verbatim: origin.address.isEmpty ? tr("设置远端地址") : origin.address)
                        .font(.caption).foregroundStyle(origin.address.isEmpty ? palette.accent : palette.muted)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Image(systemName: origin.address.isEmpty ? "plus" : "pencil").foregroundStyle(palette.muted)
            }.padding(10).inkSurface(10).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !origin.address.isEmpty {
                Button(tr("复制远端地址")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(origin.address, forType: .string)
                }
            }
        }
        .help(origin.address.isEmpty ? tr("设置远端地址") : origin.address)
        .accessibilityHint(tr("设置远端地址"))
    }

    // A confirmation must continue to refer to the exact summary the user saw.
    private func refreshIfReady() {
        guard needsRefresh, !review.busy, pending == nil, !editingOrigin else { return }
        needsRefresh = false
        refresh()
    }

    private func refresh(_ action: WorkspaceGit.Action? = nil, index: WorkspaceGit.IndexEdit? = nil) {
        guard !review.busy else { return }
        review.busy = true
        review.error = nil
        Task {
            let previous = review.summary
            let result = await Task.detached { [git] in
                var failure: String?
                if let index, let previous {
                    do { try git.updateIndex(index, expected: previous) }
                    catch { failure = error.localizedDescription }
                } else if let action {
                    do { try git.apply(action, expected: previous) }
                    catch { failure = error.localizedDescription }
                }
                do { return (try git.summary(), failure) }
                catch { return (nil, error.localizedDescription) }
            }.value
            parent = result.0 == nil ? git.enclosingRepository : nil
            review.update(result.0)
            review.error = result.1
            if case .commit(let submitted, _) = action, review.error == nil, review.message == submitted {
                review.message = ""
            }
            review.busy = false
        }
    }
}

private struct ParentRepository: View {
    let root: URL
    let revision: UUID
    let review: ReviewSession
    let insert: (String) -> Void

    var body: some View {
        AnyView(InspectorGit(git: WorkspaceGit(root: root), revision: revision, review: review, insert: insert))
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
                    if prompt.push {
                        ForEach(summary.origin.pushAddresses.indices, id: \.self) { index in
                            detail("network", summary.origin.pushAddresses[index])
                        }
                    }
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
            let staged = changes.filter(\.staged)
            message = tr("仅提交已暂存的 %@ 个文件", String(staged.count)) + (publish ? "\n" + tr("随后推送到上方远端仓库。") : "")
            detail = ([text] + staged.map { $0.path }).joined(separator: "\n")
        }
    }
}
