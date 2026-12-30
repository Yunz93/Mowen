// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class FourStageTests: XCTestCase {
    private func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root.resolvingSymlinksInPath()
    }

    private func change(_ path: String, _ initial: String? = nil) -> TurnReport.Change {
        .init(path: path, kind: initial == nil ? "added" : "modified", original: initial, result: "更新", after: nil, mode: nil)
    }

    func testDeliveryPreflightBlocksWholeSelectionOnConflictOrSymlink() throws {
        let root = try scratch()
        let checkpoint = root.appendingPathComponent("undo.json")
        let path = root.appendingPathComponent("local.txt")
        try Data("é".utf8).write(to: path)
        let first = change("new.txt")
        XCTAssertThrowsError(try Delivery.commit([first, change("local.txt", "e\u{301}")], root: root, checkpoint: checkpoint))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(first.path).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: checkpoint.path))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: path)
        for name in ["alias", ".git/config", "../outside", "a//b"] {
            XCTAssertThrowsError(try Delivery.commit([change(name)], root: root, checkpoint: checkpoint))
        }
        XCTAssertEqual(try Data(contentsOf: path), Data("é".utf8))
    }

    func testDeliveryAppliesExactBytesAndRestoresOnlyUnchangedFiles() throws {
        let root = try scratch()
        let checkpoint = root.appendingPathComponent("undo.json")
        let path = root.appendingPathComponent("memo.txt")
        let original = "初始\r\n"
        try Data(original.utf8).write(to: path)
        try Delivery.commit([change("memo.txt", original), change("new/log.txt")], root: root, checkpoint: checkpoint)
        XCTAssertEqual(try Data(contentsOf: path), Data("更新".utf8))
        let other = root.appendingPathComponent("new/log.txt")
        XCTAssertEqual(try Data(contentsOf: other), Data("更新".utf8))
        let report = try TurnReport.read(checkpoint)
        XCTAssertEqual(report.changes.count, 2)
        try report.restore(report.changes[0], root: root)
        XCTAssertEqual(try Data(contentsOf: path), Data(original.utf8))
        try Data("后续编辑".utf8).write(to: other)
        XCTAssertThrowsError(try report.restore(report.changes[1], root: root))
        XCTAssertThrowsError(try Delivery.commit([change("another.txt")], root: root, checkpoint: checkpoint))
    }

    func testHistoryCacheRefreshesContentAndOrder() {
        let now = Date()
        var chats = (0..<10000).map { index in
            var chat = Conversation()
            chat.updated = now.addingTimeInterval(-Double((index * 7919) % 10000))
            return chat
        }
        let order = HistoryOrder()
        let start = ContinuousClock.now
        let cold = order.groups(chats, now: now)
        let time = ContinuousClock.now
        chats[0].name = "新回复"
        let warm = order.groups(chats, now: now)
        let end = ContinuousClock.now
        print("metric=history10000 cold=\(time-start) warm=\(end-time)")
        XCTAssertEqual(cold.first?.chats.first?.id, warm.first?.chats.first?.id)
        XCTAssertEqual(warm.first?.chats.first?.title, "新回复")
        chats[1].pinned = true
        XCTAssertEqual(order.groups(chats, now: now).first?.chats.first?.id, chats[1].id)
        XCTAssertEqual(order.groups(chats, now: now.addingTimeInterval(864000)).last?.id, .earlier)
    }

    func testSearchScopesAndMessageDestination() async throws {
        var chat = Conversation()
        chat.name = "单聊"
        chat.project = UUID()
        let id = UUID()
        chat.messages = [Message(id: id, role: .user, text: "审批", images: [Data()], interrupted: false, model: nil)]
        var old = Conversation()
        old.updated = .distantPast
        for scope in [HistoryHit.Scope.attachments, .week, .project(try XCTUnwrap(chat.project))] {
            let hits = try await HistoryHit.search([old, chat], query: "", scope: scope)
            XCTAssertEqual(hits.map(\.id), [chat.id])
        }
        let results = try await HistoryHit.search([chat], query: "审批")
        XCTAssertEqual(results.first?.location, .message(id))
    }

    @MainActor func testBackgroundPollingAndLowPower() async {
        XCTAssertLessThan(ChatStore.pollInterval(visible: true, lowPower: false), ChatStore.pollInterval(visible: false, lowPower: false))
        XCTAssertLessThan(ChatStore.pollInterval(visible: false, lowPower: false), ChatStore.pollInterval(visible: false, lowPower: true))
    }
}
