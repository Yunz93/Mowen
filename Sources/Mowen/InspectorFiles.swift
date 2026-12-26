import ChatCore
import SwiftUI
import Quartz

struct InspectorFiles: View {
    let root: URL
    let revision: UUID
    @Environment(\.inkPalette) private var palette
    let attach: (Attachment) -> Void
    @State private var expanded = Set<URL>()
    @State private var rows: [URL] = []
    @State private var selection: URL?
    @State private var problem: String?
    @State private var filter = ""
    @FocusState private var focusedReference: URL?
    @State private var hovered: URL?
    @State private var hidden = false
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
        let query = Query(root: root, expanded: expanded, hidden: hidden, filter: filter, refresh: refresh)
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                if let selection {
                    IconControl(symbol: "chevron.left", title: tr("返回"), size: 26) { self.selection = nil }
                    Text(selection.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    IconControl(symbol: "text.badge.plus", title: tr("引用到对话"), size: 26) { reference(selection) }
                    IconControl(symbol: "folder", title: tr("在访达中显示"), size: 26) {
                        NSWorkspace.shared.activateFileViewerSelecting([selection])
                    }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
                        TextField(tr("搜索工作目录"), text: $filter)
                    }.inkField()
                    IconControl(symbol: hidden ? "eye.slash" : "eye", title: tr("切换隐藏文件"), size: 26) { hidden.toggle() }
                    IconControl(symbol: "arrow.clockwise", title: tr("刷新"), size: 26) { refresh = UUID() }
                }
            }.inspectorBar()
            if let problem { Text(problem).font(.caption).foregroundStyle(.red).padding(8) }
            if let selection {
                FilePreview(root: root, file: selection).id(selection).id(revision)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if rows.isEmpty { Text(filter.isEmpty ? tr("文件夹为空") : tr("没有匹配的文件")).padding() }
                        ForEach(rows, id: \.self) { url in
                            row(url)
                        }
                        if !filter.isEmpty && rows.count >= 120 { Text(tr("只显示前 120 项")).font(.caption) }
                    }.padding(.horizontal, 10)
                }
            }
        }
        .onChange(of: revision) { refresh = revision }
        .task(id: query) {
            if !query.filter.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            let task = Task.detached(priority: .userInitiated) { try query.entries() }
            do {
                let results = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                if !Task.isCancelled { rows = results; problem = nil }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    private func reference(_ url: URL) {
        do { attach(try WorkspaceFiles.reference(url, root: root)); problem = nil }
        catch { problem = error.localizedDescription }
    }

    private func row(_ url: URL) -> some View {
        let folder = url.hasDirectoryPath
        let path = WorkspaceFiles.relative(url, root: root)
        let depth = max(0, path.split(separator: "/").count - 1)
        return HStack(spacing: 4) {
            Button {
                if folder {
                    if !filter.isEmpty {
                        var dir = url
                        while dir.resolvingSymlinksInPath().path != root.resolvingSymlinksInPath().path && dir.path != "/" {
                            expanded.insert(dir)
                            dir = dir.deletingLastPathComponent()
                        }
                        filter = ""
                    } else if !expanded.insert(url).inserted { expanded.remove(url) }
                } else { selection = url }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded.contains(url) ? "chevron.down" : "chevron.right")
                        .font(.caption2).frame(width: 10).opacity(folder ? 1 : 0)
                    Image(systemName: folder ? "folder" : "doc.text").foregroundStyle(folder ? palette.accent : palette.muted)
                    Text(filter.isEmpty ? url.lastPathComponent : path).lineLimit(1).truncationMode(.middle)
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(path)
            IconControl(symbol: "text.badge.plus", title: folder ? tr("引用目录清单") : tr("引用到对话"), size: 24) { reference(url) }
                .foregroundStyle(palette.muted)
                .focused($focusedReference, equals: url)
                .opacity(hovered == url || focusedReference == url ? 1 : 0)
        }.frame(height: 32).padding(.leading, filter.isEmpty ? CGFloat(min(10, depth)) * 13 : 0)
            .padding(.horizontal, 4)
            .inkRow(selected: false, hovered: hovered == url)
            .onHover { over in
                if over { hovered = url } else if hovered == url { hovered = nil }
            }
    }
}

private struct FilePreview: View {
    let root: URL
    let file: URL
    @State private var text: String?
    @State private var error: String?
    @State private var media = false

    var body: some View {
        Group {
            if let text {
                ScrollView {
                    Text(verbatim: text).font(.system(size: 12, design: .monospaced)).lineSpacing(4)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }.background(.background.opacity(0.6))
            } else if media {
                QuickLookFile(file: file)
            } else if let error { Text(error).padding() }
            else { ProgressView() }
        }.task {
            do {
                try WorkspaceFiles.validate(file, root: root)
                if ["jpg","jpeg","png","webp","gif","pdf","mp4","mov","wav","mp3","heic","docx"].contains(file.pathExtension.lowercased()) {
                    media = true
                } else {
                    let data = try WorkspaceFiles.data(file, root: root, limit: 512 * 1024)
                    guard !data.contains(0), let source = String(data: data, encoding: .utf8) else {
                        throw SetupError("此文件不支持文本预览。")
                    }
                    text = source
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct QuickLookFile: NSViewRepresentable {
    let file: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.previewItem = file as NSURL
        return view
    }
    func updateNSView(_ nsView: QLPreviewView, context: Context) {}
}
