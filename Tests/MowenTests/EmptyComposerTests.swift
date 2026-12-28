// SPDX-License-Identifier: MPL-2.0
@testable import ChatCore
@testable import Mowen
import XCTest

final class EmptyComposerTests: XCTestCase {
    @MainActor
    func testBlankStartupAndLastRemovalHaveNoHistoryEvenAfterRestart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ChatStore(directory: root)
        let empty = RecoveryState()
        let initial = store.library.selected
        XCTAssertTrue(empty.history(in: store.library).isEmpty)
        XCTAssertTrue(store.addProject(folder, trusted: false))
        let project = try XCTUnwrap(store.library.currentProject)
        let id = store.library.selected
        XCTAssertTrue(empty.history(in: store.library).isEmpty)
        store.delete(initial)
        store.rename(id, name: "Work")
        XCTAssertEqual(empty.history(in: store.library).map(\.id), [id])
        store.removeProject(project.id)
        XCTAssertNil(store.storageError)
        XCTAssertNil(store.library.current.project)
        XCTAssertFalse(store.library.chats.contains { $0.id == id })
        XCTAssertTrue(empty.history(in: store.library).isEmpty)
        let reopened = ChatStore(directory: root)
        XCTAssertFalse(reopened.locked)
        XCTAssertTrue(empty.history(in: reopened.library).isEmpty)
        reopened.pin(reopened.library.selected)
        XCTAssertEqual(empty.history(in: reopened.library).count, 1)
        reopened.delete(reopened.library.selected)
        XCTAssertTrue(empty.history(in: reopened.library).isEmpty)
    }

    func testRecoveryShowsDraftsAndLinkedChatsButNotUnusedComposers() {
        var library = Library()
        let id = library.selected
        var recovery = RecoveryState(drafts: [id: Draft(text: "pending")])
        XCTAssertEqual(recovery.history(in: library).map(\.id), [id])
        recovery.drafts[id] = Draft()
        XCTAssertTrue(recovery.history(in: library).isEmpty)
        recovery.rules = [.init(chat: id, root: URL(fileURLWithPath: "/tmp"), original: nil, text: "rule")]
        XCTAssertEqual(recovery.history(in: library).map(\.id), [id])
        var child = Conversation()
        child.supervisor = id
        library.chats.append(child)
        XCTAssertEqual(RecoveryState().history(in: library).map(\.id), [id, child.id])
    }
}
