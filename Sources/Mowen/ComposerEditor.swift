// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

struct ComposerEditor: NSViewRepresentable {
    @Binding var draft: Draft
    @Binding var focused: Bool
    let compact: Bool
    let condensed: Bool
    let palette: Palette
    let pasteboard: () -> NSPasteboard
    let addFiles: ([URL]) -> Void
    let addImage: (NSImage) -> Void
    let open: (PasteEdit) -> Void
    let navigate: (KeyEquivalent) -> Bool
    let submit: (Bool) -> Void
    var mention: (() -> Void)?

    final class Input: NSTextView {
        fileprivate var owner: ComposerEditor?
        private var snapshot = Draft()
        var messageText: String { snapshot.foldedPastes == nil ? string : snapshot.text }
        private var wasFocused = false
        private let history = UndoManager()
        override var undoManager: UndoManager? { history }
        // AppKit can restore the storage without calling didChangeText on undo.
        @objc func undo(_ sender: Any?) {
            history.undo()
            syncDraft()
        }

        @objc func redo(_ sender: Any?) {
            history.redo()
            syncDraft()
        }

        func update(_ field: ComposerEditor, enabled: Bool) {
            let styleChanged = owner?.compact != field.compact || owner?.palette != field.palette
            let requestFocus = field.focused && !wasFocused
            wasFocused = field.focused
            owner = field
            if isEditable != enabled { isEditable = enabled }
            let draft = field.draft
            let changed = snapshot.foldedPastes != draft.foldedPastes || !snapshot.text.utf8.elementsEqual(draft.text.utf8)
            if !hasMarkedText(), changed || styleChanged {
                let selection = selectedRange()
                if changed {
                    history.removeAllActions()
                    snapshot = Draft(text: draft.text, foldedPastes: draft.foldedPastes)
                }
                if changed || draft.foldedPastes != nil {
                    textStorage?.setAttributedString(draft.editorText(accent: NSColor(field.palette.accent)))
                }
                font = .systemFont(ofSize: field.compact ? 14 : 15)
                textColor = NSColor(field.palette.ink)
                insertionPointColor = NSColor(field.palette.accent)
                if changed {
                    setSelectedRange(NSRange(location: string.utf16.count, length: 0))
                    scrollRangeToVisible(selectedRange())
                } else { setSelectedRange(selection) }
            }
            if requestFocus {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isEditable, self.owner?.focused == true,
                          let window = self.window, window.attachedSheet == nil else { return }
                    window.makeFirstResponder(self)
                }
            }
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            if owner?.focused == false { owner?.focused = true }
            return true
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            if owner?.focused == true { owner?.focused = false }
            return true
        }

        override func didChangeText() {
            super.didChangeText()
            syncDraft()
        }

        private func syncDraft() {
            guard let owner, let textStorage else { return }
            var draft = owner.draft
            draft.readEditor(textStorage)
            snapshot = Draft(text: draft.text, foldedPastes: draft.foldedPastes)
            owner.draft = draft
        }

        func handlesPaste(_ event: NSEvent) -> Bool {
            let flags = event.modifierFlags.intersection([.shift, .command, .control, .option])
            return event.type == .keyDown && event.window === window && window?.firstResponder === self
                && window?.attachedSheet == nil && isEditable && !hasMarkedText()
                && (flags == .control || flags == .command) && event.charactersIgnoringModifiers?.lowercased() == "v"
        }

        override func keyDown(with event: NSEvent) {
            guard isEditable, let owner, !hasMarkedText() else { return super.keyDown(with: event) }
            let flags = event.modifierFlags.intersection([.shift, .command, .control, .option])
            if handlesPaste(event) {
                paste(nil)
                return
            }
            if let mention = owner.mention, event.characters == "@", selectedRange().length == 0,
               selectedRange().location == string.utf16.count, string.last?.isWhitespace ?? true {
                mention()
                return
            }
            if event.keyCode == 36 || event.keyCode == 76 {
                if flags.isEmpty || flags == .command {
                    owner.submit(flags == .command)
                    return
                }
                if flags == .shift || flags == .option { insertNewline(nil); return }
            }
            if flags.isEmpty {
                switch event.keyCode {
                case 126: if owner.navigate(.upArrow) { return }
                case 125: if owner.navigate(.downArrow) { return }
                case 53: if owner.navigate(.escape) { return }
                default: break
                }
            }
            super.keyDown(with: event)
        }

