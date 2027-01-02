// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import ChatCore

final class MoziSkillTests: XCTestCase {
    func testVersions() {
        for v in ["2.5", "2.5.0-beta.1", "2.5.0", "2.6.0", "2.10.1", "3.0.0"] {
            XCTAssertNotNil(MoziSkill.supportedVersion(v), v)
        }
        for v in ["2.4.99", "2.4.1", "1.99.9", "2.5.0-beta.0", "2.5.x", "", "v3", "2.5.0junk"] {
            XCTAssertNil(MoziSkill.supportedVersion(v), v)
        }
    }

    func testDiscoveryRecheckAndOverride() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let app = root.appendingPathComponent("墨知.app")
        let resources = root.appendingPathComponent("Test's App/Contents/Resources")
        var runtime = PiRuntime(parent: home)
        runtime.moziSkill = MoziSkill(resources: resources, applications: [app], enabled: { true })
        func put(_ url: URL, _ data: Data, executable: Bool = false) throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            if executable { try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        }
        let file = resources.appendingPathComponent("Skills/mozi/SKILL.md")
        let script = resources.appendingPathComponent("Skills/mozi/mozi.mjs")
        let binary = app.appendingPathComponent("Contents/MacOS/app")
        let info = app.appendingPathComponent("Contents/Info.plist")
        func metadata(_ version: String, _ identifier: String = "com.bxyz.markdown-press") throws {
            let fields = ["CFBundleIdentifier": identifier, "CFBundleShortVersionString": version,
                          "CFBundleExecutable": "app"]
            try put(info, PropertyListEncoder().encode(fields))
        }
        let header = "---\nname: mozi\ndescription: demo\n---\n"
        try put(file, Data((header + "{{MOZI_COMMAND}} doctor").utf8))
        try put(script, Data())
        try put(resources.appendingPathComponent("Pi/bin/node"), Data(), executable: true)
        XCTAssertTrue(try runtime.agentSkills(home: home).isEmpty)
        try metadata("2.5.0-beta.1")
        XCTAssertTrue(try runtime.agentSkills(home: home).isEmpty)
        try put(binary, Data(), executable: true)
        let skill = try XCTUnwrap(runtime.agentSkills(home: home).first)
        XCTAssertTrue(skill.isBuiltInMozi)
        XCTAssertNil(skill.globalInstallation(in: home))
        let text = try runtime.skillReference(skill).text
        XCTAssertTrue(text.contains("Test'\\''s App"))
        XCTAssertTrue(text.contains("mozi.mjs' --exe '"))
        XCTAssertFalse(text.contains("{{MOZI_COMMAND}}"))
        runtime.moziSkill?.enabled = { false }
        XCTAssertTrue(try runtime.agentSkills(home: home).isEmpty)
        XCTAssertThrowsError(try runtime.skillReference(skill))
        runtime.moziSkill?.enabled = { true }
        try metadata("2.4.1")
        XCTAssertThrowsError(try runtime.skillReference(skill))
        XCTAssertTrue(try runtime.agentSkills(home: home).isEmpty)
        try metadata("3.0.0", "unrelated")
        XCTAssertTrue(try runtime.agentSkills(home: home).isEmpty)
        try metadata("2.10.0")
        XCTAssertEqual(try runtime.agentSkills(home: home).count, 1)
        try fm.removeItem(at: binary)
        XCTAssertTrue(try runtime.agentSkills(home: home).isEmpty)
        try fm.createSymbolicLink(at: binary, withDestinationURL: resources.appendingPathComponent("Pi/bin/node"))
        XCTAssertTrue(try runtime.agentSkills(home: home).isEmpty)
        try fm.removeItem(at: binary)
        try put(binary, Data(), executable: true)
        try put(home.appendingPathComponent(".agents/skills/custom/SKILL.md"), Data((header + "custom").utf8))
        let current = try runtime.agentSkills(home: home)
        XCTAssertEqual(current.map(\.name), ["mozi"])
        XCTAssertFalse(try XCTUnwrap(current.first).isBuiltInMozi)
        XCTAssertEqual(try runtime.skillReference(current[0]).text, header + "custom")
        try fm.removeItem(at: home.appendingPathComponent(".agents"))
        try fm.removeItem(at: script)
        XCTAssertTrue(try runtime.agentSkills(home: home).isEmpty)
    }
}
