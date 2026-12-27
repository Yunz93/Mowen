// SPDX-License-Identifier: MPL-2.0
import AppKit
import XCTest
@testable import Mowen

final class MCPConfigEditorTests: XCTestCase {
    @MainActor
    func testProjectEditorTakesFocusWithoutReplacingDraft() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let draft = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 25))
        draft.stringValue = "保留草稿"
        let editor = LiteralTextEditor.Input(frame: NSRect(x: 0, y: 40, width: 300, height: 120))
        LiteralTextEditor.configure(editor)
        XCTAssertTrue(editor.acceptsFirstMouse(for: nil))
        editor.isEditable = false
        XCTAssertFalse(editor.acceptsFirstMouse(for: nil))
        editor.isEditable = true
        window.contentView?.addSubview(draft)
        window.contentView?.addSubview(editor)
        XCTAssertTrue(window.makeFirstResponder(draft))
        let point = NSPoint(x: 30, y: 130)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil,
                                             eventNumber: 1, clickCount: 1, pressure: 0))
        }
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        editor.mouseDown(with: try event(.leftMouseDown))
        XCTAssertTrue(window.firstResponder === editor)
        window.firstResponder?.insertText("用中文回复")
        XCTAssertEqual(editor.string, "用中文回复")
        XCTAssertEqual(draft.stringValue, "保留草稿")
    }

    @MainActor
    func testLiteralJSONInput() async throws {
        _ = NSApplication.shared
        let editor = NSTextView()
        LiteralTextEditor.configure(editor)
        let json = #"{"mcpServers":{"report":{"command":"node","args":["--version"]}}}"#
        editor.insertText(json, replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(editor.string, json)
        XCTAssertFalse(editor.isAutomaticQuoteSubstitutionEnabled)
        XCTAssertFalse(editor.isAutomaticDashSubstitutionEnabled)
    }
}