        override func paste(_ sender: Any?) {
            guard isEditable, !hasMarkedText(), let owner else { return }
            let board = owner.pasteboard()
            if board.availableType(from: [.fileURL]) != nil,
               let urls = board.readObjects(forClasses: [NSURL.self],
                    options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
                owner.addFiles(urls)
            } else if let text = board.string(forType: .string) {
                replacePaste(text, at: selectedRange())
            } else if let image = NSImage(pasteboard: board) {
                owner.addImage(image)
            }
        }

        private func replacePaste(_ text: String, at range: NSRange) {
            guard let owner else { return }
            breakUndoCoalescing()
            if PastedText.shouldFold(text) {
                let paste = PastedText(text, accent: NSColor(owner.palette.accent))
                insertText(NSAttributedString(attachment: paste), replacementRange: range)
            } else {
                insertText(text, replacementRange: range)
            }
            breakUndoCoalescing()
        }

        // Copy and cut always put plain, expanded text on the pasteboard.
        override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
            guard selectedRange().length > 0, let textStorage else { return false }
            var selection = Draft()
            selection.readEditor(textStorage.attributedSubstring(from: selectedRange()))
            pboard.clearContents()
            return pboard.setString(selection.text, forType: .string)
        }

        override func mouseDown(with event: NSEvent) {
            if window?.firstResponder !== self { window?.makeFirstResponder(self) }
            let point = convert(event.locationInWindow, from: nil)
            if isEditable, snapshot.foldedPastes != nil, !hasMarkedText(),
               event.modifierFlags.intersection([.shift, .command]).isEmpty,
               let manager = layoutManager, let container = textContainer {
                let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
                let glyph = manager.glyphIndex(for: local, in: container)
                if glyph < manager.numberOfGlyphs,
                   manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(local),
                   openPaste(at: manager.characterIndexForGlyph(at: glyph)) { return }
            }
            super.mouseDown(with: event)
        }

        private func openPaste(at index: Int) -> Bool {
            guard let owner, let storage = textStorage, index >= 0, index < storage.length,
                  let paste = storage.attribute(.attachment, at: index, effectiveRange: nil) as? PastedText else { return false }
            owner.open(PasteEdit(text: paste.original) { [weak self] text in
                guard let self, let current = self.textStorage, index < current.length,
                      current.attribute(.attachment, at: index, effectiveRange: nil) as? PastedText === paste else { return }
                self.replacePaste(text, at: NSRange(location: index, length: 1))
            })
            return true
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        let editor = Input(frame: scroll.contentView.bounds)
        LiteralTextEditor.configure(editor)
        editor.isRichText = true
        editor.importsGraphics = false
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.setAccessibilityLabel(tr("发消息"))
        scroll.documentView = editor
        // Let the composer handle dropped files with its usual size and type checks.
        editor.unregisterDraggedTypes()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? Input)?.update(self, enabled: context.environment.isEnabled)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let editor = scroll.documentView as? Input, let storage = editor.textStorage else { return nil }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 160
        let line: CGFloat = compact ? 19 : 20
        let minimum = compact || condensed ? line : line * 2
        let limit = line * (condensed ? 1 : compact ? 4 : 8)
        let measured = storage.boundingRect(with: NSSize(width: max(1, width), height: limit),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading])
        let extra = editor.string.last?.isNewline == true ? line : 0
        return CGSize(width: width, height: min(limit, max(minimum, ceil(measured.height) + extra)))
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        guard let editor = scroll.documentView as? Input else { return }
        editor.owner = nil
        editor.undoManager?.removeAllActions()
    }
}
