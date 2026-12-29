// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

struct MessageMarkdown: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.compact == rhs.compact && lhs.fontSize == rhs.fontSize &&
            lhs.streaming == rhs.streaming && lhs.inTranscript == rhs.inTranscript && lhs.text == rhs.text
    }
    let text: String
    let compact: Bool
    var fontSize = MessageFontSize.automatic

    var streaming = false
    var inTranscript = false
    @State private var rendered: MarkdownSnapshot?

    var body: some View {
        if text.utf8.count < 3072 {
            let blocks = ReplyBlock.parse(text)
            content(blocks)
                .onChange(of: streaming ? text : nil, initial: true) {
                    // Keep the last formatted frame while the first background parse runs.
                    chunks.preview = streaming ? blocks : nil
                }
        } else {
            Group {
                if let rendered { content(rendered.blocks, final: rendered.prefix == text) }
                else if let preview = chunks.preview { rows(preview) }
                else { Text(verbatim: String(text.prefix(800))).textSelection(.enabled) }
            }
            .task(id: streaming ? "" : text) {
                // A new chunk updates the latest buffer without cancelling an in-flight parse.
                let stream = chunks.reset()
                chunks.yield(text)
                for await source in stream {
                    if Task.isCancelled { return }
                    let old = rendered
                    let fresh = await Task.detached(priority: .userInitiated) {
                        MarkdownSnapshot(source, previous: old, streaming: streaming)
                    }.value
                    guard !Task.isCancelled else { return }
                    rendered = fresh
                    chunks.preview = nil
                    if !streaming { return }
                    try? await Task.sleep(for: .milliseconds(80))
                }
            }
            .onChange(of: text) { chunks.yield(text) }
        }
    }

    @State private var chunks = MarkdownBuffer()

    @ViewBuilder private func content(_ blocks: [ReplyBlock], final: Bool = true) -> some View {
        if inTranscript && !streaming && final && Self.shouldDefer(blocks) {
            // Keep the parse and any tool disclosures alive when the rich text leaves the viewport.
            MeasuredHistory { rows(blocks) }
                .id(HistoryLayout(text: text, fontSize: fontSize, compact: compact))
        } else {
            rows(blocks)
        }
    }

    // A visibility observer per short text fragment costs more than leaving it mounted.
    static func shouldDefer(_ blocks: [ReplyBlock]) -> Bool {
        blocks.count >= 8 || blocks.contains { block in
            switch block.content {
            case .code, .table: true
            default: false
            }
        }
    }

    private struct HistoryLayout: Hashable {
        let text: String
        let fontSize: Int
        let compact: Bool
    }

    private func rows(_ blocks: [ReplyBlock]) -> some View {
        let size = MessageFontSize.points(fontSize, compact: compact)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks.indices, id: \.self) { index in
                let block = blocks[index]
                MarkdownRow(block: block, compact: compact, size: size)
                    .padding(.top, index == 0 ? 0 : gap(before: block, after: blocks[index - 1]))
            }
        }
        .textSelection(.enabled)
    }

    private func gap(before block: ReplyBlock, after previous: ReplyBlock) -> CGFloat {
        if block.depth > 0 && previous.depth > 0 { return compact ? 3 : 5 }
        if case .heading = block.content { return compact ? 12 : 16 }
        return compact ? 8 : 10
    }
}

// Retain exact heights instead of estimating them with a lazy stack. Only
// crossing the preload boundary or changing the measured size sends an update.
struct MeasuredHistory<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var distant: CGSize?
    @State private var placeholder: CGSize?

    static func distantSize(_ size: CGSize, viewport: CGRect?, cached: CGSize?) -> CGSize? {
        guard let viewport, viewport.height > 0, size.width > 0, size.height > 0,
              cached == nil || cached?.width == size.width else { return nil }
        // Different unload and restore thresholds avoid churn when reversing direction.
        let margin = max(600, viewport.height * 1.5) + (cached == nil ? viewport.height : 0)
        return viewport.minY > size.height + margin || viewport.maxY < -margin ? size : nil
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if let placeholder, !voiceOver {
                Color.clear.frame(height: placeholder.height)
            } else {
                content()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGSize?.self) { proxy in
            Self.distantSize(proxy.size, viewport: proxy.bounds(of: .scrollView), cached: placeholder)
        } action: { size in
            distant = size
            if size == nil { placeholder = nil }
        }
        .task(id: distant) {
            // Wait for wrapping tables and window resizing to settle before unloading.
            guard let distant, placeholder == nil else { return }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard self.distant == distant, !Task.isCancelled else { return }
            placeholder = distant
        }
    }
}

