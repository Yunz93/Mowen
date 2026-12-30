// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

@Observable private final class PasteState {
    var draft = Draft(text: "前🙂后")
    var sent: [String] = []
}

private struct PastePreview: View {
    @Bindable var state: PasteState
    let runtime: PiRuntime
    let board: NSPasteboard
    let mini: Bool
    @State private var typing = false

    var body: some View {
        Composer(draft: $state.draft, importing: .constant(false), typing: $typing,
                 compact: mini, condensed: false, fastAvailable: false, project: nil,
                 mode: .standard, setMode: { _ in }, references: [], policy: .ai, setPolicy: { _ in },
                 running: false, palette: Palette(.light, accent: .clay, glass: false),
                 showConfiguration: {}, send: { state.sent.append(state.draft.text) }, stop: {},
                 chat: Conversation(), runtime: runtime, prompts: PromptLibrary(runtime: runtime),
                 command: { _ in }, append: { _ in }, canSteer: false, pasteboard: { board })
    }
}

final class ComposerPasteTests: XCTestCase {
    @MainActor
    private func withComposer(_ test: (ComposerEditor.Input, PasteState, NSPasteboard, Bool, URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            if let result = view as? T { return result }
            for child in view.subviews {
                if let match = find(type, in: child) { return match }
            }
            return nil
        }
        for mini in [false, true] {
            let state = PasteState()
            let host = NSHostingView(rootView: PastePreview(state: state, runtime: PiRuntime(parent: root),
                                                          board: board, mini: mini))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: mini ? 326 : 620, height: 210),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.alphaValue = 0
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil); window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            let editor = try XCTUnwrap(find(ComposerEditor.Input.self, in: host))
            XCTAssertTrue(window.makeFirstResponder(editor))
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            try await test(editor, state, board, mini, root)
        }
    }

    @MainActor
    func testPasteInStandardAndMiniComposer() async throws {
        try await withComposer { editor, state, board, mini, root in
            let window = try XCTUnwrap(editor.window)
            var draft: Draft { state.draft }
            let file = root.appendingPathComponent("notes.md")
            try Data("document".utf8).write(to: file)
            @MainActor func key(_ flags: NSEvent.ModifierFlags, _ value: String = "v") throws -> NSEvent {
                try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                               timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                               characters: flags == .control ? "\u{16}" : value,
                                               charactersIgnoringModifiers: value, isARepeat: false, keyCode: 9))
            }

            editor.setSelectedRange(NSRange(location: 1, length: 2))
            board.clearContents()
            board.setString("甲\n乙", forType: .string)
            XCTAssertFalse(editor.handlesPaste(try key([.command, .shift])))
            XCTAssertFalse(editor.handlesPaste(try key(.control, "x")))
            XCTAssertTrue(editor.handlesPaste(try key(.command)))
            NSApp.sendEvent(try key(.control))
            XCTAssertEqual(draft.text, "前甲\n乙后")
            XCTAssertEqual(editor.selectedRange(), NSRange(location: 4, length: 0))
            board.clearContents()
            board.setString("!", forType: .string)
            try await Task.sleep(for: .milliseconds(35))
            NSApp.sendEvent(try key(.control))
            try await Task.sleep(for: .milliseconds(35))
            XCTAssertEqual(draft.text, "前甲\n乙!后")
            XCTAssertTrue(window.firstResponder === editor)
            let undo = try XCTUnwrap(editor.undoManager)
            XCTAssertTrue(editor.allowsUndo)
            XCTAssertTrue(undo.canUndo)
            XCTAssertTrue(editor.tryToPerform(#selector(ComposerEditor.Input.undo(_:)), with: nil))
            XCTAssertEqual(editor.string, "前甲\n乙后")
            try await Task.sleep(for: .milliseconds(35))
            XCTAssertEqual(draft.text, "前甲\n乙后")
            XCTAssertTrue(editor.tryToPerform(#selector(ComposerEditor.Input.redo(_:)), with: nil))
            try await Task.sleep(for: .milliseconds(35))
            XCTAssertEqual(draft.text, "前甲\n乙!后")

            board.clearContents()
            XCTAssertTrue(board.writeObjects([file as NSURL]))
            editor.keyDown(with: try key(.control))
            XCTAssertEqual(draft.files.first?.text, "document")
            let image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
                NSColor.blue.setFill()
                rect.fill()
                return true
            }
            board.clearContents()
            XCTAssertTrue(board.writeObjects([image]))
            for modifier: NSEvent.ModifierFlags in [.command, .control, .command, .control, .command] {
                editor.keyDown(with: try key(modifier))
            }
            XCTAssertEqual(draft.images.count, 4)
            XCTAssertEqual(draft.text, "前甲\n乙!后")
            editor.setMarkedText("拼", selectedRange: NSRange(location: 1, length: 0),
                                 replacementRange: editor.selectedRange())
            XCTAssertTrue(editor.hasMarkedText())
            XCTAssertFalse(editor.handlesPaste(try key(.control)))
            editor.unmarkText()
            XCTAssertTrue(window.makeFirstResponder(nil))
            XCTAssertFalse(editor.handlesPaste(try key(.control)))
            XCTAssertTrue(state.sent.isEmpty)
        }
    }
}

