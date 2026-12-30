// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class ProjectTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    @MainActor
    func testProjectMembershipAndTrustSurviveRestart() async throws {
        let root = try directory()
        let folder = try directory()
        let store = ChatStore(directory: root)
        let independent = store.library.selected
        // Reproduce a pre-archive independent workspace, without assigning a project.
        XCTAssertTrue(store.dispatch(Command(op: "workspace", directory: folder.path)))
        XCTAssertTrue(store.addProject(folder, trusted: false))
        let project = try XCTUnwrap(store.library.currentProject)
        XCTAssertFalse(project.trusted)
        XCTAssertEqual(store.library.current.policy, .ai)
        let first = store.library.selected
        store.setPolicy(.always)
        store.newConversation()
        let second = store.library.selected
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(store.library.current.policy, .ai)
        XCTAssertEqual(store.library.current.workspace, project.directory)
        store.trustProject(project.id, trusted: true)
        let reopened = ChatStore(directory: root)
        XCTAssertTrue(reopened.library.currentProject?.trusted == true)
        reopened.select(first)
        XCTAssertTrue(reopened.library.currentProject?.trusted == true)
        XCTAssertEqual(reopened.library.current.policy, .always)
        reopened.select(independent)
        XCTAssertNil(reopened.library.currentProject)
        XCTAssertEqual(reopened.library.current.policy, .request)
        reopened.delete(first)
        reopened.delete(second)
        XCTAssertEqual(reopened.library.projects.count, 1)
        reopened.projectChat(project.id)
        XCTAssertTrue(reopened.library.currentProject?.trusted == true)
        reopened.trustProject(project.id, trusted: false)
        XCTAssertFalse(try XCTUnwrap(reopened.library.currentProject).trusted)
        reopened.removeProject(project.id)
        XCTAssertTrue(reopened.library.projects.isEmpty)
        XCTAssertNil(reopened.library.current.project)
        XCTAssertEqual(reopened.library.current.workspace, project.directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    @MainActor
    func testFastIsIndependentAndLimitedToSupportedProviders() async throws {
        let root = try directory()
        let store = ChatStore(directory: root)
        let model = "gpt-5.6-luna"
        store.configure(Service(endpoint: "https://api.openai.com/v1/chat/completions", model: model))
        XCTAssertTrue(store.fastAvailable)
        store.think(.high)
        store.setFast(true)
        XCTAssertTrue(store.library.current.fast)
        let reopened = ChatStore(directory: root)
        XCTAssertEqual(reopened.library.current.thinking, .high)
        XCTAssertTrue(reopened.library.current.fast)
        reopened.configure(Service(endpoint: "https://other.invalid/v1/chat/completions", model: model))
        XCTAssertFalse(reopened.fastAvailable)
        XCTAssertFalse(reopened.library.current.fast)
        reopened.setFast(true)
        XCTAssertFalse(reopened.library.current.fast)
        reopened.configure(Service(endpoint: "https://api.openai.com/v1/chat/completions", model: "unknown"))
        XCTAssertFalse(reopened.fastAvailable)
    }
}

extension ProjectTests {
    @MainActor
    func testTemporaryAccessIsChatScopedAndRestoresCustomPolicy() throws {
        let root = try directory()
        let store = ChatStore(directory: root)
        let id = store.library.selected
        store.setPolicy(.always)
        store.setPolicy(.unrestricted, for: id)
        XCTAssertEqual(store.effectivePolicy(for: store.library.current), .unrestricted)
        XCTAssertEqual(store.library.current.policy, .always)
        store.create()
        let other = store.library.selected
        XCTAssertEqual(store.effectivePolicy(for: store.library.current), .request)
        store.setPolicy(.unrestricted, for: id)
        XCTAssertNotNil(store.commandError)
        XCTAssertEqual(store.effectivePolicy(for: store.library.current), .request)
        store.select(id)
        XCTAssertEqual(store.effectivePolicy(for: store.library.current), .unrestricted)
        store.setPolicy(.risk, for: id)
        XCTAssertEqual(store.effectivePolicy(for: store.library.current), .risk)
        store.setPolicy(.unrestricted, for: id)
        store.shutdown()
        let reopened = ChatStore(directory: root)
        defer { reopened.shutdown() }
        XCTAssertEqual(reopened.effectivePolicy(for: reopened.library.current), .risk)
        reopened.select(other)
        XCTAssertEqual(reopened.effectivePolicy(for: reopened.library.current), .request)
        XCTAssertEqual(ApprovalPolicy.custom, [.always, .risk, .disabled])
    }
}

extension ProjectTests {
    @MainActor
    func testRevocationSurvivesUnavailableStorageAndMissingMarker() throws {
        let root = try directory(), folder = try directory()
        let store = ChatStore(directory: root)
        XCTAssertTrue(store.addProject(folder, trusted: true))
        let id = try XCTUnwrap(store.library.currentProject?.id)
        let db = root.appendingPathComponent("chats.sqlite")
        let backup = root.appendingPathComponent("backup.sqlite")
        try FileManager.default.moveItem(at: db, to: backup)
        try FileManager.default.createDirectory(at: db, withIntermediateDirectories: false)
        store.trustProject(id, trusted: false)
        XCTAssertNotNil(store.storageError)
        XCTAssertEqual(store.library.currentProject?.trusted, false)
        try FileManager.default.removeItem(at: root.appendingPathComponent("revoked-" + id.uuidString.lowercased()))
        try FileManager.default.removeItem(at: db)
        try FileManager.default.moveItem(at: backup, to: db)
        let reopened = ChatStore(directory: root)
        XCTAssertEqual(reopened.library.currentProject?.trusted, false)
        XCTAssertNil(reopened.storageError)
        reopened.trustProject(id, trusted: true)
        XCTAssertEqual(ChatStore(directory: root).library.currentProject?.trusted, true)
    }
}

extension ProjectTests {
    @MainActor
    func testProjectRemovalKeepsIndependentChatAtSamePathAndOtherProject() throws {
        let root = try directory()
        let folder = try directory()
        let store = ChatStore(directory: root)
        // Reproduce a pre-archive independent workspace, without assigning a project.
        XCTAssertTrue(store.dispatch(Command(op: "workspace", directory: folder.path)))
        let independent = store.library.selected
        XCTAssertTrue(store.addProject(folder, trusted: true))
        let project = try XCTUnwrap(store.library.currentProject)
        let first = store.library.selected
        store.pin(first)
        store.newConversation()
        let second = store.library.selected
        XCTAssertTrue(store.addProject(try directory(), trusted: false))
        let kept = store.library.selected
        store.removeProject(project.id)
        XCTAssertNil(store.storageError)
        XCTAssertEqual(store.library.selected, kept)
        XCTAssertEqual(store.library.chats.map(\.id), [kept, independent])
        let reopened = ChatStore(directory: root)
        XCTAssertEqual(reopened.library.selected, kept)
        XCTAssertEqual(reopened.library.projects.count, 1)
        XCTAssertEqual(reopened.library.chats.map(\.id), [kept, independent])
        XCTAssertFalse(reopened.library.chats.contains { [first, second].contains($0.id) })
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }
}
