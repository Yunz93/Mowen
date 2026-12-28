// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import Mowen

final class SkillUpdateToolTests: XCTestCase {
    private func fixture() throws -> URL {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let file = home.appendingPathComponent(".local/bin/skills-safe-update")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let source = """
        #!/bin/sh
        set -eu
        [ "$PWD" -ef "$HOME" ] || exit 1
        echo "已跳过 notes SKILL.md"
        echo "可合并 draft 01 → 02 1 个文件变化"
        echo "无需变更 1 可更新 1 冲突 1"
        if [ "$#" = 1 ] && [ "$1" = --check ]; then
          echo "仅预览，未写入"
        elif [ "$#" = 0 ]; then
          echo updated > "$HOME/applied"
          echo "已写入并复核。"
        else
          exit 1
        fi
        exit 2
        """
        try Data(source.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return home
    }

    func testExplicitCheckThenApplyWithConflicts() async throws {
        let home = try fixture()
        let tool = try XCTUnwrap(SkillUpdateTool(home: home))
        let marker = home.appendingPathComponent("applied")
        let preview = try await tool.check()
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertFalse(preview.applied)
        XCTAssertEqual(preview.conflicts, ["notes SKILL.md"])
        XCTAssertEqual(preview.updates.count, 1)
        let result = try await tool.apply(after: preview)
        XCTAssertTrue(result.applied)
        XCTAssertEqual(result.conflicts, preview.conflicts)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    func testRejectsReplacedOrWritableHelperAndAmbiguousOutput() async throws {
        let home = try fixture()
        let tool = try XCTUnwrap(SkillUpdateTool(home: home))
        let file = home.appendingPathComponent(".local/bin/skills-safe-update")
        let preview = try await tool.check()
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: file)
        do { _ = try await tool.apply(after: preview); XCTFail("replaced") } catch {}
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: file.path)
        XCTAssertNil(SkillUpdateTool(home: home))
        XCTAssertThrowsError(try SkillUpdateTool.Report(output: "done", status: 0, checking: true))
        XCTAssertThrowsError(try SkillUpdateTool.Report(output: "无需变更 0 可更新 1 冲突 0", status: 0, checking: false))
    }
}
