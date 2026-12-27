// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class BranchTests: XCTestCase {
    private func turn(_ text: String) -> [Message] {
        [Message(id: UUID(), role: .user, text: text, images: [], interrupted: false, model: nil),
         Message(id: UUID(), role: .assistant, text: "ok", images: [], interrupted: false, model: nil)]
    }

    func testNestedForksAndCollapsedBranchesUseIDs() {
        var library = Library()
        var root = library.current, child = Conversation(), sibling = Conversation(), leaf = Conversation()
        root.messages = turn("same") + turn("second")
        child.parent = root.id
        sibling.parent = root.id
        leaf.parent = child.id
        child.messages = Array(root.messages.prefix(2)) + turn("second")
        sibling.messages = root.messages
        leaf.messages = child.messages + turn("leaf")
        library.chats = [leaf, child, root, sibling, Conversation()]
        library.selected = leaf.id
        let tree = ConversationBranch.family(in: library)
        XCTAssertEqual(tree.map(\.id), [root.id, child.id, leaf.id, sibling.id])
        XCTAssertEqual(tree.map(\.depth), [0, 1, 2, 1])
        XCTAssertEqual(tree.map(\.forkTurn), [nil, 1, 2, 2])
        XCTAssertEqual(ConversationBranch.family(in: library, collapsed: [child.id]).count, 3)
        library.chats.removeAll { $0.id == root.id }
        let orphans = ConversationBranch.family(in: library)
        XCTAssertEqual(orphans.map(\.id), [child.id, leaf.id, sibling.id])
        XCTAssertTrue(orphans[0].missingParent)
        library.chats[1].parent = leaf.id
        XCTAssertEqual(ConversationBranch.family(in: library).count, 2)
    }

    func testTurnHistorySuppressesLiveAndDoesNotOfferInterruptedForks() {
        var chat = Conversation()
        chat.messages = turn("one") + turn("two") + turn("three")
        chat.messages[3].interrupted = true
        let live = ConversationTurn.history(chat, running: true)
        XCTAssertEqual(live.map(\.number), [2, 1])
        XCTAssertEqual(live.filter(\.completed).map(\.prompt), ["one"])
        XCTAssertEqual(ConversationTurn.history(chat, running: false).first?.id, chat.messages.last?.id)
    }

    func testHistoricalComparisonUsesSavedBytesAndLegacyReportsRemainReadable() throws {
        let record = """
        {"identity":"test","partial":false,"copies":true,"changes":[
          {"kind":"modified","path":"file","original":"old","result":"new"},
          {"kind":"added","path":"created","result":"hello"},
          {"kind":"deleted","path":"deleted","original":"bye"},
          {"kind":"modified","path":"legacy","original":"before"}]}
        """
        let report = try JSONDecoder().decode(TurnReport.self, from: Data(record.utf8))
        let diff = try report.changes[0].comparison()
        XCTAssertEqual(diff.added, 1)
        XCTAssertEqual(diff.removed, 1)
        XCTAssertEqual(try report.changes[1].comparison().added, 1)
        XCTAssertEqual(try report.changes[2].comparison().removed, 1)
        XCTAssertFalse(report.changes[3].comparable)
        XCTAssertThrowsError(try report.changes[3].comparison())
        XCTAssertTrue(report.canRestore(report.changes[3]))
    }
}
