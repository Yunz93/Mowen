// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

@Observable private final class ScrollFixture {
    var chat = Conversation()
    var following = true
    var running = false
    var width: CGFloat = 786
    let resize = UUID()

    func startTurn() {
        chat.messages.append(Message(id: UUID(), role: .user, text: "继续", images: [], interrupted: false, model: nil))
        chat.messages.append(Message(id: UUID(), role: .assistant, text: "", images: [], interrupted: false, model: nil))
        running = true
    }

    func append(_ text: String) {
        chat.messages[chat.messages.count - 1].text += text
    }
}

private struct ScrollPreview: View {
    @Bindable var state: ScrollFixture
    let compact: Bool

    var body: some View {
        Transcript(chat: state.chat, running: state.running,
                   palette: Palette(.light, accent: .clay, glass: false), compact: compact,
                   failure: nil, retry: {}, fork: { _ in }, suggest: { _ in }, seed: { _ in },
                   addImage: {}, following: $state.following, resizeFollowID: state.resize)
            .frame(width: compact ? 326 : state.width, height: compact ? 216 : 440)
    }
}

@MainActor
final class TranscriptScrollTests: XCTestCase {
    func testMiniFollowsConsecutiveBurstsAndRespectsReadingHistory() async throws {
        try await exercise(compact: true)
    }

    func testMainFollowsBurstsAcrossInspectorWidthsAndRespectsReadingHistory() async throws {
        try await exercise(compact: false)
    }

    private func exercise(compact: Bool) async throws {
        let state = ScrollFixture()
        let section = "## 西湖\n\n" + String(repeating: "从断桥出发，穿过白堤，沿湖步行至孤山。\n\n", count: 4)
        for _ in 0..<6 {
            state.startTurn()
            state.append(section)
        }
        state.running = false
        let host = NSHostingView(rootView: ScrollPreview(state: state, compact: compact))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        func findScroll(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.compactMap { findScroll(in: $0) }.first
        }
        func settle(until ready: () -> Bool = { true }, line: UInt = #line) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            var last: NSRect?
            repeat {
                try await Task.sleep(for: .milliseconds(30))
                host.layoutSubtreeIfNeeded()
                // Wait for the layout and its scroll notification, not a single stale frame.
                let visible = findScroll(in: host)?.documentVisibleRect
                if ready(), let visible {
                    if visible == last { return }
                    last = visible
                } else {
                    last = nil
                }
            } while ContinuousClock.now < deadline
            let view = findScroll(in: host)
            XCTFail("Scroll did not settle. Frame \(String(describing: view?.frame)), visible \(String(describing: view?.documentVisibleRect)), document \(String(describing: view?.documentView?.frame)), following \(state.following)", line: line)
        }
        try await settle()
        let scroll = try XCTUnwrap(findScroll(in: host))
        let document = try XCTUnwrap(scroll.documentView)
        var gap: CGFloat { document.frame.height - scroll.documentVisibleRect.maxY }
        var pinned: Bool { state.following && abs(gap) <= 1 }
        try await settle { pinned }
        for _ in 0..<2 {
            state.startTurn()
            state.append(String(repeating: section, count: 9))
            try await settle { pinned }
            state.width = 424
            state.append(String(repeating: section, count: 6))
            // Always-visible scrollbars consume content width inside the scroll view.
            try await settle { pinned && scroll.frame.width == (compact ? 326 : 424) }
            state.width = 786
            state.append(String(repeating: section, count: 4))
            try await settle { pinned && scroll.frame.width == (compact ? 326 : 786) }
            let previous = document.frame.height
            state.append(String(repeating: section, count: 12))
            // No more input events. The asynchronous Markdown pass must itself keep the tail visible.
            try await settle { document.frame.height > previous + 440 && pinned }
            state.running = false
            try await settle { pinned }
        }

        let beforeTurn = document.frame.height
        state.startTurn()
        state.append(section)
        try await settle { document.frame.height > beforeTurn && pinned }
        document.scroll(NSPoint(x: 0, y: scroll.documentVisibleRect.minY - 320))
        try await settle { !state.following && gap >= 319 }
        let reading = scroll.documentVisibleRect.minY
        let previous = document.frame.height
        state.append(String(repeating: section, count: 4))
        try await settle { document.frame.height > previous }
        XCTAssertEqual(scroll.documentVisibleRect.minY, reading, accuracy: 1)
        XCTAssertFalse(state.following)

        document.scroll(NSPoint(x: 0, y: document.frame.height - scroll.contentSize.height))
        try await settle { pinned }
        state.append(section)
        try await settle { pinned }
    }
}
