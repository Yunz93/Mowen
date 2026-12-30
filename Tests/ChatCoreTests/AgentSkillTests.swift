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

    func testOrdinaryBotRejectsChangedAndMissingBindings() throws {
        let root = try home()
        let runtime = PiRuntime(parent: root)
        let file = try install(root.appendingPathComponent(".agents/skills/demo"), name: "demo")
        let skill = try XCTUnwrap(runtime.agentSkills(home: root).first)
        let text = try runtime.skillReference(skill).text
        var bot = BotProfile.examples(Service.presets[0])[1]
        var cap = BotCapability()
        cap.bindings = [try SkillBinding(skill: skill, text: text)]
        bot.capability = cap
        XCTAssertEqual(try runtime.documents(for: bot, project: nil, home: root), ["demo": text])
        try Data((text + "changed").utf8).write(to: file)
        XCTAssertThrowsError(try runtime.documents(for: bot, project: nil, home: root))
        try FileManager.default.removeItem(at: file)
        XCTAssertThrowsError(try runtime.documents(for: bot, project: nil, home: root))
    }

    func testBoundSkillPinsBodyWithoutPersistingInstructions() throws {
        let root = try home()
        let runtime = PiRuntime(parent: root)
        _ = try install(root.appendingPathComponent(".agents/skills/demo"), name: "demo")
        let skill = try XCTUnwrap(runtime.agentSkills(home: root).first)
        let binding = try SkillBinding(skill: skill, text: "private-body")
        XCTAssertEqual(binding.digest, "76393f3aa50cb3280496239f697e0b4f29644a27d43fe8e60284323212cadc2e")
        var cap = BotCapability()
        cap.bindings = [binding]
        let encoded = try JSONEncoder().encode(cap)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("private-body"))
        XCTAssertEqual(try JSONDecoder().decode(BotCapability.self, from: encoded), cap)
        XCTAssertNotEqual(try SkillBinding(skill: skill, text: "updated").digest, binding.digest)
        XCTAssertThrowsError(try SkillBinding(skill: skill, text: String(repeating: "a", count: 32769)))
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

    func testUpdateUsesOwningPackageAndKeepsPriorCopyOnFailure() async throws {
        let home = try home()
        let runtime = PiRuntime(parent: home)
        let folder = home.appendingPathComponent("external/my-folder")
        let original = try install(folder, name: "plan")
        try await runtime.add(local: original)
        let first = try XCTUnwrap(runtime.agentSkills(home: home).first)
        let package = try XCTUnwrap(first.resource)
        XCTAssertEqual(package.name, "my-folder")
        try install(folder, name: "plan", summary: "Revised")
        try await runtime.refresh(package, requiredSkill: first.name)
        let second = try XCTUnwrap(runtime.agentSkills(home: home).first)
        XCTAssertEqual(second.summary, "Revised")
        XCTAssertThrowsError(try runtime.skillReference(first))
        let next = try XCTUnwrap(second.resource)
        XCTAssertNotEqual(package.id, next.id)
        try install(folder, name: "unrelated")
        do { try await runtime.refresh(next, requiredSkill: second.name); XCTFail("Replaced with a different skill") } catch {}
        XCTAssertEqual(try runtime.resources(), [next])
        XCTAssertTrue(try runtime.skillReference(second).text.contains("Revised"))
        try install(home.appendingPathComponent(".agents/skills/plan"), name: "plan")
        XCTAssertNil(try XCTUnwrap(runtime.agentSkills(home: home).first).resource)
        try runtime.toggle(next)
        do { try await runtime.refresh(next); XCTFail("Stale update re-enabled the skill") } catch {}
        XCTAssertFalse(try XCTUnwrap(runtime.resources().first).enabled)
    }
}
