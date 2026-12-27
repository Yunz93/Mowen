// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// The AppKit field editor consumes Control-V as a navigation command before
/// SwiftUI's onKeyPress sees it. Intercept only the focused composer.
struct ComposerPaste: NSViewRepresentable {
    let paste: (NSTextView, NSEvent.ModifierFlags) -> Bool

    final class Anchor: NSView {
        var paste: ((NSTextView, NSEvent.ModifierFlags) -> Bool)?
        private var monitor: Any?
        private weak var observedUndo: UndoManager? {
            didSet {
                let center = NotificationCenter.default
                for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                    center.removeObserver(self, name: name, object: oldValue)
                    if let observedUndo {
                        center.addObserver(self, selector: #selector(didUndoOrRedo(_:)), name: name, object: observedUndo)
                    }
                }
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.handle(event) == true ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            observedUndo = nil
        }

        private var activeEditor: NSTextView? {
            guard let window, window.attachedSheet == nil,
                  let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
                  editor.isEditable, !editor.hasMarkedText(),
                  let field = editor.delegate as? NSTextField, field.currentEditor() === editor,
                  field.convert(field.bounds, to: nil).intersects(convert(bounds, to: nil)) else { return nil }
            return editor
        }

        func handle(_ event: NSEvent) -> Bool {
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard event.type == .keyDown, flags == .control || flags == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "v",
                  event.window === window, let editor = activeEditor else { return false }
            let before = editor.string
            guard paste?(editor, flags) == true else { return false }
            if editor.string != before, observedUndo !== editor.undoManager {
                observedUndo = editor.undoManager
            }
            return true
        }

        // The field editor can undo insertText without notifying the SwiftUI binding.
        @objc private func didUndoOrRedo(_ notification: Notification) {
            guard let editor = activeEditor, editor.undoManager === observedUndo else { return }
            editor.didChangeText()
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.paste = paste }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        view.stop()
        view.paste = nil
    }
}
