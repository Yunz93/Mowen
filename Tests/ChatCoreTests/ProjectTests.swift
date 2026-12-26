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
        store.setWorkspace(folder)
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
        XCTAssertEqual(reopened.library.current.policy, .always)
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
