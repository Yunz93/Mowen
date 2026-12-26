import ChatCore
import SwiftUI

struct InspectorGit: View {
    let git: WorkspaceGit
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(summary?.branch ?? "Git", systemImage: "arrow.triangle.branch")
                        .font(.inkTitle(13)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    IconControl(symbol: "arrow.clockwise", title: "刷新 Git 状态", size: 26) { refresh() }
                }
                if let error { Text(error).font(.callout).foregroundStyle(.red) }
                ReviewPanel(review: review, insert: insert)
                if let summary {
                    Text(summary.remote.isEmpty ? "尚未设置 origin" : summary.remote)
                        .font(.caption).foregroundStyle(palette.muted).textSelection(.enabled)
                    if summary.changes.isEmpty {
                        Label("工作区干净", systemImage: "checkmark.circle").foregroundStyle(palette.muted)
                        if !summary.remote.isEmpty { Button("推送…") { pending = .push } }
                    } else {
                        HStack {
                            Text("未提交 · \(summary.changes.count)").font(.inkTitle(13))
                            Spacer()
                            Button("全部撤销…") { pending = .restore(summary.changes) }
                        }
                        LazyVStack(spacing: 0) {
                            ForEach(summary.changes) { change in
                                HStack {
                                    Button {
                                        expanded = expanded == change ? nil : change
                                    } label: {
                                        HStack(spacing: 7) {
                                            Image(systemName: expanded == change ? "chevron.down" : "chevron.right").font(.caption)
                                            Text(change.untracked ? "新" : change.status.trimmingCharacters(in: .whitespaces))
                                                .font(.caption.bold()).foregroundStyle(palette.accent)
                                            Text(verbatim: change.path).lineLimit(1).truncationMode(.middle)
                                            Spacer()
                                        }.frame(minHeight: 32).contentShape(Rectangle())
                                    }.buttonStyle(.plain).help(change.path)
                                    let viewed = review.viewed.contains(change.path)
                                    IconControl(symbol: viewed ? "checkmark.circle.fill" : "circle",
                                                title: viewed ? "标记为未查看" : "标记为已查看", size: 25) {
                                        if viewed { review.viewed.remove(change.path) } else { review.viewed.insert(change.path) }
                                    }.foregroundStyle(viewed ? palette.accent : palette.muted)
                                    IconControl(symbol: "arrow.uturn.backward", title: "撤销此文件…", size: 25) {
                                        pending = .restore([change])
                                    }
                                }
                                if expanded == change { GitDiffView(git: git, change: change, review: review) }
                                InkRule()
                            }
                        }
                        TextField("提交说明", text: $message, axis: .vertical).lineLimit(2...5).inkField()
                        HStack {
                            Button("提交…") { pending = .commit(message, push: false) }.buttonStyle(.borderedProminent)
                            if !summary.remote.isEmpty {
                                Button("提交并推送…") { pending = .commit(message, push: true) }
                            }
                        }.disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else if loaded && error == nil {
                    Text("当前文件夹没有 Git 仓库。").foregroundStyle(palette.muted)
                    Button("初始化仓库…") { pending = .initialize }
                }
            }.padding(InkLayout.inset).disabled(busy)
        }
        .onAppear { refresh() }
        .alert("确认 Git 操作", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
               presenting: pending) { action in
            Button("取消", role: .cancel) {}
            if case .restore = action {
                Button("撤销改动", role: .destructive) { refresh(action) }
            } else {
                Button("确认") { refresh(action) }
            }
        } message: { action in Text(verbatim: git.root.path + "\n" + warning(action)) }
    }

    private func warning(_ action: WorkspaceGit.Action) -> String {
        let target = (summary?.remote ?? "") + " · " + (summary?.branch ?? "")
        switch action {
        case .restore(let files):
            return "撤销 " + (files.count == 1 ? files[0].path : "全部 \(files.count) 项改动") +
                "？已跟踪文件的未提交修改将丢失，新文件移到废纸篓。"
        case .initialize: return "在此目录初始化 Git 仓库？"
        case .push: return "将本地提交推送到 " + target + "？"
        case .commit(let title, let push):
            return "暂存并提交全部 \(summary?.changes.count ?? 0) 项改动，包含未跟踪文件。" +
                (push ? "随后推送到 " + target + "。" : "") + "\n" + title
        }
    }

    private func refresh(_ action: WorkspaceGit.Action? = nil) {
        guard !busy else { return }
        busy = true
        expanded = nil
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
            if loaded { review.viewed.removeAll() }
            summary = result.0
            error = result.1
            if case .commit = action, error == nil { message = "" }
            loaded = true
            busy = false
        }
    }
}
