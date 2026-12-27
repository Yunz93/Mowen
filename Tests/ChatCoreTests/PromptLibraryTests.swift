// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import ChatCore

final class PromptLibraryTests: XCTestCase {
    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    @MainActor
    func testProjectBoundariesAndProjectRemoval() async throws {
        let base = try directory()
        let store = ChatStore(directory: base)
        defer { store.shutdown() }
        let independent = store.library.selected
        let prompts = store.prompts
        try prompts.save(nil, title: "Summary", body: "Global", project: nil)
        XCTAssertTrue(store.addProject(try directory(), trusted: false))
        let project = try XCTUnwrap(store.library.currentProject?.id)
        XCTAssertEqual(prompts.project, project)
        try prompts.save(nil, title: "Build locally", body: "make", project: project)
        let template = try XCTUnwrap(prompts.local.first)
        XCTAssertTrue(prompts.templates.contains { $0.shortcut == "build" })
        store.newConversation()
        XCTAssertEqual(prompts.local, [template])
        store.select(independent)
        XCTAssertEqual(prompts.personal.first?.body, "Global")
        XCTAssertTrue(prompts.local.isEmpty)
        XCTAssertFalse(prompts.templates.contains { $0.shortcut == "build" })
        XCTAssertThrowsError(try prompts.remove(template, project: project))
        XCTAssertTrue(store.addProject(try directory(), trusted: false))
        XCTAssertTrue(prompts.local.isEmpty)
        store.projectChat(project)
        XCTAssertEqual(prompts.local, [template])
        store.removeProject(project)
        XCTAssertTrue(prompts.local.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: TurnReport.folder(store.installer, project: project)
            .appendingPathComponent("templates.json").path))
        XCTAssertEqual(PromptLibrary(runtime: store.installer).personal.first?.body, "Global")
    }

    @MainActor
    func testLegacyCommandsAndCheckpointCleanup() async throws {
        let runtime = PiRuntime(parent: try directory())
        let id = UUID()
        let folder = TurnReport.folder(runtime, project: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let legacy = folder.appendingPathComponent("actions.txt")
        try Data("npm run dev\n  \nmake test\r\nnpm run dev\n".utf8).write(to: legacy)
        let library = PromptLibrary(runtime: runtime)
        library.select(id)
        XCTAssertEqual(library.local.map(\.body), ["npm run dev", "make test"])
        try library.remove(XCTUnwrap(library.local.first), project: id)
        try TurnReport.clear(in: folder)
        library.reload()
        XCTAssertEqual(library.local.map(\.body), ["make test"])
        try library.remove(XCTUnwrap(library.local.first), project: id)
        library.reload()
        XCTAssertTrue(library.local.isEmpty)
    }

    @MainActor
    func testCustomTemplatesKeepLiteralBodyAndRejectStaleEdits() async throws {
        let runtime = PiRuntime(parent: try directory())
        let library = PromptLibrary(runtime: runtime)
        XCTAssertThrowsError(try library.save(nil, title: " ", body: "text", project: nil))
        XCTAssertThrowsError(try library.save(nil, title: "test", body: "\n ", project: nil))
        let body = "Review 100%\n  --flag=\"中文\"\n"
        try library.save(nil, title: "  Review notes  ", body: body, project: nil)
        let saved = try XCTUnwrap(library.personal.first)
        XCTAssertEqual(saved.title, "Review notes")
        XCTAssertThrowsError(try library.save(nil, title: "review notes", body: "other", project: nil))
        XCTAssertThrowsError(try library.remove(QuickPrompt.review, project: nil))
        let second = PromptLibrary(runtime: runtime)
        XCTAssertEqual(second.personal.first?.body, body)
        try library.save(saved, title: "Updated", body: "new", project: nil)
        XCTAssertEqual(library.personal.first?.id, saved.id)
        XCTAssertThrowsError(try second.remove(saved, project: nil))
        library.reload()
        XCTAssertEqual(library.personal.first?.title, "Updated")
    }

    @MainActor
    func testCorruptOrRedirectedTemplateStoreIsNeverOverwritten() async throws {
        let root = try directory()
        let url = root.appendingPathComponent("templates.json")
        try Data("invalid".utf8).write(to: url)
        let library = PromptLibrary(runtime: PiRuntime(parent: root))
        XCTAssertNotNil(library.error)
        XCTAssertThrowsError(try library.save(nil, title: "one", body: "text", project: nil))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "invalid")
        let other = try directory()
        let id = UUID()
        let folder = other.appendingPathComponent(id.uuidString.lowercased())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Changes"), withDestinationURL: other)
        try FileManager.default.removeItem(at: url)
        library.select(id)
        XCTAssertThrowsError(try library.save(nil, title: "one", body: "text", project: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("templates.json").path))
    }
}
