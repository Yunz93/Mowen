// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

// Popover chrome and the content view's origin differ across macOS releases.
// The menu surface has equal padding on every edge, including the system inset.
@MainActor
func menuRowPoint(in window: NSWindow, width: CGFloat, fromTop offset: CGFloat) throws -> NSPoint {
    let view = try XCTUnwrap(window.contentView)
    let bounds = view.convert(view.bounds, to: nil)
    let inset = (bounds.width - width) / 2
    XCTAssertGreaterThanOrEqual(inset, 0)
    return NSPoint(x: bounds.midX, y: bounds.maxY - inset - offset)
}

@MainActor
final class InkMenuTests: XCTestCase {
    private struct MoreButton: View {
        let compact: Bool
        let perform: (ConversationMenu.Action) -> Void
        @State private var open = false
        private let chat = Conversation()

        var body: some View {
            // Match the toolbar. The default NSButton on macOS 15 tracks synchronously until mouseUp.
            Button("更多") { open = true }
                .buttonStyle(.plain)
                .popover(isPresented: $open, arrowEdge: .bottom) {
                    ConversationMenu(chat: chat, compact: compact, running: false, hasParent: false, dark: false) {
                        open = false
                        perform($0)
                    }
                }
        }
    }

    private struct MenuWithSheet: View {
        @State private var presented = false

        var body: some View {
            InkMenu { [.init("设置…") { presented = true }] } label: { Text("更多") }
                .buttonStyle(.plain)
                .inkSheet(isPresented: $presented) { Text("设置").frame(width: 160, height: 80) }
        }
    }

    // Deliver events only to the test's own sheet and popover.
    private enum Click { case primary, secondary, control }

    private func waitForDismissal(_ window: NSWindow, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while window.isVisible && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertFalse(window.isVisible, file: file, line: line)
    }

    private func click(_ window: NSWindow, width: CGFloat = 244, fromTop: CGFloat? = nil, button: Click = .primary) throws {
        let view = try XCTUnwrap(window.contentView)
        let bounds = view.convert(view.bounds, to: nil)
        let point = try fromTop.map { try menuRowPoint(in: window, width: width, fromTop: $0) }
            ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let types: [NSEvent.EventType] = button == .secondary ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        for type in types {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: button == .control ? .control : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
            let click = try XCTUnwrap(event)
            if button == .primary {
                window.sendEvent(click)
            } else {
                // AppKit sets currentEvent when dequeuing, before hit testing.
                NSApp.postEvent(click, atStart: true)
                let mask = NSEvent.EventTypeMask(rawValue: 1 << type.rawValue)
                let next = try XCTUnwrap(NSApp.nextEvent(matching: mask, until: .now + 0.1, inMode: .default, dequeue: true))
                guard next.window === window else { NSApp.postEvent(next, atStart: true); return XCTFail("Unexpected event") }
                NSApp.sendEvent(next)
            }
        }
    }

