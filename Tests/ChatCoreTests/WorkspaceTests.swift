// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class WorkspaceTests: XCTestCase {
    private func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testWorkspaceRunsTrackSiblingsButNotOtherProjectsOrPrivateSessions() {
        var library = Library()
        let first = library.current
        var second = Conversation()
        var third = Conversation()
        var fourth = Conversation()
        second.workspace = "/tmp/game"
        third.workspace = second.workspace
        fourth.workspace = "/tmp/other"
        library.chats += [second, third, fourth, Conversation()]
        let active = Set(library.chats.map(\.id))
        XCTAssertEqual(library.workspaceRuns(for: first, active: active), [first.id])
        let before = library.workspaceRuns(for: second, active: active)
        XCTAssertEqual(before, [second.id, third.id])
        let after = library.workspaceRuns(for: second, active: active.subtracting([third.id]))
        XCTAssertEqual(before.subtracting(after), [third.id])
        XCTAssertTrue(library.workspaceRuns(for: second, active: []).isEmpty)
    }

    @MainActor
    func testWorkspaceSurvivesReopeningAndIsNotGlobal() async throws {
        let root = try scratch()
        let project = try scratch()
        let store = ChatStore(directory: root)
        let id = store.library.selected
        let original = try store.installer.workspace(for: store.library.current)
        XCTAssertEqual(original.lastPathComponent, id.uuidString.lowercased())
        // Reproduce a pre-archive independent workspace, without assigning a project.
        XCTAssertTrue(store.dispatch(Command(op: "workspace", directory: project.path)))
        let reopened = ChatStore(directory: root)
        XCTAssertEqual(try reopened.installer.workspace(for: reopened.library.current).path, project.path)
        reopened.create()
        XCTAssertNil(reopened.library.current.workspace)
        reopened.select(id)
        reopened.createInProject()
        // macOS exposes /var and /private/var for the same temporary directory.
        XCTAssertEqual(reopened.library.currentProject?.directory, try ProjectFolder(project).directory)
        XCTAssertFalse(try XCTUnwrap(reopened.library.currentProject).trusted)
        reopened.select(id)
        XCTAssertNil(reopened.library.currentProject)
        reopened.setWorkspace(nil)
        XCTAssertEqual(try reopened.installer.workspace(for: reopened.library.current), original)
    }

    func testFilesAndRulesAvoidOutsideLinksAndStaleWrites() throws {
        let root = try scratch()
        let other = try scratch()
        try WorkspaceFiles.saveRules("private", at: other, original: nil)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        XCTAssertTrue(try WorkspaceFiles.children(of: root, root: root).isEmpty)
        XCTAssertThrowsError(try WorkspaceFiles.children(of: link, root: root))
        XCTAssertThrowsError(try WorkspaceFiles.data(link.appendingPathComponent("AGENTS.md"), root: root, limit: 100))
        try WorkspaceFiles.saveRules("第一版", at: root, original: nil)
        XCTAssertThrowsError(try WorkspaceFiles.saveRules("覆盖", at: root, original: nil))
        try WorkspaceFiles.saveRules("第二版", at: root, original: "第一版")
        XCTAssertThrowsError(try WorkspaceFiles.saveRules("过期", at: root, original: "第一版"))
        XCTAssertEqual(try WorkspaceFiles.rules(at: root), "第二版")
        let listed = try XCTUnwrap(WorkspaceFiles.children(of: root, root: root).first)
        XCTAssertEqual(try WorkspaceFiles.data(listed, root: root, limit: 100), Data("第二版".utf8))
    }

    func testBrowserAcceptsWebOnly() {
        XCTAssertEqual(WorkspaceFiles.browserURL("localhost:3020/a")?.absoluteString, "http://localhost:3020/a")
        XCTAssertEqual(WorkspaceFiles.browserURL("example.org")?.scheme, "https")
        for invalid in ["", "javascript:alert(1)", "file:///Users/", "data:text/html,hi", "https://me:password@example.org"] {
            XCTAssertNil(WorkspaceFiles.browserURL(invalid), invalid)
        }
    }

    func testBrowserPreservesNestedURLsAndLocalRoutes() throws {
        for path in ["localhost:8080/auth?next=https://example.org/path", "localhost?debug=1",
                     "LOCALHOST:8080/#/settings", "127.0.0.1#section", "[::1]:9000/test"] {
            let url = try XCTUnwrap(WorkspaceFiles.browserURL(path), path)
            XCTAssertEqual(url.absoluteString, "http://" + path)
        }
        XCTAssertEqual(WorkspaceFiles.browserURL("example.org/?to=http://localhost:3000")?.scheme, "https")
        XCTAssertEqual(WorkspaceFiles.browserURL("localhost.example.org")?.scheme, "https")
        XCTAssertNil(WorkspaceFiles.browserURL("ftp://localhost/a"))
        XCTAssertNil(WorkspaceFiles.browserURL("localhost:90000"))
    }

    func testBatchRestoreRejectsReplacementFoldersAndNestedRepositoriesBeforeChangingFiles() throws {
        let root = try scratch()
        let git = WorkspaceGit(root: root)
        try git.apply(.initialize, expected: nil)
        let staged = root.appendingPathComponent("draft")
        try Data("original".utf8).write(to: staged)
        let add = Process()
        add.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        add.arguments = ["-C", root.path, "add", "--", "draft"]
        try add.run()
        add.waitUntilExit()
        XCTAssertEqual(add.terminationStatus, 0)
        let other = root.appendingPathComponent("ordinary.txt")
        try FileManager.default.moveItem(at: staged, to: other)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false)
        let notes = staged.appendingPathComponent("notes")
        try Data("private".utf8).write(to: notes)
        try Data("draft/notes\n".utf8).write(to: root.appendingPathComponent(".gitignore"))
        let nested = root.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        // Create the inner repository explicitly, independent of the app's init guard.
        let initialize = Process()
        initialize.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        initialize.arguments = ["-C", nested.path, "init", "-q"]
        try initialize.run()
        initialize.waitUntilExit()
        XCTAssertEqual(initialize.terminationStatus, 0)
        let summary = try XCTUnwrap(git.summary())
        let ordinary = try XCTUnwrap(summary.changes.first { $0.path == "ordinary.txt" })
        for path in ["draft", "nested/"] {
            let directory = try XCTUnwrap(summary.changes.first { $0.path == path })
            XCTAssertThrowsError(try git.apply(.restore([ordinary, directory]), expected: summary))
            XCTAssertEqual(try git.summary(), summary)
            XCTAssertEqual(try Data(contentsOf: other), Data("original".utf8))
            XCTAssertEqual(try Data(contentsOf: notes), Data("private".utf8))
            XCTAssertTrue(FileManager.default.fileExists(atPath: nested.appendingPathComponent(".git").path))
        }
    }

    func testPartialStageAndUnstagePreserveUnrelatedWork() throws {
        let root = try scratch()
        let git = WorkspaceGit(root: root)
        try git.apply(.initialize, expected: nil)
        func run(_ args: String...) throws -> String {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", root.path, "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgSign=false"] + args
            p.standardOutput = pipe
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
            return String(decoding: data, as: UTF8.self)
        }
        for (key, value) in [("user.name","Test"), ("user.email","test@example.invalid"), ("commit.gpgSign","false"), ("core.hooksPath","/dev/null"), ("core.autocrlf","false")] {
            _ = try run("config", key, value)
        }
        let path = "示例 [1].txt", file = root.appendingPathComponent(path)
        let base = (1...30).map { "line \($0)" }.joined(separator: "\r\n")
        try Data(base.utf8).write(to: file)
        func state() throws -> GitSummary { try XCTUnwrap(git.summary()) }
        func stage(_ enabled: Bool) throws {
            let snapshot = try state()
            try git.updateIndex(.file(XCTUnwrap(snapshot.changes.first { $0.path == path }), stage: enabled), expected: snapshot)
        }
        try stage(true)
        try stage(false)
        XCTAssertTrue(try state().changes[0].untracked)
        try stage(true)
        try git.apply(.commit("Base", push: false), expected: state())
        let first = base.replacingOccurrences(of: "line 2\r", with: "first\r")
        let both = first.replacingOccurrences(of: "line 30", with: "last")
        try Data(both.utf8).write(to: file)
        try Data("unrelated".utf8).write(to: root.appendingPathComponent("other"))
        let before = try state()
        let entry = try XCTUnwrap(before.changes.first { $0.path == path })
        let diff = try XCTUnwrap(git.diff(entry).first)
        XCTAssertEqual(diff.hunks.count, 2)
        let hunk = try XCTUnwrap(diff.hunks.min(by: { $0.key < $1.key })?.value)
        try git.updateIndex(.hunk(entry, hunk), expected: before)
        XCTAssertEqual(try run("show", ":" + path), first)
        XCTAssertThrowsError(try git.updateIndex(.hunk(entry, hunk), expected: before))
        let partial = try state()
        let updated = try XCTUnwrap(partial.changes.first { $0.path == path })
        let staged = try XCTUnwrap(git.diff(updated).first?.hunks.values.first)
        try git.updateIndex(.hunk(updated, staged), expected: partial)
        XCTAssertEqual(try run("show", ":" + path), base)
        try git.updateIndex(.hunk(entry, hunk), expected: state())
        try git.apply(.commit("Partial", push: false), expected: state())
        XCTAssertEqual(try run("show", "HEAD:" + path), first)
        XCTAssertEqual(try String(contentsOf: file), both)
        XCTAssertEqual(try state().changes.count, 2)

        // A line-ending warning on stderr must not corrupt the patch header.
        _ = try run("config", "core.autocrlf", "true")
        _ = try run("config", "core.safecrlf", "warn")
        let lf = both.replacingOccurrences(of: "\r\n", with: "\n")
        try Data(lf.utf8).write(to: file)
        let warned = try state()
        let modified = try XCTUnwrap(warned.changes.first { $0.path == path })
        let conversion = try XCTUnwrap(git.diff(modified).first?.hunks.values.first)
        try git.updateIndex(.hunk(modified, conversion), expected: warned)
        XCTAssertEqual(try run("show", ":" + path), lf)
        XCTAssertEqual(try String(contentsOf: file), lf)
    }

    func testGitInDisposableRepository() throws {
        let root = try scratch()
        let git = WorkspaceGit(root: root)
        XCTAssertNil(try git.summary())
        try git.apply(.initialize, expected: nil)
        func fixtureGit(_ arguments: [String]) throws -> String {
            let command = Process()
            command.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            command.arguments = ["-C", root.path] + arguments
            let pipe = Pipe()
            command.standardOutput = pipe
            try command.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            command.waitUntilExit()
            XCTAssertEqual(command.terminationStatus, 0)
            return String(decoding: output, as: UTF8.self)
        }
        for (key, value) in [("user.name","Test"), ("user.email","test@example.invalid"), ("commit.gpgSign","false"), ("core.hooksPath","/dev/null")] {
            _ = try fixtureGit(["config", "--local", key, value])
        }
        let remote = try scratch()
        _ = try fixtureGit(["init", "--quiet", "--bare", remote.path])
        try git.setOrigin(remote.path, expected: XCTUnwrap(git.summary()).origin)
        let file = root.appendingPathComponent("行程 [1].md")
        try Data("day one\n".utf8).write(to: file)
        let status = try XCTUnwrap(git.summary())
        let added = try XCTUnwrap(status.changes.first)
        XCTAssertTrue(added.untracked)
        let newFile = try XCTUnwrap(git.diff(added).first)
        XCTAssertEqual(newFile.source, .untracked)
        XCTAssertEqual(newFile.rows.last, .change(nil, .init(number: 1, text: "day one")))
        XCTAssertThrowsError(try git.apply(.commit("Unstaged", push: false), expected: status))
        try git.updateIndex(.file(added, stage: true), expected: status)
        try git.apply(.commit("Initial fixture", push: false), expected: git.summary())
        let clean = try XCTUnwrap(git.summary())
        XCTAssertTrue(clean.changes.isEmpty)
        XCTAssertEqual(clean.remote, remote.path)
        try git.apply(.push, expected: clean)
        let pushed = try fixtureGit(["--git-dir", remote.path, "rev-parse", "refs/heads/" + clean.branch])
        XCTAssertEqual(pushed, try fixtureGit(["rev-parse", "HEAD"]))
        try Data("day two\n".utf8).write(to: file)
        let dirty = try XCTUnwrap(git.summary())
        let change = try XCTUnwrap(dirty.changes.first)
        let delta = try XCTUnwrap(git.diff(change).first)
        XCTAssertEqual(delta.rows.last, .change(.init(number: 1, text: "day one"), .init(number: 1, text: "day two")))
        XCTAssertThrowsError(try git.apply(.restore([change]), expected: clean))
        try Data("day six\n".utf8).write(to: file)
        XCTAssertThrowsError(try git.apply(.restore([change]), expected: dirty))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "day six\n")
        let reviewed = try XCTUnwrap(git.summary())
        try git.apply(.restore(reviewed.changes), expected: reviewed)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "day one\n")
        try Data("indexed\n".utf8).write(to: file)
        _ = try fixtureGit(["add", "--", file.lastPathComponent])
        try Data("working\n".utf8).write(to: file)
        let indexed = try XCTUnwrap(git.summary())
        _ = try fixtureGit(["add", "--", file.lastPathComponent])
        try Data("another\n".utf8).write(to: file)
        XCTAssertThrowsError(try git.apply(.commit("Stale", push: false), expected: indexed))
        try Data("indexed\n".utf8).write(to: file)
        _ = try fixtureGit(["add", "--", file.lastPathComponent])
        try Data("working\n".utf8).write(to: file)
        let both = try git.diff(change)
        XCTAssertEqual(both.map(\.source), [.staged, .working])
        let indexLine = GitDiff.Line(number: 1, text: "indexed")
        XCTAssertEqual(both.first?.rows.last, .change(.init(number: 1, text: "day one"), indexLine))
        XCTAssertEqual(both.last?.rows.last, .change(indexLine, .init(number: 1, text: "working")))
        try FileManager.default.removeItem(at: file)
        let deletion = try XCTUnwrap(git.diff(change).last)
        XCTAssertEqual(deletion.rows.last, .change(indexLine, nil))

        // Removing a file from the index and recreating it produces two status records for one path.
        _ = try fixtureGit(["rm", "--cached", "-f", "--", file.lastPathComponent])
        try Data("replacement\n".utf8).write(to: file)
        let recreated = try XCTUnwrap(git.summary())
        XCTAssertEqual(recreated.changes.count, 1)
        let versions = try git.diff(XCTUnwrap(recreated.changes.first))
        XCTAssertEqual(versions.map(\.source), [.staged, .untracked])
        XCTAssertThrowsError(try git.apply(.restore(recreated.changes), expected: recreated))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "replacement\n")
        XCTAssertEqual(try git.summary(), recreated)

        // A later conflict must not leave an earlier path partially restored.
        let other = root.appendingPathComponent("A.txt")
        try Data("keep me\n".utf8).write(to: other)
        let batch = try XCTUnwrap(git.summary())
        let regular = try XCTUnwrap(batch.changes.first { $0.path == other.lastPathComponent })
        let conflict = try XCTUnwrap(batch.changes.first { $0.recreated })
        XCTAssertThrowsError(try git.apply(.restore([regular, conflict]), expected: batch))
        XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "keep me\n")
        XCTAssertEqual(try git.summary(), batch)
    }
}
