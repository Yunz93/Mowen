// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct GitDiffView: View {
    let git: WorkspaceGit
    let change: GitChange
    @ObservedObject var review: ReviewSession
    let updateIndex: (GitDiff.Hunk) -> Void
    @Environment(\.inkPalette) private var palette
    @State private var diffs: [GitDiff]?
    @State private var failure: String?
    @State private var selected = 0
    @State private var enlarged = false

    var body: some View {
        Group {
            if let failure {
                Text(failure).foregroundStyle(.red)
            } else if let diffs {
                if diffs.isEmpty {
                    Text(tr("没有文件差异。")).foregroundStyle(palette.muted)
                } else {
                    review(diffs, large: false)
                        .inkSheet(isPresented: $enlarged) {
                            let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1100, height: 800)
                            review(diffs, large: true)
                                .padding(18)
                                .frame(width: min(1100, screen.width * 0.86), height: min(740, screen.height * 0.82))
                                .background(palette.canvas)
                                .foregroundStyle(palette.ink)
                        }
                }
            } else {
                ProgressView(tr("正在读取差异…")).controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 10)
        .task(id: [change.id, LanguageSettings.shared.resolved.rawValue]) {
            let result = await Task.detached(priority: .userInitiated) { [git, change] in
                Result { try git.diff(change) }
            }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let value):
                if !value.indices.contains(selected) { selected = 0 }
                failure = nil
                diffs = value
            case .failure(let error): failure = error.localizedDescription
            }
        }
    }

    private func review(_ diffs: [GitDiff], large: Bool) -> some View {
        VStack(spacing: large ? 12 : 5) {
            HStack(spacing: 8) {
                if large {
                    Text(verbatim: change.path).font(.headline).lineLimit(1).truncationMode(.middle)
                        .help(change.path)
                    Spacer()
                }
                if diffs.count > 1 {
                    InkChoice(title: tr("差异范围"), selection: $selected, options: Array(diffs.indices),
                              segmented: true, compact: true) { tr(diffs[$0].source.rawValue) }
                }
                Text(version(diffs[selected].source)).font(.caption).foregroundStyle(palette.muted)
                if !large { Spacer(minLength: 0) }
                if large {
                    IconControl(symbol: "xmark", title: tr("关闭对比"), size: 28) { enlarged = false }
                        .keyboardShortcut(.cancelAction)
                } else {
                    IconControl(symbol: "arrow.up.left.and.arrow.down.right", title: tr("放大对比"), size: 24) {
                        enlarged = true
                    }
                }
            }
            SplitDiff(diff: diffs[selected], large: large, path: change.path, review: review) { hunk in
                enlarged = false
                updateIndex(hunk)
            }
                .id(selected)
                .frame(height: large ? nil : min(325, 38 + CGFloat(diffs[selected].rows.count) * 26))
        }
    }

    private func version(_ source: GitDiff.Source) -> String {
        switch source {
        case .staged: return tr("HEAD → 暂存区")
        case .working: return tr("暂存区 → 工作区")
        case .untracked: return tr("新文件")
        }
    }
}

struct SplitDiff: View {
    let diff: GitDiff
    let large: Bool
    let path: String
    @ObservedObject var review: ReviewSession
    var readOnly = false
    var updateIndex: ((GitDiff.Hunk) -> Void)? = nil
    @State private var comment: ReviewNote?
    @Environment(\.inkPalette) private var palette