extension ComposerPasteTests {
    @MainActor
    private func capture(_ view: NSView, name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["MOWEN_REPLY_PREVIEW"] else { return }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    @MainActor
    private func click(_ window: NSWindow, _ point: NSPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
    }

    func testPasteBoundary() {
        XCTAssertFalse(PastedText.shouldFold(String(repeating: "🙂", count: 999)))
        XCTAssertTrue(PastedText.shouldFold(String(repeating: "🙂", count: 1000)))
        XCTAssertFalse(PastedText.shouldFold(String(repeating: "行\r\n", count: 10)))
        XCTAssertTrue(PastedText.shouldFold(String(repeating: "行\r\n", count: 11)))
    }

    @MainActor
    func testLongPastesKeepOriginalOrderAndOpenForEditing() async throws {
        try await withComposer { editor, state, board, mini, root in
            let first = String(repeating: "示例🙂\r\n", count: 32)
            let second = String(repeating: "abcdef", count: 500)
            let window = try XCTUnwrap(editor.window)
            editor.setSelectedRange(NSRange(location: 1, length: 2))
            board.clearContents()
            board.setString(first, forType: .string)
            editor.paste(nil)
            try await Task.sleep(for: .milliseconds(60))
            XCTAssertEqual(editor.string, "前\u{FFFC}后")
            XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0))
            XCTAssertTrue(state.draft.text.utf8.elementsEqual(("前" + first + "后").utf8))
            editor.insertText("中", replacementRange: editor.selectedRange())
            board.clearContents()
            board.setString(second, forType: .string)
            editor.paste(nil)
            try await Task.sleep(for: .milliseconds(60))
            let full = "前" + first + "中" + second + "后"
            XCTAssertTrue(state.draft.text.utf8.elementsEqual(full.utf8))
            XCTAssertEqual(state.draft.foldedPastes?.count, 2)
            XCTAssertTrue(state.draft.files.isEmpty)
            XCTAssertEqual(editor.string, "前\u{FFFC}中\u{FFFC}后")
            let saved = try PropertyListEncoder().encode(state.draft)
            let restored = try PropertyListDecoder().decode(Draft.self, from: saved)
            XCTAssertEqual(restored.editorText(accent: .systemBlue).string, editor.string)
            editor.selectAll(nil)
            XCTAssertTrue(editor.writeSelection(to: board, types: [.string]))
            XCTAssertEqual(board.string(forType: .string), full)
            editor.setSelectedRange(NSRange(location: 4, length: 0))
            editor.deleteBackward(nil)
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(state.draft.text, "前" + first + "中后")
            editor.undo(nil)
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(state.draft.text, full)
            XCTAssertEqual(state.draft.foldedPastes?.count, 2)
            editor.setSelectedRange(NSRange(location: 4, length: 0))
            try self.capture(try XCTUnwrap(window.contentView), name: "folded-\(mini)")
            let manager = try XCTUnwrap(editor.layoutManager)
            let container = try XCTUnwrap(editor.textContainer)
            let rect = manager.boundingRect(forGlyphRange: NSRange(location: manager.glyphIndexForCharacter(at: 1), length: 1),
                                            in: container)
            let point = editor.convert(NSPoint(x: rect.midX + editor.textContainerOrigin.x,
                                                y: rect.midY + editor.textContainerOrigin.y), to: nil)
            try self.click(window, point)
            try await Task.sleep(for: .milliseconds(450))
            let sheet = try XCTUnwrap(window.attachedSheet)
            let content = try XCTUnwrap(sheet.contentView)
            @MainActor func input(in view: NSView) -> LiteralTextEditor.Input? {
                if let input = view as? LiteralTextEditor.Input { return input }
                return view.subviews.lazy.compactMap { input(in: $0) }.first
            }
            let preview = try XCTUnwrap(input(in: content))
            XCTAssertEqual(preview.string, first)
            XCTAssertTrue(preview.isEditable)
            XCTAssertEqual(state.draft.text, full)
            try self.capture(content, name: "paste-detail-\(mini)")
            XCTAssertTrue(sheet.makeFirstResponder(preview))
            preview.selectAll(nil)
            preview.insertText("已改好", replacementRange: preview.selectedRange())
            try await Task.sleep(for: .milliseconds(100))
            try self.click(sheet, NSPoint(x: content.bounds.width - 55, y: 36))
            try await Task.sleep(for: .milliseconds(450))
            XCTAssertNil(window.attachedSheet)
            XCTAssertEqual(state.draft.text, "前已改好中" + second + "后")
            XCTAssertEqual(state.draft.foldedPastes?.count, 1)
            // Saving a change before the caret should keep it after the second paste.
            XCTAssertEqual(editor.selectedRange(), NSRange(location: 6, length: 0))
            XCTAssertTrue(window.firstResponder === editor)
            XCTAssertTrue(state.sent.isEmpty)
            let send = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            editor.keyDown(with: send)
            XCTAssertEqual(state.sent, ["前已改好中" + second + "后"])
        }
    }

    @MainActor
    func testLongDraftScrollsWithoutMovingSelection() async throws {
        try await withComposer { editor, state, _, mini, _ in
            let text = String(repeating: "手动输入一行不折叠\n", count: 180)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            try await Task.sleep(for: .milliseconds(150))
            let scroll = try XCTUnwrap(editor.enclosingScrollView)
            XCTAssertNil(state.draft.foldedPastes)
            XCTAssertEqual(state.draft.text, text)
            XCTAssertLessThanOrEqual(scroll.bounds.height, mini ? 76 : 160)
            XCTAssertGreaterThan(scroll.bounds.height, mini ? 50 : 100)
            XCTAssertGreaterThan(editor.bounds.height, scroll.bounds.height * 2)
            let range = editor.selectedRange()
            editor.scrollToBeginningOfDocument(nil)
            XCTAssertEqual(scroll.contentView.bounds.minY, 0, accuracy: 1)
            let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                              wheel1: -120, wheel2: 0, wheel3: 0))
            editor.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertGreaterThan(scroll.contentView.bounds.minY, 0)
            editor.scrollToEndOfDocument(nil)
            XCTAssertGreaterThan(scroll.contentView.bounds.minY, scroll.bounds.height)
            XCTAssertEqual(editor.selectedRange(), range)
        }
    }
}
