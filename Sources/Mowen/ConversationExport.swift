// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI
import UniformTypeIdentifiers

struct ConversationExport {
    enum Format: String, CaseIterable { case markdown = "Markdown", html = "HTML" }
    let turns: [(String, String)]

    init(_ chat: Conversation, recoveredOffsets: [UUID: [Int]] = [:]) {
        turns = stride(from: 0, to: chat.messages.count, by: 2).compactMap { index in
            guard index + 1 < chat.messages.count else { return nil }
            let question = chat.messages[index], answer = chat.messages[index + 1]
            guard question.role == .user, answer.role == .assistant,
                  !question.interrupted, !answer.interrupted else { return nil }
            let text = answer.readableText(recovered: recoveredOffsets[answer.id])
            return (Self.redact(question.text), Self.redact(text))
        }
    }

    private static func redact(_ text: String) -> String {
        // Quoted values may contain spaces, separators and escaped quotes.
        // For an unfinished quote, redact up to the end of that line.
        let quoted = #""(?:[^"\\\r\n]|\\[^\r\n])*"?|'(?:[^'\\\r\n]|\\[^\r\n])*'?"#
        let field = #"(?:api[_-]?key|access_token|refresh_token|password)["']?\s*[:=]\s*"#
        let bare = #"[^\s"',}]+"#
        let pattern = #"(?i)\b(?:sk-[a-z0-9_-]{10,}|bearer\s+\#(bare)|\#(field)(?:\#(quoted)|\#(bare)))"#
        return text.replacingOccurrences(of: pattern, with: "[REDACTED]", options: .regularExpression)
    }

    func document(_ format: Format) -> String {
        let entries = turns.flatMap { [(tr("用户"), $0.0), (tr("墨问"), $0.1)] }
        if format == .markdown {
            return entries.map { "## " + $0.0 + "\n\n" + $0.1 }.joined(separator: "\n\n") + "\n"
        }
        let body = entries.map { name, text in
            let safe = text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            return "<h2>\(name)</h2><pre>\(safe)</pre>"
        }.joined(separator: "\n")
        return """
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <title>\(tr("墨问"))</title><style>body{font:16px/1.6 system-ui;max-width:48rem;margin:auto;padding:1rem}
        pre{white-space:pre-wrap;overflow-wrap:anywhere;font:inherit}h2{font-size:1.1em}</style>
        \(body)
        """
    }
}

struct ExportDialog: View {
    let export: ConversationExport
    let compact: Bool
    @State private var format = ConversationExport.Format.markdown
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inkPalette) private var palette

    private var fileName: String { format == .html ? "Mowen.html" : "Mowen.md" }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            DialogHeading(title: tr("导出对话"), symbol: "square.and.arrow.up", compact: compact)
            PanelGroup {
                PanelSetting(title: tr("文件格式"), symbol: "doc", compact: compact) {
                    InkChoice(title: tr("文件格式"), selection: $format, options: ConversationExport.Format.allCases,
                              segmented: true, compact: compact, showsMenuTitle: false) { $0.rawValue }
                        .frame(maxWidth: InkLayout.panelControlWidth(compact))
                }
            }
            PanelGroup {
                HStack {
                    Label(tr("预览"), systemImage: "text.alignleft").labelStyle(SettingsLabelStyle())
                        .fontWeight(.medium)
                    Spacer()
                    Text(verbatim: fileName)
                        .font(.callout).foregroundStyle(palette.muted)
                }.frame(minHeight: compact ? 32 : 38)
                InkRule()
                if export.turns.isEmpty {
                    Text(tr("暂无已完成的回复。")).foregroundStyle(palette.muted)
                        .frame(maxWidth: .infinity, minHeight: compact ? 62 : 92)
                } else {
                    ScrollView {
                        Text(verbatim: export.document(format)).font(.inkCode(12))
                            .lineSpacing(3).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 10)
                    }
                    .frame(height: compact ? (error == nil ? 110 : 80) : 158)
                    .padding(.bottom, 10)
                }
            }
            PanelNote(text: tr("仅导出当前分支已完成的文字问答。已排除附件和工具记录，请检查正文中的敏感信息。"))
                .padding(.horizontal, 4)
            if let error {
                Text(verbatim: error).font(.callout).foregroundStyle(palette.warning)
                    .lineLimit(3).help(error).textSelection(.enabled)
            }
            PanelActions(confirm: tr("保存…"), enabled: !export.turns.isEmpty, action: save)
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .html ? .html : UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = fileName
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try export.document(format).write(to: url, atomically: true, encoding: .utf8)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
