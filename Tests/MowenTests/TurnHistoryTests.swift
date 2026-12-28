// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

final class TurnHistoryTests: XCTestCase {
    @MainActor
    func testBranchesAndTurnPanelsInBothWindowSizes() async throws {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var library = Library()
        var chat = library.current
        chat.name = "Review"
        for i in 1...8 {
            chat.messages += [Message(id: UUID(), role: .user, text: "Test \(i) " + String(repeating: "Long prompt ", count: 20),
                                      images: [], interrupted: false, model: nil),
                              Message(id: UUID(), role: .assistant, text: "OK", images: [], interrupted: false, model: nil)]
        }
        chat.workspace = dir.path
        library.chats = [chat]
        let bridge = Bridge()
        _ = try bridge.call(Command(op: "open", directory: dir.path, initial: library))
        _ = try bridge.call(Command(op: "shutdown"))
        let store = ChatStore(directory: dir)
        defer { store.shutdown() }
        XCTAssertEqual(store.library.current.id, chat.id)
        store.fork(chat.messages[9].id)
        store.fork(chat.messages[5].id)
        let leaf = store.library.selected
        XCTAssertEqual(ConversationBranch.family(in: store.library).map(\.forkTurn), [nil, 5, 3])
        store.select(chat.id)
        XCTAssertEqual(store.library.current.messages.count, 16)
        let report = """
        {"identity":"fixture","copies":true,"partial":false,"changes":[
        {"kind":"modified","path":"Sources/App/ContentView.swift","original":"let width = 300","result":"let width = 320"}]}
        """
        let path = dir.appendingPathComponent(chat.messages[9].id.uuidString.lowercased() + ".json")
        let turns = ConversationTurn.history(chat, running: false)
        XCTAssertTrue(TurnHistory.recordedTurns(turns, in: dir).isEmpty)
        try Data(report.utf8).write(to: path)
        XCTAssertEqual(TurnHistory.recordedTurns(turns, in: dir).map(\.number), [5])
        let latest = dir.appendingPathComponent(chat.messages[15].id.uuidString.lowercased() + ".json")
        try Data(report.utf8).write(to: latest)
        XCTAssertEqual(TurnHistory.recordedTurns(turns, in: dir).map(\.number), [8, 5])
        let running = ConversationTurn.history(chat, running: true)
        XCTAssertEqual(TurnHistory.recordedTurns(running, in: dir).map(\.number), [5])
        let change = try XCTUnwrap(TurnReport.read(path).changes.first)
        for compact in [true, false] {
            let palette = Palette(compact ? .dark : .light, accent: .clay, glass: false)
            func check<V: View>(_ name: String, _ panel: V) async throws {
                let host = NSHostingView(rootView: panel.environment(\.inkPalette, palette)
                    .environment(\.colorScheme, compact ? .dark : .light)
                    .foregroundStyle(palette.ink).background(palette.canvas))
                let win = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                   styleMask: .borderless, backing: .buffered, defer: false)
                win.contentView = host
                defer { win.contentView = nil }
                try await Task.sleep(for: .milliseconds(280))
                win.setContentSize(host.fittingSize)
                host.layoutSubtreeIfNeeded()
                XCTAssertLessThanOrEqual(host.fittingSize.width, compact ? 326 : 860, name)
                XCTAssertLessThanOrEqual(host.fittingSize.height, compact ? 430 : 630, name)
                if let path = ProcessInfo.processInfo.environment["MOWEN_HISTORY_PREVIEW"],
                   let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: image)
                    try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)
                        .appendingPathComponent("\(name)-\(compact).png"))
                }
            }
            store.select(leaf)
            try await check("branches", ConversationBranches(store: store, compact: compact, close: {}))
            try await check("history", TurnHistory(chat: chat, folder: dir, root: dir, compact: compact,
                                                   running: false, busy: false, close: {}))
            try await check("comparison", TurnComparison(item: change, compact: compact, close: {}))
        }
    }
}
