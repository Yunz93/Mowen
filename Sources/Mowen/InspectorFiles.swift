// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI
import Quartz

@MainActor @Observable
final class FileNavigation {
    var expanded = Set<URL>()
    var drafts: [URL: FileDraft] = [:]
    var opened: [URL] = []
    func open(_ file: URL) {
        if !opened.contains(file) { opened.append(file) }
        selection = file
    }
    func close(_ file: URL) {
        guard drafts[file]?.saving != true else { return }
        drafts[file] = nil
        opened.removeAll { $0 == file }
        if selection == file { selection = opened.last }
    }

    var selection: URL? {
        didSet {
            if let oldValue, oldValue != selection, drafts[oldValue]?.modified == false, drafts[oldValue]?.editing != true {
                drafts[oldValue] = nil
            }
        }
    }
    var filter = ""
    var hidden = false
}

struct InspectorFiles: View {
    let root: URL
    let revision: UUID
    @Bindable var navigation: FileNavigation
    @Environment(\.inkPalette) private var palette
    let attach: (Attachment) -> Void
    @State private var closing: URL?
    @State private var loading = true
    @State private var rows: [URL] = []
    @State private var problem: String?
    @FocusState private var focusedReference: URL?
    @State private var hovered: URL?
    @State private var refresh = UUID()

    private struct Query: Equatable {
        let root: URL
        let expanded: Set<URL>
        let hidden: Bool
        let filter: String
        let refresh: UUID

        func entries() throws -> [URL] {
            if !filter.isEmpty {
                return WorkspaceFiles.paths(at: root, query: filter, includeHidden: hidden)
            }
            var result: [URL] = []
            func visit(_ dir: URL) throws {
                for url in try WorkspaceFiles.children(of: dir, root: root) {
                    if Task.isCancelled { return }
                    if !hidden && url.lastPathComponent.hasPrefix(".") { continue }
                    result.append(url)
                    if expanded.contains(url) && url.hasDirectoryPath { try visit(url) }
                }
            }
            try visit(root)
            return result
        }
    }

