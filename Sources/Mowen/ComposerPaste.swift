// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

/// A single editable glyph in the composer. Only the original text goes into a message.
final class PastedText: NSTextAttachment {
    private final class ChipCell: NSTextAttachmentCell {
        override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -3) }
    }

    let original: String

    static func shouldFold(_ text: String) -> Bool {
        if text.index(text.startIndex, offsetBy: 1000, limitedBy: text.endIndex) != nil { return true }
        return text.lazy.filter(\.isNewline).prefix(11).count == 11
    }

    init(_ text: String, accent: NSColor) {
        original = text
        super.init(data: nil, ofType: nil)
        let title = tr("粘贴 · %@ 字", String(text.count))
        let label = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: accent
        ])
        let size = NSSize(width: ceil(label.size().width) + 34, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let rect = rect.insetBy(dx: 3, dy: 0)
            accent.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
            label.draw(at: NSPoint(x: rect.minX + 7, y: (rect.height - label.size().height) / 2))
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: rect.maxX - 11, y: 6))
            arrow.line(to: NSPoint(x: rect.maxX - 8, y: 9))
            arrow.line(to: NSPoint(x: rect.maxX - 11, y: 12))
            accent.setStroke()
            arrow.lineWidth = 1.3
            arrow.stroke()
            return true
        }
        image.accessibilityDescription = title
        attachmentCell = ChipCell(imageCell: image)
    }

    required init?(coder: NSCoder) { nil }
}

extension Draft {
    // Ranges refer to the full UTF-16 message. Old drafts without ranges stay plain text.
    func editorText(accent: NSColor) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text)
        var end = result.length
        for range in (foldedPastes ?? []).reversed() {
            guard range.location >= 0, range.location < end, range.length > 0,
                  range.length <= end - range.location, let indices = Range(range, in: text) else { continue }
            let paste = PastedText(String(text[indices]), accent: accent)
            result.replaceCharacters(in: range, with: NSAttributedString(attachment: paste))
            end = range.location
        }
        return result
    }

    mutating func readEditor(_ content: NSAttributedString) {
        if !content.containsAttachments {
            text = content.string
            foldedPastes = nil
            return
        }
        var result = ""
        var ranges: [NSRange] = []
        let plain = content.string as NSString
        content.enumerateAttribute(.attachment, in: NSRange(location: 0, length: content.length)) { value, range, _ in
            if let paste = value as? PastedText {
                ranges.append(NSRange(location: result.utf16.count, length: paste.original.utf16.count))
                result += paste.original
            } else {
                result += plain.substring(with: range)
            }
        }
        text = result
        foldedPastes = ranges.isEmpty ? nil : ranges
    }
}

struct PasteEdit: Identifiable {
    let id = UUID()
    let text: String
    let save: (String) -> Void
}

struct PasteEditor: View {
    let edit: PasteEdit
    let compact: Bool
    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(edit: PasteEdit, compact: Bool) {
        self.edit = edit
        self.compact = compact
        _text = State(initialValue: edit.text)
    }

    var body: some View {
        ActionDialog(title: tr("粘贴的文本"), symbol: "doc.on.clipboard", confirm: tr("保存"), compact: compact) {
            if !text.utf8.elementsEqual(edit.text.utf8) { edit.save(text) }
            dismiss()
        } content: {
            LiteralTextEditor(text: $text)
                .padding(8).inkSurface(InkLayout.rowRadius)
                .frame(height: compact ? 160 : 280)
        }
    }
}
