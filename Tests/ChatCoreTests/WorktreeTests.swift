// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class WorktreeTests: XCTestCase {
    @MainActor
    func testWorktreeIsolationAndReopen() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repo = root.appendingPathComponent("项目 A", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ChatStore(directory: root)
        XCTAssertTrue(store.addProject(repo, trusted: true))
        let project = try XCTUnwrap(store.library.currentProject)
        let main = store.library.current
        let unavailable = await store.createWorktree(project)
        XCTAssertFalse(unavailable)
        XCTAssertEqual(store.library.selected, main.id)
        func git(_ args: String...) throws {
            let cmd = Process()
            cmd.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            cmd.arguments = ["-C", repo.path, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                             "-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null"] + args
            try cmd.run()
            cmd.waitUntilExit()
            XCTAssertEqual(cmd.terminationStatus, 0)
        }
        try git("init", "-q")
        let file = repo.appendingPathComponent("example")
        try Data("initial".utf8).write(to: file)
        try git("add", "example")
        try git("commit", "-qm", "fixture")
        try Data("private".utf8).write(to: file)
        try git("add", "example")
        let original = try WorkspaceGit(root: repo).summary()
        store.setPolicy(.unrestricted, for: main.id)
        let created = await store.createWorktree(project)
        XCTAssertTrue(created, store.commandError ?? "failed to create checkout")
        let current = store.library.current
        let tree = try XCTUnwrap(current.worktree)
        XCTAssertEqual(current.project, project.id)
        XCTAssertEqual(store.effectivePolicy(for: current), .ai)
        XCTAssertEqual(try WorkspaceGit(root: repo).summary(), original)
        let dir = try store.installer.workspace(for: current)
        XCTAssertEqual(try WorkspaceGit(root: dir).summary()?.branch, tree.initialBranch)
        let copy = dir.appendingPathComponent("example")
        XCTAssertEqual(try String(contentsOf: copy), "initial")
        try Data("independent".utf8).write(to: copy)
        XCTAssertEqual(try String(contentsOf: file), "private")
        XCTAssertEqual(store.library.workspaceRuns(for: main, active: [main.id, current.id]), [main.id])
        store.shutdown()
        let reopened = ChatStore(directory: root)
        defer { reopened.shutdown() }
        XCTAssertEqual(reopened.library.current.worktree, tree)
        XCTAssertEqual(try reopened.installer.workspace(for: reopened.library.current), dir)
        reopened.newConversation()
        XCTAssertEqual(reopened.library.current.workspace, main.workspace)
        XCTAssertNil(reopened.library.current.worktree)
        reopened.delete(current.id)
        XCTAssertEqual(try String(contentsOf: copy), "independent")
        try FileManager.default.moveItem(at: dir, to: root.appendingPathComponent("relocated"))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        XCTAssertThrowsError(try reopened.installer.workspace(for: current))
    }
}
