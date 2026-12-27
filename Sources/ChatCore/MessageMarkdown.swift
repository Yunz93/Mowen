// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Presentation only. The conversation keeps the original Markdown for copying and model context.
package struct ReplyBlock: Equatable {
    package enum Content: Equatable {
        case body(AttributedString)
        case heading(Int, AttributedString)
        case code(language: String?, text: String)
        case table(Table)
        case divider
    }

    package enum Marker: Equatable {
        case bullet, number(Int), task(Bool)
    }

    package struct Table: Equatable {
        package let columns: [PresentationIntent.TableColumn]
        package var rows: [[AttributedString]] = []
    }

    package private(set) var content: Content
    package private(set) var quotes = 0
    package private(set) var depth = 0
    package private(set) var marker: Marker?

    package static func parse(_ source: String) -> [Self] {
        guard !source.isEmpty else { return [] }
        let fallback = [Self(content: .body(AttributedString(source)))]
        guard let document = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .full)),
              !document.characters.isEmpty else { return fallback }

        var blocks: [Self] = []
        var marked = Set<Int>()
        var table = Table(columns: [])
        var tableID: Int?
        var tableIntent: PresentationIntent?

        func append(_ content: Content, _ intent: PresentationIntent?) {
            var block = Self(content: content)
            let components = intent?.components ?? []
            for item in components {
                switch item.kind {
                case .blockQuote: block.quotes += 1
                case .listItem(let ordinal):
                    block.depth += 1
                    // A multi-paragraph list item only needs a marker on its first block.
                    if block.depth == 1 && marked.insert(item.identity).inserted {
                        let ordered = components.first { $0.kind == .orderedList || $0.kind == .unorderedList }
                        block.marker = ordered?.kind == .orderedList ? .number(ordinal) : .bullet
                    }
                default: break
                }
            }
            if block.marker != nil, case .body(let text) = content {
                let prefix = String(text.characters.prefix(4)).lowercased()
                if prefix == "[ ] " || prefix == "[x] " {
                    block.marker = .task(prefix == "[x] ")
                    block.content = .body(AttributedString(text[text.characters.dropFirst(4).startIndex...]))
                }
            }
            blocks.append(block)
        }

        func flushTable() {
            guard tableID != nil else { return }
            append(.table(table), tableIntent)
            tableID = nil
        }

        // Adjacent runs with the same block intent include all their inline styles.
        for (intent, range) in document.runs[\.presentationIntent] {
            let components = intent?.components ?? []
            let text = document[range]
            if case .tableCell(let column) = components.first?.kind,
               let parent = components.first(where: { if case .table = $0.kind { return true }; return false }),
               case .table(let columns) = parent.kind {
                if parent.identity != tableID {
                    flushTable()
                    tableID = parent.identity
                    tableIntent = intent
                    table = Table(columns: columns)
                }
                var row = 0
                for component in components {
                    if case .tableRow(let index) = component.kind { row = index }
                }
                // Empty cells don't generate runs. Preserve their original positions.
                guard columns.indices.contains(column), row >= 0, row < 16_384 / columns.count else { return fallback }
                while table.rows.count <= row {
                    table.rows.append(Array(repeating: AttributedString(), count: columns.count))
                }
                table.rows[row][column] = inline(text, tableCell: true)
                continue
            }
            flushTable()
            switch components.first?.kind {
            case .header(let level): append(.heading(level, inline(text)), intent)
            case .thematicBreak: append(.divider, intent)
            case .codeBlock(let language):
                var code = String(text.characters)
                // Foundation adds a final line terminator, even while the fence is open.
                if code.last == "\n" { code.removeLast() }
                append(.code(language: language, text: code), intent)
            default: append(.body(inline(text)), intent)
            }
        }
        flushTable()
        return blocks
    }

    private static func inline(_ text: AttributedSubstring, tableCell: Bool = false) -> AttributedString {
        var result = AttributedString()
        for run in text.runs {
            if tableCell, run.inlinePresentationIntent?.contains(.inlineHTML) == true {
                let html = String(text[run.range].characters)
                result.append(AttributedString(html.replacingOccurrences(
                    of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])))
                continue
            }
            if run.inlinePresentationIntent?.contains(.softBreak) == true {
                result.append(AttributedString("\n"))
                continue
            }
            // Keep only inline styling. List delimiters and block spacing are drawn by SwiftUI.
            var span = AttributedString(text[run.range].characters)
            span.inlinePresentationIntent = run.inlinePresentationIntent
            if run.imageURL != nil && span.characters.elementsEqual("\u{fffc}") {
                span = AttributedString(tr("图片"))
            }
            // Images are never fetched automatically. Their alt text can open the URL on click.
            if let url = run.link ?? run.imageURL, ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                span.link = url
            }
            result.append(span)
        }
        return result
    }
}
