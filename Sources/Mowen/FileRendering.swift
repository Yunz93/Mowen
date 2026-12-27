// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

enum FileRendering: Equatable {
    case markdown, html, svg, table(Character), json, code, plain, quickLook

    init(_ file: URL) {
        let ext = file.pathExtension.lowercased()
        switch ext {
        case "md", "markdown", "mdown", "mkd": self = .markdown
        case "htm", "html": self = .html
        case "svg": self = .svg
        case "csv": self = .table(",")
        case "tsv": self = .table("\t")
        case "json", "geojson": self = .json
        case "rtf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "odt", "epub":
            self = .quickLook
        case "yaml", "yml", "toml", "ini", "xml", "plist", "sh", "zsh", "rs", "go", "ts", "tsx", "jsx",
             "js", "mjs", "cjs", "py", "rb", "php", "css", "scss", "sql", "vue", "kt", "dart", "jsonl":
            self = .code
        default:
            if let type = UTType(filenameExtension: ext),
               [.image, .pdf, .audiovisualContent].contains(where: { type.conforms(to: $0) }) {
                self = .quickLook
            } else if UTType(filenameExtension: ext)?.conforms(to: .sourceCode) == true ||
                        ["Dockerfile", "Makefile"].contains(file.lastPathComponent) {
                self = .code
            } else { self = .plain }
        }
    }

    // Keep quoted delimiters, embedded newlines and empty trailing fields.
    // Malformed or excessively wide data falls back to its complete source.
    static func rows(_ text: String, separator: Character) -> [[String]]? {
        var rows = [[String]](), row = [String](), field = ""
        var quoted = false, closed = false, cells = 0
        for char in text {
            if quoted {
                if char == "\"" { quoted = false; closed = true }
                else { field.append(char) }
            } else if char == separator || char.isNewline {
                row.append(field)
                cells += 1
                guard cells <= 50_000, row.count <= 64 else { return nil }
                field = ""
                closed = false
                if char.isNewline { rows.append(row); row = [] }
            } else if char == "\"" && (closed || field.isEmpty) {
                if closed { field.append(char) }
                quoted = true
                closed = false
            } else if closed { return nil }
            else { field.append(char) }
        }
        guard !quoted else { return nil }
        if !row.isEmpty || !field.isEmpty || closed {
            row.append(field)
            guard row.count <= 64 else { return nil }
            rows.append(row)
        }
        return rows
    }

    // Format whitespace only. Re-encoding a dictionary could reorder keys, collapse
    // duplicates or change significant digits in identifiers.
    static func prettyJSON(_ source: String) -> String {
        guard source.utf8.count <= 128 * 1024,
              (try? JSONSerialization.jsonObject(with: Data(source.utf8))) != nil else { return source }
        var output = "", indent = "", quoted = false, escape = false
        for char in source {
            if output.utf8.count > WorkspaceTextFile.limit { return source }
            if quoted {
                output.append(char)
                if escape { escape = false }
                else if char == "\\" { escape = true }
                else if char == "\"" { quoted = false }
                continue
            }
            if char.isWhitespace { continue }
            if char == "}" || char == "]" {
                indent = String(indent.dropLast(2))
                if output.last != "{" && output.last != "[" { output += "\n" + indent }
            } else if output.last == "{" || output.last == "[" || output.last == "," {
                output += "\n" + indent
            }
            output.append(char)
            if char == "{" || char == "[" { indent += "  " }
            if char == ":" { output += " " }
            if char == "\"" { quoted = true }
        }
        return output
    }
}

struct FileContents: View, Equatable {
    let format: FileRendering
    let text: String
    @Environment(\.inkPalette) private var palette

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.format == rhs.format && lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }

    var body: some View {
        if text.isEmpty {
            Text(tr("空文件")).foregroundStyle(palette.muted)
        } else {
            switch format {
            case .markdown:
                ScrollView {
                    MessageMarkdown(text: text, compact: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
            case .html, .svg:
                StaticPage(source: text, svg: format == .svg)
            case .table(let separator):
                if let rows = FileRendering.rows(text, separator: separator) { table(rows) }
                else { plain }
            case .json, .code:
                code(format == .json ? FileRendering.prettyJSON(text) : text)
            case .plain, .quickLook: plain
            }
        }
    }

    private var plain: some View {
        ScrollView {
            Text(verbatim: text).font(.inkCode(12)).lineSpacing(4)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(14)
        }
    }

    private func code(_ source: String) -> some View {
        let lines = source.components(separatedBy: "\n")
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(lines.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(String(index + 1)).foregroundStyle(palette.muted)
                            .frame(width: CGFloat(String(lines.count).count) * 8, alignment: .trailing)
                        palette.highlightedCode(lines[index]).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }.font(.inkCode(12)).padding(12)
        }
    }

    private func table(_ rows: [[String]]) -> some View {
        let columns = rows.map(\.count).max() ?? 0
        let widths = (0..<columns).map { index -> CGFloat in
            var width: CGFloat = 72
            for row in rows.prefix(50) where row.indices.contains(index) {
                let sample = String(row[index].prefix(36)) as NSString
                width = max(width, sample.size(withAttributes: [.font: NSFont.boldSystemFont(ofSize: 12)]).width + 2)
            }
            return min(196, ceil(width))
        }
        return ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows.indices, id: \.self) { i in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(0..<columns, id: \.self) { j in
                            Text(verbatim: j < rows[i].count ? rows[i][j] : "")
                                .textSelection(.enabled).frame(width: widths[j], alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true).padding(8)
                        }
                    }
                    .font(.system(size: 12, weight: i == 0 ? .semibold : .regular))
                    .background(i == 0 ? palette.bubble : Color.clear)
                    InkRule()
                }
            }.inkSurface().padding(10)
        }.defaultScrollAnchor(.topLeading)
    }
}

// This is a static file preview, separate from the interactive browser tab.
struct StaticPage: NSViewRepresentable {
    let source: String
    let svg: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator: NSObject, WKNavigationDelegate {
        var content: String?
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let initial = action.targetFrame?.isMainFrame == true && action.request.url?.absoluteString == "about:blank"
            decisionHandler(initial && action.navigationType == .other ? .allow : .cancel)
        }
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        guard context.coordinator.content != source else { return }
        context.coordinator.content = source
        let body = svg ? "<img src='data:image/svg+xml;base64,\(Data(source.utf8).base64EncodedString())'>" : source
        view.loadHTMLString("""
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'">
        <style>:root {color-scheme:light dark} body { overflow-wrap:anywhere; font:14px system-ui; } img,svg {max-width:100%}</style>
        \(body)
        """, baseURL: nil)
    }
}
