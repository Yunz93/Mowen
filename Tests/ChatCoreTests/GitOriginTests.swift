// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class GitOriginTests: XCTestCase {
    private func repository() throws -> WorkspaceGit {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let git = WorkspaceGit(root: root)
        try git.apply(.initialize, expected: nil)
        return git
    }

    @discardableResult
    private func run(_ git: WorkspaceGit, _ args: String...) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", git.root.path] + args
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: result, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    func testDeliveryIsBoundToAcceptedPlanProjectAndGitHead() throws {
        let git = try repository()
        try run(git, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "Base")
        let base = try run(git, "rev-parse", "HEAD")
        let folder = try ProjectFolder(git.root)
        let id = UUID().uuidString
        let target = try JSONDecoder().decode(LocalProject.self, from: JSONSerialization.data(withJSONObject:
            ["id": id, "directory": folder.directory, "identity": folder.fingerprint]))
        let spec: [String: Any] = ["id":"T1", "title":"说明", "skill":"写作", "instruction":"描述", "check":"核对",
                                   "op":"write", "path":"memo.txt", "source":"", "deps":[], "independent":false]
        let work: [String: Any] = ["spec":spec, "version":1, "reason":"", "state":"done", "locked":false, "moved":false]
        let candidate: [String: Any] = ["id":UUID().uuidString, "plan":1, "folder":"", "digest":"test", "command":"",
                                        "log":"", "identity":"", "files":["memo.txt":"分支内容", "extra.txt":"不应写入"]]
        func make(_ phase: String, _ rev: String) throws -> Delivery {
            let run: [String: Any] = [
                "id":UUID().uuidString, "lead":UUID().uuidString, "project":id, "schema":8, "revision":1,
                "plan":1, "requests":1, "tools":0, "moves":0, "goal":"交付", "phase":phase, "summary":"", "test":"",
                "paused":false, "auto":false, "repair":false, "corrected":false, "approved":1, "bots":[], "away":[],
                "tasks":[work], "history":[], "events":[], "attempts":[], "candidates":[candidate],
                "input":["directory":folder.directory, "identity":folder.fingerprint, "base":rev, "paths":[], "files":[:]],
                "speeches":[:], "questions":[], "brief":[]
            ]
            return try Delivery(run: JSONDecoder().decode(ProjectRun.self, from: JSONSerialization.data(withJSONObject: run)))
        }
        let outside = git.root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: outside) }
        let report = outside.appendingPathComponent("undo.json")
        let tree = outside.appendingPathComponent("branch")
        let ready = try make("ready", base)
        XCTAssertThrowsError(try ready.apply(["T1"], to: target, checkpoint: report))
        let stale = try make("accepted", "old")
        XCTAssertThrowsError(try stale.apply(["T1"], to: target, checkpoint: report))
        let approved = try make("accepted", base)
        try approved.apply(["T1"], to: target, checkpoint: report, branch: tree)
        XCTAssertEqual(try String(contentsOf: tree.appendingPathComponent("memo.txt")), "分支内容")
        XCTAssertFalse(FileManager.default.fileExists(atPath: tree.appendingPathComponent("extra.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: git.root.appendingPathComponent("memo.txt").path))
        XCTAssertEqual(try run(git, "rev-parse", "HEAD"), base)
        try approved.apply(["T1"], to: target, checkpoint: outside.appendingPathComponent("direct.json"))
        XCTAssertEqual(try String(contentsOf: git.root.appendingPathComponent("memo.txt")), "分支内容")
    }

    func testAddThenEditDoesNotTouchUpstreamOrPushURL() throws {
        let git = try repository()
        let upstream = "https://example.invalid/team/project.git"
        try run(git, "remote", "add", "upstream", upstream)
        let empty = try XCTUnwrap(git.summary()).origin
        XCTAssertTrue(empty.address.isEmpty)
        try git.setOrigin("  git@example.invalid:team/app.git\n", expected: empty)
        let first = try XCTUnwrap(git.summary()).origin
        XCTAssertEqual(first.address, "git@example.invalid:team/app.git")
        XCTAssertEqual(first.pushAddresses, [first.address])
        XCTAssertThrowsError(try git.setOrigin(upstream, expected: empty))
        let push = "ssh://git@example.invalid:2222/shared/project.git"
        try run(git, "remote", "set-url", "--push", "origin", push)
        XCTAssertThrowsError(try git.setOrigin(upstream, expected: first))
        let split = try XCTUnwrap(git.summary()).origin
        XCTAssertTrue(split.separatePush)
        try git.setOrigin(upstream, expected: split)
        let edited = try XCTUnwrap(git.summary()).origin
        XCTAssertEqual(edited.address, upstream)
        XCTAssertEqual(edited.pushAddresses, [push])
        let fetch = "git@mirror:/srv/team.git"
        try git.setOrigin(fetch, expected: edited)
        XCTAssertEqual(try run(git, "config", "remote.origin.url"), fetch)
        XCTAssertEqual(try run(git, "config", "remote.upstream.url"), upstream)
        XCTAssertEqual(try run(git, "config", "remote.origin.fetch"), "+refs/heads/*:refs/remotes/origin/*")
        XCTAssertTrue(try run(git, "branch", "-r").isEmpty)
    }

    func testValidateBeforeWriting() throws {
        let git = try repository()
        let empty = try XCTUnwrap(git.summary()).origin
        for invalid in ["", "--push", "ext::command", "https://", "ftp://host/repo", "a\nb", "user:secret@host:path",
                        "https://user:secret@example.invalid/team", "https://example.invalid/app?token=secret",
                        "ssh://git:password@example.invalid/team", "not a URL"] {
            XCTAssertThrowsError(try git.setOrigin(invalid, expected: empty))
        }
        XCTAssertTrue(try run(git, "remote").isEmpty)
        for good in ["ssh://git@example.invalid:2222/org/app.git", "https://example.invalid/repo",
                     "git@work:org/app.git", "/tmp/仓库 1.git"] {
            XCTAssertEqual(try GitOrigin.validate(good), good)
        }
    }

    func testPushConfirmationUsesRewrittenDestinationWithoutChangingEditField() throws {
        let git = try repository()
        try run(git, "config", "url.ssh://git@mirror.invalid/.pushInsteadOf", "https://example.invalid/")
        let url = "https://example.invalid/org/repo.git"
        try git.setOrigin(url, expected: XCTUnwrap(git.summary()).origin)
        let origin = try XCTUnwrap(git.summary()).origin
        XCTAssertEqual(origin.address, url)
        XCTAssertEqual(origin.pushAddresses, ["ssh://git@mirror.invalid/org/repo.git"])
    }

    func testCredentialOnlyChangeAndMultipleURLsAreProtected() throws {
        let git = try repository()
        let url = "https://example.invalid/project.git"
        try run(git, "remote", "add", "origin", "https://private:secret@example.invalid/project.git?key=secret")
        let original = try XCTUnwrap(git.summary()).origin
        XCTAssertTrue(original.redacted)
        XCTAssertEqual(original.address, url)
        XCTAssertEqual(original.pushAddresses, [url])
        try run(git, "remote", "set-url", "origin", "https://other:secret@example.invalid/project.git")
        XCTAssertThrowsError(try git.setOrigin(url, expected: original))
        try run(git, "remote", "set-url", "--add", "origin", "git@work:org/b.git")
        let multiple = try XCTUnwrap(git.summary()).origin
        XCTAssertTrue(multiple.multiple)
        XCTAssertThrowsError(try git.setOrigin(url, expected: multiple))
        XCTAssertEqual(try git.summary()?.origin, multiple)
    }
}
