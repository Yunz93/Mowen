// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class WorkbenchTests: XCTestCase {
    func testTriggerIsAnUnfinishedToken() {
        XCTAssertEqual(QuickPrompt.token(in: "查阅 @行程"), "@行程")
        XCTAssertEqual(QuickPrompt.token(in: "/review"), "/review")
        for value in ["abc@host", "使用 /git", "foo @bar ", "/tmp/path", ""] {
            XCTAssertNil(QuickPrompt.token(in: value))
        }
    }

    func testProjectGroupingKeepsPathsDistinct() {
        var first = Conversation(), other = Conversation(), pinned = Conversation()
        first.workspace = "/a/demo"
        other.workspace = "/b/demo"
        pinned.workspace = "/a/demo"
        pinned.pinned = true
        let groups = ProjectGroup.group([first, other, pinned, Conversation()])
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups.first(where: { $0.id == "/a/demo" })?.chats.first?.id, pinned.id)
    }

    func testSearchAndExplicitReferences() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("项目", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = folder.appendingPathComponent("计划.md")
        try Data("明天出发".utf8).write(to: file)
        try Data("private".utf8).write(to: folder.appendingPathComponent(".计划.md"))
        let link = root.appendingPathComponent("计划链接")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertEqual(WorkspaceFiles.paths(at: root, query: "计划").map(\.lastPathComponent), ["计划.md"])
        XCTAssertEqual(try WorkspaceFiles.reference(file, root: root).name, "项目/计划.md")
        let listing = try WorkspaceFiles.reference(folder, root: root)
        XCTAssertTrue(listing.text.contains("计划.md"))
        XCTAssertFalse(listing.text.contains(".计划.md"))
        XCTAssertThrowsError(try WorkspaceFiles.reference(link, root: root))
    }

    func testLocalSkillLookupHonorsActivation() async throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let skill = base.appendingPathComponent("sample/SKILL.md")
        try FileManager.default.createDirectory(at: skill.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try Data("---\nname: sample\ndescription: demo\n---\ntext".utf8).write(to: skill)
        #if os(macOS)
        let alias = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: base)
        defer { try? FileManager.default.removeItem(at: alias) }
        let runtime = PiRuntime(parent: alias)
        #else
        let runtime = PiRuntime(parent: base)
        #endif
        try await runtime.add(local: skill)
        let installed = try XCTUnwrap(runtime.agentSkills(home: base).first)
        XCTAssertEqual(try runtime.skillReference(installed).name, LanguageSettings.shared.resolved == .english ? "Skill · sample" : "技能 · sample")
        try runtime.toggle(XCTUnwrap(runtime.resources().first))
        XCTAssertTrue(try runtime.agentSkills(home: base).isEmpty)
        XCTAssertThrowsError(try runtime.skillReference(installed))
    }

    #if os(macOS)
    func testPrivateAliasInFileReference() {
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let url = URL(fileURLWithPath: "/private/tmp/Trip.swift")
        XCTAssertEqual(WorkspaceFiles.relative(url, root: root), "Trip.swift")
    }
    #endif

    func testDiffSpansAndAnchors() {
        let words = CodeTokens.words("let count = 5")
        XCTAssertEqual(words.joined(), "let count = 5")
        XCTAssertEqual(CodeTokens.changed(words, from: "let count = 4"), [6])
        XCTAssertEqual(CodeTokens.changed(words, from: nil), [])
        var note = ReviewNote(path: "Trip.swift", source: .staged, before: true, line: .init(number: 7, text: "let count = 4"))
        note.body = "请保留原值"
        let batch = ReviewNote.batch([note])
        let labels = LanguageSettings.shared.resolved == .english
            ? ["Staged", "Before", "Line 7"] : ["已暂存", "修改前", "第 7 行"]
        for word in labels + ["Trip.swift", "let count = 4", "请保留原值"] {
            XCTAssertTrue(batch.contains(word))
        }
    }
}