private struct MarkdownRow: View {
    let block: ReplyBlock
    let compact: Bool
    @Environment(\.inkPalette) private var palette

    let size: CGFloat
    private var step: CGFloat { compact ? 16 : 20 }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if block.depth > 0 {
                marker.frame(minWidth: step - 5, alignment: .trailing)
                    .foregroundStyle(palette.muted)
            }
            content
        }
        .padding(.leading, CGFloat(min(5, max(0, block.depth - 1))) * step)
        .padding(.leading, block.quotes > 0 ? 12 : 0)
        .overlay(alignment: .leading) {
            if block.quotes > 0 {
                Capsule().fill(palette.accent.opacity(0.6)).frame(width: 3)
            }
        }
        .tint(palette.accent)
    }

    @ViewBuilder private var marker: some View {
        switch block.marker {
        case .number(let n): Text(verbatim: "\(n).").font(.system(size: size - 1).monospacedDigit())
        case .bullet: Text(verbatim: "•").font(.system(size: size))
        case .task(let checked):
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(.system(size: size - 1))
                .foregroundStyle(checked ? palette.accent : palette.muted)
                .accessibilityLabel(tr(checked ? "已完成" : "未完成"))
        case nil: Color.clear.frame(width: 1, height: 1)
        }
    }

    @ViewBuilder private var content: some View {
        switch block.content {
        case .body(let text):
            inline(text).font(.system(size: size)).lineSpacing(compact ? 4 : 6)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let text):
            let scale: CGFloat = [1: 1.48, 2: 1.3, 3: 1.16, 4: 1.08][level] ?? 1
            inline(text).font(.inkTitle((size * scale).rounded())).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        case .divider:
            InkRule().padding(.vertical, 4)
        case .code(let language, let text):
            CodePanel(language: language, text: text, compact: compact, size: max(11, size - 2))
        case .table(let table):
            MarkdownTable(columns: table.columns.count, compact: compact, size: size) {
                ForEach(table.rows.indices, id: \.self) { row in
                    ForEach(table.columns.indices, id: \.self) { column in
                        let align = alignment(for: table.columns[column])
                        inline(table.rows[row][column])
                            .font(.system(size: size - 1, weight: row == 0 ? .semibold : .regular))
                            .lineLimit(nil).lineSpacing(3)
                            .multilineTextAlignment(align == .topTrailing ? .trailing : align == .top ? .center : .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, compact ? 9 : 12).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, minHeight: size + 16, maxHeight: .infinity, alignment: align)
                            .background(row == 0 ? palette.bubble : Color.clear, in: Rectangle())
                            .overlay(alignment: .bottom) {
                                if row + 1 < table.rows.count { InkRule() }
                            }
                    }
                }
            }
        }
    }

    private func alignment(for column: PresentationIntent.TableColumn) -> Alignment {
        switch column.alignment {
        case .right: return .topTrailing
        case .center: return .top
        default: return .topLeading
        }
    }

    private func inline(_ text: AttributedString) -> Text {
        var styled = text
        for run in text.runs where run.inlinePresentationIntent?.contains(.code) == true {
            styled[run.range].font = .inkCode(size - 1)
            styled[run.range].backgroundColor = palette.bubble
        }
        return Text(styled)
    }
}

private struct MarkdownTable<Cells: View>: View {
    let columns: Int
    let compact: Bool
    let size: CGFloat
    @ViewBuilder let cells: () -> Cells
    @State private var viewport: CGFloat = 0

    var body: some View {
        ScrollView(.horizontal) {
            MarkdownTableLayout(columns: columns, columnLimit: compact ? 216 : 340,
                                viewport: viewport, readableWidth: max(120, size * 7)) { cells() }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .inkSurface(10)
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { floor($0.size.width) } action: { viewport = $0 }
    }
}

// A horizontal scroll view offers unbounded width. Measure wrapping only
// after the final column widths are known, including padding and inline fonts.
struct MarkdownTableLayout: Layout {
    let columns: Int
    let columnLimit: CGFloat
    let viewport: CGFloat
    let readableWidth: CGFloat

