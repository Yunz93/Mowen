// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import ChatCore
@testable import Mowen

final class SkillUpdateToolTests: XCTestCase {
    private let path = ".agents/skills/check"
    private let lock = SkillBackups.lock
    private var home: URL!
    private var storage: URL { home.appendingPathComponent("App Support") }
    private var backups: SkillBackups { SkillUpdateTool(storage: storage, home: home).backups }
    private let original = "---\nname: check\ndescription: Run checks\n---\nmy local text"
    private let lockData = #"{"version":3,"skills":{"check":{"source":"local","sourceType":"local","sourceUrl":"./check","skillFolderHash":"","skillPath":"SKILL.md"}}}"#

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try write(original, path + "/SKILL.md")
        try write("old", path + "/scripts/run")
        try write(lockData, lock)
        try write("---\nname: mine\ndescription: Handwritten\n---\n", ".agents/skills/mine/SKILL.md")
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

    private func write(_ text: String, _ relative: String, in root: URL? = nil) throws {
        let file = (root ?? home!).appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func content(_ relative: String, in root: URL? = nil) throws -> String {
        try String(contentsOf: (root ?? home!).appendingPathComponent(relative), encoding: .utf8)
    }

    func testCheckExitOneAndStrictScopeAndSelection() throws {
        let json = #"[{"name":"check","scope":"global","source":"owner/repo","status":"outdated","modified":true}]"#
        let rows = try SkillUpdateTool.parse(Data(json.utf8), code: 1, operation: .check, names: ["check"])
        XCTAssertEqual(rows.first?.status, .outdated)
        XCTAssertTrue(rows.first?.modified == true)
        XCTAssertEqual(rows.first?.displaySource, "owner/repo")
        for wrong in ["[]", "not JSON", json.replacingOccurrences(of: "global", with: "project"),
                      json.replacingOccurrences(of: "outdated", with: "updated"), json.replacingOccurrences(of: "check", with: "other")] {
            XCTAssertThrowsError(try SkillUpdateTool.parse(Data(wrong.utf8), code: 0, operation: .check, names: ["check"]))
        }
        XCTAssertThrowsError(try SkillUpdateTool.parse(Data(json.utf8), code: 0, operation: .update, names: ["check"]))
        let mixed = #"[{"name":"read","scope":"global","status":"failed","error":"fetch https://me:secret@example.org"},{"name":"check","scope":"global","status":"updated"}]"#
        let result = try SkillUpdateTool.parse(Data(mixed.utf8), code: 1, operation: .update, names: ["check", "read"])
        XCTAssertEqual(result.map(\.status), [.failed, .updated])
        XCTAssertFalse(try XCTUnwrap(result.first?.detail).contains("secret"))
        XCTAssertThrowsError(try SkillUpdateTool.parse(Data(mixed.utf8), code: 1, operation: .update, names: ["check"]))
        for unsafe in ["--all", "-p", "../a", "a/b", "\n", "*", ".", "", "a\n"] {
            XCTAssertFalse(SkillUpdateTool.safeName(unsafe))
        }
    }

    @MainActor
    func testSkillSourceLabelUsesOnlySanitizedUpstreamNames() throws {
        let skills = try PiRuntime(parent: storage).agentSkills(home: home)
        let skill = try XCTUnwrap(skills.first { $0.name == "check" })
        let clean = #"[{"name":"check","scope":"global","source":"owner/repo","status":"outdated"}]"#
        let unsafe = clean.replacingOccurrences(of: "owner/repo", with: "https://example.org/path")
        let info = try SkillUpdateTool.parse(Data(clean.utf8), code: 1, operation: .check, names: ["check"])
        let hidden = try SkillUpdateTool.parse(Data(unsafe.utf8), code: 1, operation: .check, names: ["check"])
        XCTAssertEqual(AgentSkillsList.sourceLabel(for: skill, info: info.first), "owner/repo · " + skill.source)
        XCTAssertEqual(AgentSkillsList.sourceLabel(for: skill, info: hidden.first), skill.source)
        XCTAssertEqual(AgentSkillsList.sourceLabel(for: skill, info: nil), skill.source)
    }

    func testRejectsEmptyUnreviewedAndUnmanagedSelections() async throws {
        let tool = SkillUpdateTool(storage: storage, home: home)
        let skills = try PiRuntime(parent: storage).agentSkills(home: home)
        try FileManager.default.removeItem(at: home.appendingPathComponent(lock))
        let report = try await tool.check(skills)
        XCTAssertTrue(report.available.isEmpty)
        for selection: Set<String> in [[], ["check"], ["mine"], ["--discover"]] {
            do { _ = try await tool.apply(report, selecting: selection); XCTFail("unreviewed selection") }
            catch { XCTAssertTrue(error is SetupError) }
        }
        XCTAssertTrue(backups.records().isEmpty)
    }

    private func stage() throws -> (UUID, [String: Data]) {
        let id = UUID()
        let expected = try [path: backups.stamp(path, in: home), lock: backups.stamp(lock, in: home)]
        try backups.prepare(id, expected: expected)
        let dir = backups.folder(id)
        try write(original + " changed", path + "/SKILL.md", in: dir)
        try write("new", path + "/scripts/run", in: dir)
        try write(lockData + "\n", lock, in: dir)
        return (id, expected)
    }

    func testPublishAndRestoreEntireDirectoryAndLockWithoutChangingAliases() throws {
        let alias = home.appendingPathComponent(".pi/agent/skills/check")
        try FileManager.default.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home.appendingPathComponent(path))
        let originalLock = home.appendingPathComponent(lock)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: originalLock.path)
        let (id, expected) = try stage()
        let stagedLock = backups.folder(id).appendingPathComponent(lock)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: stagedLock.path)
        let unrelated = try content(".agents/skills/mine/SKILL.md")
        try backups.publish(id, selected: ["check": path], expected: expected)
        let mode = try FileManager.default.attributesOfItem(atPath: originalLock.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        XCTAssertEqual(try content(".pi/agent/skills/check/scripts/run"), "new")
        XCTAssertEqual(try content(lock), lockData + "\n")
        let record = try XCTUnwrap(backups.records().first)
        XCTAssertEqual(try content(path + "/SKILL.md", in: backups.folder(record.id)), original)
        try backups.restore(record)
        XCTAssertTrue(backups.records().isEmpty)
        XCTAssertEqual(try content(path + "/SKILL.md"), original)
        XCTAssertEqual(try content(".pi/agent/skills/check/scripts/run"), "old")
        XCTAssertEqual(try content(lock), lockData)
        XCTAssertEqual(try content(".agents/skills/mine/SKILL.md"), unrelated)
    }

    func testStaleDirectoryOrLockNeverOverwritesLaterEdits() throws {
        let (id, expected) = try stage()
        try write("edited", path + "/scripts/run")
        XCTAssertThrowsError(try backups.publish(id, selected: ["check": path], expected: expected))
        XCTAssertEqual(try content(path + "/scripts/run"), "edited")
        let (another, current) = try stage()
        try backups.publish(another, selected: ["check": path], expected: current)
        let record = try XCTUnwrap(backups.records().first)
        try write("concurrent edit", lock)
        XCTAssertThrowsError(try backups.restore(record))
        XCTAssertEqual(try content(path + "/scripts/run"), "new")
        XCTAssertEqual(try content(lock), "concurrent edit")
        try write(lockData + "\n", lock)
        try write("after update", path + "/SKILL.md")
        XCTAssertThrowsError(try backups.restore(record))
        XCTAssertEqual(try content(path + "/SKILL.md"), "after update")
    }

    func testRejectsUnselectedUpdatesAndChangedSources() throws {
        let tool = SkillUpdateTool(storage: storage, home: home)
        let before = #"{"version":3,"skills":{"check":{"source":"owner/repo","sourceType":"github"},"read":{"source":"other/repo"}}}"#
        try write(before, lock)
        let id = UUID(), folder = backups.folder(id)
        let after = before.replacingOccurrences(of: "\"github\"", with: "\"github\",\"commit\":\"new\"")
        try write(after, lock, in: folder)
        XCTAssertNoThrow(try tool.verifyLock(in: folder, updated: ["check"]))
        XCTAssertThrowsError(try tool.verifyLock(in: folder, updated: ["read"]))
        for invalid in [before, after.replacingOccurrences(of: "owner/repo", with: "other/repo"),
                        after.replacingOccurrences(of: "\"github\"", with: "\"github\",\"sourceUrl\":\"https://example.org\""),
                        after.replacingOccurrences(of: "\"version\":3", with: "\"version\":4")] {
            try write(invalid, lock, in: folder)
            XCTAssertThrowsError(try tool.verifyLock(in: folder, updated: ["check"]))
        }
        XCTAssertEqual(try content(lock), before)
    }

    func testRestoreRejectsEditedBackupAndPublishRespectsCLILock() throws {
        let (id, expected) = try stage()
        try write("busy", lock + ".lock")
        XCTAssertThrowsError(try backups.publish(id, selected: ["check": path], expected: expected))
        XCTAssertEqual(try content(lock + ".lock"), "busy")
        XCTAssertEqual(try content(path + "/scripts/run"), "old")
        try FileManager.default.removeItem(at: home.appendingPathComponent(lock + ".lock"))
        try backups.publish(id, selected: ["check": path], expected: expected)
        let record = try XCTUnwrap(backups.records().first)
        try write("changed", path + "/scripts/run", in: backups.folder(id))
        XCTAssertThrowsError(try backups.restore(record))
        XCTAssertEqual(try content(path + "/scripts/run"), "new")
        XCTAssertEqual(try content(lock), lockData + "\n")
    }

    func testRejectsEscapesChangedIdentityAndUnsafeBackupContents() throws {
        XCTAssertThrowsError(try backups.stamp(".agents/skills/../secrets", in: home))
        let (id, expected) = try stage()
        try write(original.replacingOccurrences(of: "name: check", with: "name: other"), path + "/SKILL.md", in: backups.folder(id))
        XCTAssertThrowsError(try backups.publish(id, selected: ["check": path], expected: expected))
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(path + "/alias"),
                                                   withDestinationURL: home.appendingPathComponent(lock))
        XCTAssertThrowsError(try backups.stamp(path, in: home))
        XCTAssertEqual(try content(path + "/SKILL.md"), original)
    }

    // CI supplies the actual packaged CLI. Local-path installs must be skipped, not reinstalled.
    func testEmbeddedSkillsCLI() async throws {
        guard let runtime = ProcessInfo.processInfo.environment["MOWEN_PI_RUNTIME"] else { throw XCTSkip("Requires embedded Pi") }
        let tool = SkillUpdateTool(storage: storage, home: home, runtime: URL(fileURLWithPath: runtime))
        let skills = try PiRuntime(parent: storage).agentSkills(home: home)
        let report = try await tool.check(skills)
        XCTAssertEqual(report.rows["check"]?.status, .skipped)
        XCTAssertEqual(report.rows["mine"]?.status, .untracked)
        XCTAssertTrue(report.available.isEmpty)
        XCTAssertEqual(try content(lock), lockData)
        let id = UUID()
        try backups.prepare(id, expected: [path: backups.stamp(path, in: home), lock: backups.stamp(lock, in: home)])
        let result = try await tool.run(.update, names: ["check"], in: backups.folder(id))
        XCTAssertEqual(result.first?.status, .skipped)
        XCTAssertEqual(try content(path + "/SKILL.md"), original)
        XCTAssertEqual(try content(path + "/scripts/run"), "old")
    }
}
