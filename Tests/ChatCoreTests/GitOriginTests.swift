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
