// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class WorkspaceTextFileTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root.resolvingSymlinksInPath()
    }

    func testPreservesBOMLineEndingsAndExecutableMode() throws {
        let root = try folder()
        let file = root.appendingPathComponent("script.sh")
        try Data("\u{feff}first\r\n第二行\r\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o751], ofItemAtPath: file.path)
        let original = try WorkspaceTextFile(file: file, root: root)
        XCTAssertEqual(original.text, "first\n第二行\n")
        let saved = try original.saving(original.text + "third\n")
        XCTAssertEqual(try Data(contentsOf: file), Data("\u{feff}first\r\n第二行\r\nthird\r\n".utf8))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o751)
        XCTAssertTrue(try saved.matches(WorkspaceTextFile(file: file, root: root)))
        XCTAssertThrowsError(try original.saving("stale"))
    }

    func testEmptyFileSizeLimitReadOnlyAndBinary() throws {
        let root = try folder()
        let file = root.appendingPathComponent("empty")
        try Data().write(to: file)
        let blank = try WorkspaceTextFile(file: file, root: root)
        XCTAssertThrowsError(try blank.saving("a\0b"))
        XCTAssertThrowsError(try blank.saving(String(repeating: "x", count: WorkspaceTextFile.limit + 1)))
        let written = try blank.saving("ok")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        XCTAssertThrowsError(try written.saving("no"))
        XCTAssertEqual(try Data(contentsOf: file), Data("ok".utf8))
        try Data([0, 0xFF]).write(to: file, options: .atomic)
        XCTAssertThrowsError(try WorkspaceTextFile(file: file, root: root))
    }

    func testRejectsReplacedFileAndFolderLinks() throws {
        let root = try folder(), outside = try folder()
        let dir = root.appendingPathComponent("sub")
        let file = dir.appendingPathComponent("test")
        let target = outside.appendingPathComponent("test")
        let manager = FileManager.default
        try manager.createDirectory(at: dir, withIntermediateDirectories: true)
        for url in [file, target] { try Data("original".utf8).write(to: url) }
        let draft = try WorkspaceTextFile(file: file, root: root)
        _ = try draft.saving("original")
        try manager.removeItem(at: file)
        XCTAssertThrowsError(try draft.saving("deleted"))
        try manager.createSymbolicLink(at: file, withDestinationURL: target)
        XCTAssertThrowsError(try draft.saving("through link"))
        try manager.removeItem(at: dir)
        try manager.createSymbolicLink(at: dir, withDestinationURL: outside)
        XCTAssertThrowsError(try draft.saving("through directory"))
        XCTAssertEqual(try Data(contentsOf: target), Data("original".utf8))
    }
}

extension WorkspaceTextFileTests {
    func testCheckpointRestoreIsPerFileAndRejectsConcurrentEdits() throws {
        let root = try folder()
        let file = root.appendingPathComponent("code.txt")
        let other = root.appendingPathComponent("deleted.txt")
        try Data("after".utf8).write(to: file)
        func report(_ enabled: Bool, partial: Bool = false) throws -> TurnReport {
            let rows: [[String: Any]] = [
                ["path": "code.txt", "kind": "modified", "original": "before\r\n", "after": try TurnReport.stamp(file)],
                ["path": "deleted.txt", "kind": "deleted", "original": "recovered", "mode": 0o640],
                ["path": "../outside", "kind": "deleted", "original": "x", "mode": 0o600]
            ]
            let info: [String: Any] = ["identity": try TurnReport.folderID(root), "copies": enabled,
                                       "partial": partial, "changes": rows]
            return try JSONDecoder().decode(TurnReport.self, from: JSONSerialization.data(withJSONObject: info))
        }
        for disabled in try [report(false), report(true, partial: true)] {
            XCTAssertThrowsError(try disabled.restore(disabled.changes[0], root: root))
        }
        let enabled = try report(true)
        XCTAssertThrowsError(try enabled.restore(enabled.changes[2], root: root))
        try enabled.restore(enabled.changes[0], root: root)
        XCTAssertEqual(try Data(contentsOf: file), Data("before\r\n".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
        try enabled.restore(enabled.changes[1], root: root)
        XCTAssertEqual(try String(contentsOf: other), "recovered")
        XCTAssertThrowsError(try enabled.restore(enabled.changes[1], root: root))
        let stale = try report(true)
        try Data("manual".utf8).write(to: file, options: .atomic)
        XCTAssertThrowsError(try stale.restore(stale.changes[0], root: root))
        XCTAssertEqual(try String(contentsOf: file), "manual")
    }

    func testSubdirectoryDiscoversParentWithoutCreatingRepository() throws {
        let root = try folder()
        let sub = root.appendingPathComponent("some/path", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: false)
        XCTAssertEqual(WorkspaceGit(root: sub).enclosingRepository?.path, root.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sub.appendingPathComponent(".git").path))
    }
}

extension WorkspaceTextFileTests {
    func testClearOnlyRemovesMowenReportsAndPreservesPreferences() throws {
        let root = try folder()
        let report = root.appendingPathComponent(UUID().uuidString + ".json")
        let actions = root.appendingPathComponent("actions.txt")
        let marker = root.appendingPathComponent("enabled")
        for file in [actions, marker] { try Data("keep".utf8).write(to: file) }
        try Data(#"{"identity":"a","changes":[],"partial":false,"copies":false}"#.utf8).write(to: report)
        XCTAssertFalse(try TurnReport.read(report).copies)
        try TurnReport.clear(in: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: report.path))
        for file in [actions, marker] { XCTAssertEqual(try String(contentsOf: file), "keep") }
    }
}