    private func exercise<Content: View>(_ content: Content, button: Click = .primary,
                                         test: (NSWindow, NSWindow) async throws -> Void) async throws {
        let host = NSHostingView(rootView: Color.clear.frame(width: 660, height: 560)
            .inkSheet(isPresented: .constant(true)) { content.frame(width: 204, height: 90) })
        let parent = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .titled, backing: .buffered, defer: false)
        parent.contentView = host
        parent.alphaValue = 0
        parent.orderFront(nil)
        defer { parent.orderOut(nil); parent.contentView = nil }
        try await Task.sleep(for: .milliseconds(450))
        let sheet = try XCTUnwrap(parent.attachedSheet)
        let existing = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
            object: nil, queue: .main) { note in
                XCTFail("Unexpected native menu tracking")
                if let menu = note.object as? NSMenu {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { menu.cancelTracking() }
                }
            }
        defer { NotificationCenter.default.removeObserver(observer) }
        try click(sheet, button: button)
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            try await Task.sleep(for: .milliseconds(50))
            if let overlay = NSApp.windows.first(where: {
                $0.isVisible && !existing.contains(ObjectIdentifier($0)) && $0.frame.width >= 240
            }) {
                try await Task.sleep(for: .milliseconds(230))
                try await test(sheet, overlay)
                XCTAssertTrue(parent.attachedSheet === sheet)
                return
            }
        } while ContinuousClock.now < deadline
        XCTFail("No choice popover appeared")
    }

    func testContextMenuPreservesPrimaryButtonAndOpensAtSecondaryClick() async throws {
        for button in [Click.secondary, .control] {
            var primary = 0, secondary = 0
            let view = Button("远端地址") { primary += 1 }.buttonStyle(.plain)
                .inkContextMenu { [.init("复制远端地址") { secondary += 1 }] }
            try await exercise(view, button: button) { sheet, overlay in
                XCTAssertEqual(primary, 0)
                try click(overlay)
                try await waitForDismissal(overlay)
                XCTAssertEqual(secondary, 1)
                try click(sheet)
                XCTAssertEqual(primary, 1)
            }
        }
    }

    func testContextMenuOverSelectableText() async throws {
        var copied = false
        let view = Text("测试消息").textSelection(.enabled)
            .inkContextMenu { [.init("复制消息") { copied = true }] }
        try await exercise(view, button: .secondary) { _, overlay in
            try click(overlay)
            try await waitForDismissal(overlay)
            XCTAssertTrue(copied)
        }
    }

    func testActionCanPresentAnotherSheet() async throws {
        try await exercise(MenuWithSheet()) { sheet, overlay in
            try click(overlay)
            try await Task.sleep(for: .milliseconds(500))
            try await waitForDismissal(overlay)
            XCTAssertNotNil(sheet.attachedSheet)
        }
    }

    func testConversationSummaryOpensActivityWithoutNativeMenu() async throws {
        for compact in [false, true] {
            var actions: [ConversationMenu.Action] = []
            try await exercise(MoreButton(compact: compact) { actions.append($0) }) { _, overlay in
                XCTAssertTrue(actions.isEmpty)
                try click(overlay, width: compact ? 274 : 304, fromTop: 17)
                try await waitForDismissal(overlay)
                XCTAssertEqual(actions, [.activity])
            }
        }
    }

    func testKeyboardSkipsNotesAndDisabledActions() async throws {
        var picked = false
        let menu = InkMenu {
            [
                .init("开始") { XCTFail("Wrong action") },
                .note("说明"), .divider,
                .init("禁用", disabled: true) { XCTFail("Disabled action fired") },
                .init("结束") { picked = true }
            ]
        } label: { Text("更多") }.buttonStyle(.plain)
        try await exercise(menu) { _, overlay in
            try await press([("\u{F701}", 125), ("\r", 36)], in: overlay)
            XCTAssertTrue(picked)
            try await waitForDismissal(overlay)
        }
    }

    private func press(_ keys: [(String, UInt16)], in window: NSWindow) async throws {
        for (key, code) in keys {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)
                window.sendEvent(try XCTUnwrap(event))
            }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    func testMiniReplyStripAndSingleActionFallback() async throws {
        for count in [1, 3] {
            var picked: [Int] = []
            let menu = InkMenu(compact: true) {
                (0..<count).map { index in
                    InkMenuItem.shortcut("操作 \(index)", symbol: "doc.on.doc") { picked.append(index) }
                }
            } label: { Text("回复") }.buttonStyle(.plain)
            try await exercise(menu) { _, overlay in
                XCTAssertLessThan(overlay.frame.height, 110)
                try click(overlay)
                try await waitForDismissal(overlay)
                XCTAssertEqual(picked, [count / 2])
            }
        }
    }

    func testShortcutArrowsAndReturningFromSubmenu() async throws {
        var picked: [Int] = []
        let menu = InkMenu {
            [
                .shortcut("图片或文档", symbol: "photo") { picked.append(1) },
                .shortcut("粘贴图片", symbol: "doc.on.clipboard") { picked.append(2) },
                .divider,
                .submenu("模板", symbol: "text.alignleft") { [.init("示例") { picked.append(3) }] }
            ]
        } label: { Text("附件") }.buttonStyle(.plain)
        try await exercise(menu) { _, overlay in
            let right = ("\u{F703}", UInt16(124)), left = ("\u{F702}", UInt16(123))
            try await press([right, left, right, ("\u{F701}", 125), right, left], in: overlay)
            XCTAssertTrue(overlay.isVisible)
            XCTAssertTrue(picked.isEmpty)
            try await press([("\u{F700}", 126), ("\r", 36)], in: overlay)
            XCTAssertEqual(picked, [2])
            try await waitForDismissal(overlay)
        }
    }

    func testNarrowSegmentsAndLongDropdownUseBoundSelection() async throws {
        // Seven rows are visible. Pick a neighbour of the selected row at each position.
        for (start, row, expected) in [(0, 1, 1), (500, 4, 501), (999, 5, 998)] {
            let segmented = start == 0
            var selected = start
            let view = InkChoice(title: "选择", selection: Binding(get: { selected }, set: { selected = $0 }),
                                 options: Array(0..<(segmented ? 40 : 1000)), segmented: segmented, compact: true) { "选项 \($0)" }
            try await exercise(view) { _, overlay in
                XCTAssertEqual(selected, start)
                XCTAssertLessThan(overlay.frame.height, 360)
                try click(overlay, width: 268, fromTop: (CGFloat(row) + 0.5) * 29)
                try await waitForDismissal(overlay)
                XCTAssertEqual(selected, expected)
            }
        }
    }

    func testDisabledActionAndSubmenuBackDoNotDismissOrPerformActions() async throws {
        var picked = ""
        let menu = InkMenu {
            [
                .init("不可用", disabled: true) { XCTFail("Disabled action fired") },
                .submenu("模板") { [.note("内置"), .init("测试模板") { picked = "template" }] },
                .divider,
                .init("其他") { picked = "other" }
            ]
        } label: { Text("添加附件") }.buttonStyle(.plain)
        try await exercise(menu) { _, overlay in
            try click(overlay, fromTop: 16)
            XCTAssertTrue(overlay.isVisible)
            try click(overlay, fromTop: 32 + 16)
            try await Task.sleep(for: .milliseconds(260))
            try click(overlay, fromTop: 16)
            try await Task.sleep(for: .milliseconds(260))
            XCTAssertTrue(overlay.isVisible)
            XCTAssertTrue(picked.isEmpty)
            try click(overlay, fromTop: 32 + 16)
            try await Task.sleep(for: .milliseconds(260))
            try click(overlay, fromTop: 32 + 11 + 24 + 16)
            try await waitForDismissal(overlay)
            XCTAssertEqual(picked, "template")
        }
    }
}
