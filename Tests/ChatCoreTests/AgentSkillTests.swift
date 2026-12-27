// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import ChatCore

final class AgentSkillTests: XCTestCase {
    private func home() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    @discardableResult
    private func install(_ dir: URL, name: String, summary: String = "Example") throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("SKILL.md")
        let contents = "---\nname: '\(name)'\ndescription: \(summary)\n---\n# Use locally\n"
        try Data(contents.utf8).write(to: file)
        return file
    }

    func testDiscoversClientsAndDeduplicatesMirrorsByNameAndPath() throws {
        let home = try home()
        let runtime = PiRuntime(parent: home)
        let shared = home.appendingPathComponent(".agents/skills/directory-name")
        let primary = try install(shared, name: "draft", summary: ">-\n  First line\n  第二行")
        try install(home.appendingPathComponent(".codex/skills/copy"), name: "Draft")
        try install(home.appendingPathComponent(".claude/skills/compare"), name: "compare")
        try install(home.appendingPathComponent(".pi/agent/skills/review"), name: "review")
        try install(home.appendingPathComponent(".codex/skills/search"), name: "search")
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".claude/skills/alias"),
                                                   withDestinationURL: shared)
        let skills = try runtime.agentSkills(home: home)
        XCTAssertEqual(skills.map(\.name), ["compare", "draft", "review", "search"])
        let draft = skills[1]
        XCTAssertEqual(draft.source, "~/.agents/skills")
        XCTAssertEqual(draft.file.path, primary.path)
        XCTAssertEqual(draft.summary, "First line 第二行")
        let reference = try runtime.skillReference(draft)
        XCTAssertEqual(reference.name, tr("技能 · ") + "draft")
        XCTAssertEqual(reference.text, try String(contentsOf: primary, encoding: .utf8))
        try FileManager.default.removeItem(at: primary)
        XCTAssertThrowsError(try runtime.skillReference(draft))
        XCTAssertEqual(try runtime.agentSkills(home: home)[1].source, "~/.codex/skills")
    }

    func testSkipsHiddenMalformedAndEscapingSkillsAndRechecksOnUse() throws {
        let home = try home()
        let runtime = PiRuntime(parent: home)
        let root = home.appendingPathComponent(".agents/skills")
        try install(root.appendingPathComponent(".hidden"), name: "hidden")
        let invalid = try install(root.appendingPathComponent("invalid"), name: "invalid")
        try Data("name: invalid\ndescription: no front matter".utf8).write(to: invalid)
        let external = try install(home.appendingPathComponent("outside"), name: "outside")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"),
                                                   withDestinationURL: external.deletingLastPathComponent())
        let file = try install(root.appendingPathComponent("safe"), name: "safe")
        let skills = try runtime.agentSkills(home: home)
        XCTAssertEqual(skills.map(\.name), ["safe"])
        let safe = try XCTUnwrap(skills.first)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: external)
        XCTAssertThrowsError(try runtime.skillReference(safe))
        XCTAssertTrue(try runtime.agentSkills(home: home).isEmpty)
    }

    func testMixedPackageIsOnePluginAndListsIndividualSkillsOnlyWhenEnabled() throws {
        let home = try home()
        let runtime = PiRuntime(parent: home)
        let package = PiResource(id: UUID(), name: "bundle", version: "1.0.0", kind: "插件与技能",
                                 npm: false, source: "", enabled: true)
        let folder = home.appendingPathComponent("Resources/\(package.id.uuidString)/skills")
        try install(folder.appendingPathComponent("one"), name: "one")
        try install(folder.appendingPathComponent("two"), name: "two")
        try JSONEncoder().encode([package]).write(to: home.appendingPathComponent("resources.json"))
        XCTAssertEqual(try runtime.resources().filter(\.hasPlugin).map(\.name), ["bundle"])
        let skills = try runtime.agentSkills(home: home)
        XCTAssertEqual(skills.map(\.name), ["one", "two"])
        try runtime.toggle(package)
        XCTAssertTrue(try runtime.agentSkills(home: home).isEmpty)
        XCTAssertThrowsError(try runtime.skillReference(XCTUnwrap(skills.first)))
    }
}