    // Keep short columns intact. Only shrink if the whole table can fit
    // without forcing long paragraphs into very narrow columns.
    func fittedWidths(_ widths: [CGFloat]) -> [CGFloat] {
        let excess = widths.reduce(0, +) - viewport
        guard viewport > 0, excess > 0 else { return widths }
        let available = widths.map { max(0, $0 - readableWidth) }
        let total = available.reduce(0, +)
        guard total >= excess else { return widths }
        return zip(widths, available).map { width, room in
            floor(width - excess * (room / total))
        }
    }

    struct Metrics {
        let viewport: CGFloat
        let widths: [CGFloat]
        let heights: [CGFloat]
    }

    func makeCache(subviews: Subviews) -> Metrics {
        guard columns > 0, !subviews.isEmpty else { return Metrics(viewport: viewport, widths: [], heights: []) }
        var widths = Array(repeating: CGFloat(44), count: columns)
        for (index, cell) in subviews.enumerated() {
            let column = index % columns
            if widths[column] < columnLimit {
                widths[column] = min(columnLimit, max(widths[column], ceil(cell.sizeThatFits(.unspecified).width)))
            }
        }
        widths = fittedWidths(widths)
        var heights = Array(repeating: CGFloat.zero, count: (subviews.count + columns - 1) / columns)
        for (index, cell) in subviews.enumerated() {
            let width = widths[index % columns]
            let height = cell.sizeThatFits(.init(width: width, height: nil)).height
            let row = index / columns
            heights[row] = max(heights[row], ceil(height))
        }
        return Metrics(viewport: viewport, widths: widths, heights: heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Metrics) -> CGSize {
        if cache.viewport != viewport { cache = makeCache(subviews: subviews) }
        return CGSize(width: cache.widths.reduce(0, +), height: cache.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Metrics) {
        var y = bounds.minY
        for (row, height) in cache.heights.enumerated() {
            var x = bounds.minX
            for (column, width) in cache.widths.enumerated() {
                let index = row * columns + column
                guard index < subviews.count else { return }
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                      proposal: .init(width: width, height: height))
                x += width
            }
            y += height
        }
    }
}

private struct CodePanel: View {
    let language: String?
    let text: String
    let compact: Bool
    let size: CGFloat
    @State private var copied = false
    @Environment(\.inkPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(verbatim: language?.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? tr("代码"))
                    .font(.inkCode(12)).lineLimit(1)
                Spacer(minLength: 4)
                IconControl(symbol: copied ? "checkmark" : "doc.on.doc",
                            title: tr(copied ? "已复制" : "复制代码"), size: 26) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                }
                .task(id: copied) {
                    if copied { try? await Task.sleep(for: .seconds(1)); copied = false }
                }
            }
            .foregroundStyle(palette.muted)
            .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 3)
            .background(palette.bubble, in: Rectangle())
            InkRule()
            ScrollView(.horizontal) {
                Text(verbatim: text).font(.inkCode(size)).lineSpacing(4)
                    .fixedSize().padding(compact ? 10 : 12)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .inkSurface(10)
    }
}

private final class MarkdownBuffer {
    var preview: [ReplyBlock]?
    private var continuation: AsyncStream<String>.Continuation?
    func reset() -> AsyncStream<String> {
        continuation?.finish()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation = $0 }
    }
    func yield(_ text: String) { continuation?.yield(text) }
    deinit { continuation?.finish() }
}

// Only split at a new top-level heading outside fences. A finished reply
// always gets a definitive whole-document pass (including reference links).
struct MarkdownSnapshot {
    let prefix: String
    let stable: [ReplyBlock]
    let blocks: [ReplyBlock]
    init(_ text: String, previous: Self?, streaming: Bool) {
        guard streaming else {
            prefix = text
            stable = ReplyBlock.parse(text)
            blocks = stable
            return
        }
        let reuse = previous.map { text.utf8.starts(with: $0.prefix.utf8) } ?? false
        let head = reuse ? previous!.prefix : ""
        let tail = String(decoding: text.utf8.dropFirst(head.utf8.count), as: UTF8.self)
        var old = reuse ? previous!.stable : []
        if let split = tail.range(of: "\n\n#", options: .backwards),
           !tail.contains("```"), !tail.contains("~~~") {
            let boundary = tail.index(before: split.upperBound)
            let finished = String(tail[..<boundary])
            prefix = head + finished
            old += ReplyBlock.parse(finished)
            stable = old
            blocks = old + ReplyBlock.parse(String(tail[boundary...]))
        } else {
            prefix = head
            stable = old
            blocks = old + ReplyBlock.parse(tail)
        }
    }
}
