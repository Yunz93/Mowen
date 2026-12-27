// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

@Observable private final class PasteState {
    var draft = Draft(text: "前🙂后")
}

private struct PastePreview: View {
    @Bindable var state: PasteState
    let runtime: PiRuntime
    let board: NSPasteboard
    let mini: Bool
    @FocusState private var typing: Bool

    var body: some View {
        Composer(draft: $state.draft, importing: .constant(false), typing: $typing,
                 compact: mini, condensed: false, fastAvailable: false, project: nil,
                 mode: .standard, setMode: { _ in }, references: [], policy: .ai, setPolicy: { _ in },
                 running: false, palette: Palette(.light, accent: .clay, glass: false),
                 showConfiguration: {}, send: { XCTFail("Paste sent a message") }, stop: {},
                 chat: Conversation(), runtime: runtime, prompts: PromptLibrary(runtime: runtime),
                 command: { _ in }, append: { _ in }, canSteer: false, pasteboard: { board })
    }
}

final class ComposerPasteTests: XCTestCase {
    @MainActor
    func testPasteInStandardAndMiniComposer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let file = root.appendingPathComponent("notes.md")
        try Data("document".utf8).write(to: file)

        func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            if let result = view as? T { return result }
            for child in view.subviews {
                if let match = find(type, in: child) { return match }
            }
            return nil
        }
        for mini in [false, true] {
            let state = PasteState()
            var draft: Draft { state.draft }
            let host = NSHostingView(rootView: PastePreview(state: state, runtime: PiRuntime(parent: root),
                                                          board: board, mini: mini))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: mini ? 326 : 620, height: 210),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.alphaValue = 0
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil); window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            let field = try XCTUnwrap(find(NSTextField.self, in: host))
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            let target = try XCTUnwrap(find(ComposerPaste.Anchor.self, in: host))
            func key(_ flags: NSEvent.ModifierFlags, _ value: String = "v") throws -> NSEvent {
                try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                               timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                               characters: flags == .control ? "\u{16}" : value,
                                               charactersIgnoringModifiers: value, isARepeat: false, keyCode: 9))
            }

            editor.setSelectedRange(NSRange(location: 1, length: 2))
            board.clearContents()
            board.setString("甲\n乙", forType: .string)
            XCTAssertFalse(target.handle(try key([.command, .shift])))
            XCTAssertFalse(target.handle(try key(.control, "x")))
            XCTAssertFalse(target.handle(try key(.command)), "AppKit handles normal Command-V")
            NSApp.sendEvent(try key(.control))
            XCTAssertEqual(draft.text, "前甲\n乙后")
            XCTAssertEqual(editor.selectedRange(), NSRange(location: 4, length: 0))
            board.clearContents()
            board.setString("!", forType: .string)
            try await Task.sleep(for: .milliseconds(35))
            NSApp.sendEvent(try key(.control))
            try await Task.sleep(for: .milliseconds(35))
            XCTAssertEqual(draft.text, "前甲\n乙!后")
            XCTAssertTrue(field.currentEditor() === editor)
            let undo = try XCTUnwrap(editor.undoManager)
            XCTAssertTrue(editor.allowsUndo)
            XCTAssertTrue(undo.canUndo)
            XCTAssertTrue(editor.tryToPerform(Selector(("undo:")), with: nil))
            XCTAssertEqual(editor.string, "前甲\n乙后")
            try await Task.sleep(for: .milliseconds(35))
            XCTAssertEqual(draft.text, "前甲\n乙后")
            XCTAssertTrue(editor.tryToPerform(Selector(("redo:")), with: nil))
            try await Task.sleep(for: .milliseconds(35))
            XCTAssertEqual(draft.text, "前甲\n乙!后")

            board.clearContents()
            XCTAssertTrue(board.writeObjects([file as NSURL]))
            XCTAssertTrue(target.handle(try key(.control)))
            XCTAssertEqual(draft.files.first?.text, "document")
            let image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
                NSColor.blue.setFill()
                rect.fill()
                return true
            }
            board.clearContents()
            XCTAssertTrue(board.writeObjects([image]))
            for modifier: NSEvent.ModifierFlags in [.command, .control, .command, .control, .command] {
                XCTAssertTrue(target.handle(try key(modifier)))
            }
            XCTAssertEqual(draft.images.count, 4)
            XCTAssertEqual(draft.text, "前甲\n乙!后")
            editor.setMarkedText("拼", selectedRange: NSRange(location: 1, length: 0),
                                 replacementRange: editor.selectedRange())
            XCTAssertTrue(editor.hasMarkedText())
            XCTAssertFalse(target.handle(try key(.control)))
            editor.unmarkText()
            XCTAssertTrue(window.makeFirstResponder(nil))
            XCTAssertFalse(target.handle(try key(.control)))
        }
    }
}