    var body: some View {
        let query = Query(root: root, expanded: navigation.expanded, hidden: navigation.hidden, filter: navigation.filter, refresh: refresh)
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                if let selection = navigation.selection {
                    IconControl(symbol: "chevron.left", title: tr("返回"), size: 26) { navigation.selection = nil }
                    Text(selection.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    IconControl(symbol: "arrow.clockwise", title: tr("刷新"), size: 26) { refresh = UUID() }
                    IconControl(symbol: "text.badge.plus", title: tr("引用到对话"), size: 26) { reference(selection) }
                    IconControl(symbol: "folder", title: tr("在访达中显示"), size: 26) {
                        NSWorkspace.shared.activateFileViewerSelecting([selection])
                    }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
                        TextField(tr("搜索工作目录"), text: $navigation.filter)
                    }.inkField()
                    IconControl(symbol: navigation.hidden ? "eye.slash" : "eye", title: tr("切换隐藏文件"), size: 26) { navigation.hidden.toggle() }
                    IconControl(symbol: "arrow.clockwise", title: tr("刷新"), size: 26) { refresh = UUID() }
                }
            }.inspectorBar()
            if !navigation.opened.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(navigation.opened, id: \.self) { file in
                            HStack(spacing: 3) {
                                Button { navigation.selection = file } label: {
                                    Text((navigation.drafts[file]?.modified == true ? "● " : "") + file.lastPathComponent)
                                        .lineLimit(1).frame(maxWidth: 140)
                                }.help(file.path)
                                IconControl(symbol: "xmark", title: tr("关闭"), size: 18) {
                                    if navigation.drafts[file]?.modified == true { closing = file }
                                    else { navigation.close(file) }
                                }.disabled(navigation.drafts[file]?.saving == true)
                            }.padding(.leading, 7).padding(.vertical, 4)
                                .navigationHighlight(selected: navigation.selection == file)
                        }
                    }.font(.caption).buttonStyle(.plain).padding(.horizontal, 8)
                }.frame(height: 32)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red).padding(8) }
            if let selection = navigation.selection {
                FilePreview(root: root, file: selection, refresh: refresh, navigation: navigation)
                    .id(selection)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if loading { ProgressView().controlSize(.small).padding() }
                        else if rows.isEmpty && problem == nil { Text(navigation.filter.isEmpty ? tr("文件夹为空") : tr("没有匹配的文件")).padding() }
                        ForEach(loading ? [] : rows, id: \.self) { url in
                            row(url)
                        }
                        if !navigation.filter.isEmpty && rows.count >= 120 { Text(tr("只显示前 120 项")).font(.caption) }
                    }.padding(.horizontal, 10)
                }
            }
        }
        .inkConfirmation(tr("放弃未保存的修改？"), isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }),
                         symbol: "doc", confirm: tr("放弃修改"), destructive: true,
                         message: closing?.lastPathComponent ?? "") { [closing] in
            if let closing { navigation.close(closing) }
        }
        .onChange(of: navigation.selection) { problem = nil }
        .onChange(of: revision) { refresh = revision }
        .task(id: query) {
            loading = rows.isEmpty || !query.filter.isEmpty
            problem = nil
            defer { if !Task.isCancelled { loading = false } }
            if !query.filter.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            let task = Task.detached(priority: .userInitiated) { try query.entries() }
            do {
                let results = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                if !Task.isCancelled { rows = results; problem = nil }
            } catch { if !Task.isCancelled { rows = []; problem = error.localizedDescription } }
        }
    }

    private func reference(_ url: URL) {
        do {
            if let draft = navigation.drafts[url], draft.modified {
                try WorkspaceFiles.validate(url, root: root)
                attach(try Attachment(name: WorkspaceFiles.relative(url, root: root), text: draft.text))
            } else {
                attach(try WorkspaceFiles.reference(url, root: root))
            }
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    private func row(_ url: URL) -> some View {
        let folder = url.hasDirectoryPath
        let path = WorkspaceFiles.relative(url, root: root)
        let depth = max(0, path.split(separator: "/").count - 1)
        return HStack(spacing: 4) {
            Button {
                if folder {
                    if !navigation.filter.isEmpty {
                        var dir = url
                        while dir.resolvingSymlinksInPath().path != root.resolvingSymlinksInPath().path && dir.path != "/" {
                            navigation.expanded.insert(dir)
                            dir = dir.deletingLastPathComponent()
                        }
                        navigation.filter = ""
                    } else if !navigation.expanded.insert(url).inserted { navigation.expanded.remove(url) }
                } else { navigation.open(url) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: navigation.expanded.contains(url) ? "chevron.down" : "chevron.right")
                        .font(.caption2).frame(width: 10).opacity(folder ? 1 : 0)
                    Image(systemName: folder ? "folder" : "doc.text").foregroundStyle(folder ? palette.accent : palette.muted)
                    Text(navigation.filter.isEmpty ? url.lastPathComponent : path).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if navigation.drafts[url]?.modified == true {
                        Circle().fill(palette.accent).frame(width: 7, height: 7).help(tr("未保存"))
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(path)
            IconControl(symbol: "text.badge.plus", title: folder ? tr("引用目录清单") : tr("引用到对话"), size: 24) { reference(url) }
                .foregroundStyle(palette.muted)
                .focused($focusedReference, equals: url)
                .opacity(hovered == url || focusedReference == url ? 1 : 0)
        }.frame(height: 32).padding(.leading, navigation.filter.isEmpty ? CGFloat(min(10, depth)) * 13 : 0)
            .padding(.horizontal, 4)
            .inkRow(selected: false, hovered: hovered == url)
            .onHover { over in
                if over { hovered = url } else if hovered == url { hovered = nil }
            }
    }
}

struct QuickLookFile: NSViewRepresentable {
    let file: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.previewItem = file as NSURL
        return view
    }
    func updateNSView(_ nsView: QLPreviewView, context: Context) {}
}
