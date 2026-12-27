// SPDX-License-Identifier: MPL-2.0
import SwiftUI

// JSON and project instructions must keep their literal quotes and double hyphens.
struct LiteralTextEditor: NSViewRepresentable {
    @Binding var text: String

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }
        func textDidChange(_ notification: Notification) {
            if let editor = notification.object as? NSTextView { text.wrappedValue = editor.string }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    static func configure(_ editor: NSTextView) {
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    }

    // Transfer focus from SwiftUI’s field editor before AppKit begins tracking selection.
    final class Input: NSTextView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isEditable }

        override func mouseDown(with event: NSEvent) {
            if let window, window.firstResponder !== self {
                window.makeFirstResponder(self)
            }
            super.mouseDown(with: event)
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor = Input(frame: scroll.contentView.bounds)
        Self.configure(editor)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.delegate = context.coordinator
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        (scroll.documentView as? NSTextView)?.isEditable = context.environment.isEnabled
        if let editor = scroll.documentView as? NSTextView, !editor.hasMarkedText(),
           !editor.string.utf8.elementsEqual(text.utf8) {
            editor.string = text
        }
    }
}