    private var rowHeight: CGFloat { large ? 25 : 22 }
    private var fontSize: CGFloat { large ? 13 : 11 }
    private var minus: Color { palette.dark ? Color(red: 1, green: 0.63, blue: 0.62) : Color(red: 0.67, green: 0.20, blue: 0.19) }
    private var plus: Color { palette.dark ? Color(red: 0.52, green: 0.86, blue: 0.67) : Color(red: 0.08, green: 0.42, blue: 0.26) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                heading(tr("修改前"), count: diff.removed, left: true)
                heading(tr("修改后"), count: diff.added, left: false)
            }.frame(height: large ? 38 : 30)
                .overlay { rule }
            InkRule()
            // Both sides of a row share a single vertical scroll position, even when text wraps.
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(diff.rows.indices, id: \.self) { index in
                        switch diff.rows[index] {
                        case .range(let before, let after):
                            HStack(spacing: 0) {
                                range(before)
                                range(after)
                                if let updateIndex, let hunk = diff.hunks[index] {
                                    Button(hunk.staged ? tr("取消暂存片段") : tr("暂存片段")) { updateIndex(hunk) }
                                        .buttonStyle(.link).font(.caption).padding(.trailing, 6)
                                }
                            }.background(palette.ink.opacity(0.045), in: Rectangle())
                        case .context(let left, let right): pair(left, right, changed: false)
                        case .change(let left, let right): pair(left, right, changed: true)
                        case .notice(let message):
                            Text(message).font(.callout).foregroundStyle(palette.muted)
                                .frame(maxWidth: .infinity).padding(10).background(palette.paper, in: Rectangle())
                        }
                    }
                }
            }
        }
        .inkSheet(item: $comment) { note in
            ReviewEditor(note: note) { review.notes.append($0) }
        }
        .clipShape(RoundedRectangle(cornerRadius: InkLayout.panelRadius, style: .continuous))
        .inkSurface()
    }

    private func heading(_ label: String, count: Int, left: Bool) -> some View {
        HStack {
            Text(label).font(.system(size: large ? 13 : 12, weight: .medium))
            Spacer()
            if count > 0 {
                Text((left ? "−" : "+") + String(count)).font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(left ? minus : plus)
            }
        }
        .padding(.horizontal, 11).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var rule: some View { Rectangle().fill(palette.rule).frame(width: 1).allowsHitTesting(false) }

    private func range(_ label: String) -> some View {
        Text(label).font(.system(size: large ? 11 : 10)).foregroundStyle(palette.muted)
            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
    }

    private func pair(_ left: GitDiff.Line?, _ right: GitDiff.Line?, changed: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            cell(left, other: changed ? right : nil, before: true, tint: changed ? minus : nil)
            cell(right, other: changed ? left : nil, before: false, tint: changed ? plus : nil)
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay { rule }
    }

    private func cell(_ line: GitDiff.Line?, other: GitDiff.Line?, before: Bool, tint: Color?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let line {
                let note = ReviewNote(path: path, source: diff.source, before: before, line: line)
                Button { comment = note } label: {
                    Text(String(line.number)).font(.inkCode(fontSize - 1))
                    .foregroundStyle(tint ?? palette.muted.opacity(0.78))
                    .frame(width: CGFloat(max(2, diff.digits)) * fontSize * 0.63, alignment: .trailing)
                }.buttonStyle(.plain).disabled(readOnly).help(readOnly ? "" : tr("评论第 %@ 行", String(line.number)))
                    .background(review.notes.contains { $0.location == note.location } ? palette.bubble : .clear)
                palette.highlightedCode(line.text, other: other?.text, tint: tint).font(.inkCode(fontSize))
                    .foregroundStyle(palette.ink).textSelection(.enabled)
                    .inkContextMenu(enabled: !readOnly) {
                        [.init(tr("添加行评论…"), symbol: "text.bubble") { comment = note }]
                    }
                if line.noNewline {
                    Image(systemName: "return.left").font(.caption2).foregroundStyle(palette.muted)
                        .help(tr("文件末尾没有换行符")).accessibilityLabel(tr("文件末尾没有换行符"))
                }
            }
        }
        .padding(.horizontal, 5).padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: .infinity, alignment: .topLeading)
        // Only the outer panel rounds its corners. Adjacent rows form a continuous block.
        .background(line == nil ? palette.ink.opacity(0.03) : (tint?.opacity(palette.dark ? 0.16 : 0.095) ?? .clear),
                    in: Rectangle())
    }
}

extension Palette {
    private static let keywords: Set<String> = [
        "let", "var", "func", "struct", "class", "enum", "private", "public", "import",
        "if", "else", "return", "for", "in", "true", "false", "nil", "def", "async",
        "await", "function", "const", "export", "from", "fn", "pub", "use", "self"
    ]

    func highlightedCode(_ text: String, other: String? = nil, tint: Color? = nil) -> Text {
        guard text.utf8.count <= 4096 else { return Text(verbatim: text) }
        let parts = CodeTokens.words(text)
        guard parts.joined().utf8.elementsEqual(text.utf8) else { return Text(verbatim: text) }
        let marked = CodeTokens.changed(parts, from: other)
        var output = AttributedString()
        for (i, part) in parts.enumerated() {
            var span = AttributedString(part)
            if Self.keywords.contains(part) { span.foregroundColor = InkAccent.violet.color(dark: dark) }
            else if part.hasPrefix("//") { span.foregroundColor = muted }
            else if part.first == "\"" || part.first == "'" { span.foregroundColor = InkAccent.pine.color(dark: dark) }
            else if part.first?.isNumber == true { span.foregroundColor = InkAccent.ocean.color(dark: dark) }
            if marked.contains(i) { span.backgroundColor = tint?.opacity(0.21) }
            output += span
        }
        return Text(output)
    }
}
