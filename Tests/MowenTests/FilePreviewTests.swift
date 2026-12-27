// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import WebKit
import XCTest
@testable import ChatCore
@testable import Mowen

final class FilePreviewTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root.resolvingSymlinksInPath()
    }

    func testFormatSelectionAndDelimitedFields() {
        func format(_ name: String) -> FileRendering { FileRendering(URL(fileURLWithPath: name)) }
        for ext in ["PNG", "jpg", "HEIC", "pdf", "docx", "pptx", "xlsx", "mp4", "wav", "mp3"] {
            XCTAssertEqual(format("file." + ext), .quickLook, ext)
        }
        XCTAssertEqual(format("README.MD"), .markdown)
        XCTAssertEqual(format("test.swift"), .code)
        XCTAssertEqual(format("a.JSON"), .json)
        XCTAssertEqual(format("a.html"), .html)
        XCTAssertEqual(format("a.svg"), .svg)
        XCTAssertEqual(format("a.csv"), .table(","))
        XCTAssertEqual(format("a.tsv"), .table("\t"))
        XCTAssertEqual(FileRendering.rows("a,b,c\r\n\"A,B\",\"say \"\"Hi\"\"\",\r\n\"A\nB\",,3", separator: ","),
                       [["a","b","c"],["A,B","say \"Hi\"",""],["A\nB","","3"]])
        XCTAssertEqual(FileRendering.rows("a\t\tb\t", separator: "\t"), [["a","","b",""]])
        XCTAssertNil(FileRendering.rows("\"missing quote", separator: ","))
        XCTAssertEqual(FileRendering.prettyJSON("{broken"), "{broken")
        let json = #"{"z":"say \"Hi\", {test}","n":1.2300,"z":[]}"#
        XCTAssertEqual(FileRendering.prettyJSON(json), """
        {
          "z": "say \\"Hi\\", {test}",
          "n": 1.2300,
          "z": []
        }
        """)
        XCTAssertTrue(FileRendering.prettyJSON("{\"valid\":42}").contains("\n"))
    }

    @MainActor
    func testPastedWindowsLineEndingsAreCleanAfterSaving() async throws {
        let root = try folder(), file = root.appendingPathComponent("notes.txt")
        try Data("first\r\n".utf8).write(to: file)
        let draft = FileDraft(try WorkspaceTextFile(file: file, root: root))
        draft.text = "first\nsecond\r\n"
        await draft.save()
        XCTAssertNil(draft.issue)
        XCTAssertEqual(try Data(contentsOf: file), Data("first\r\nsecond\r\n".utf8))
        XCTAssertFalse(draft.modified)
        XCTAssertEqual(draft.text, draft.original.text)
    }

    @MainActor
    func testDraftSurvivesBackAndRefreshButDoesNotCrossConversation() async throws {
        let root = try folder(), file = root.appendingPathComponent("memo.md")
        try Data("start".utf8).write(to: file)
        let sessions = WorkspaceSessions(), chat = UUID()
        let navigation = sessions.context(chat, root: root).files
        navigation.selection = file
        let original = try WorkspaceTextFile(file: file, root: root)
        let draft = FileDraft(original)
        navigation.drafts[file] = draft
        draft.editing = true
        draft.text = "changed"
        navigation.selection = nil
        XCTAssertTrue(navigation.drafts[file] === draft)
        XCTAssertNil(sessions.context(UUID(), root: root).files.drafts[file])
        navigation.selection = file
        await draft.save()
        XCTAssertFalse(draft.modified)
        XCTAssertEqual(try String(contentsOf: file), "changed")
        draft.text = "unsaved"
        try Data("external".utf8).write(to: file)
        await draft.save()
        XCTAssertNotNil(draft.issue)
        draft.refresh(try WorkspaceTextFile(file: file, root: root))
        XCTAssertTrue(draft.conflict)
        XCTAssertEqual(draft.text, "unsaved")
        XCTAssertEqual(try String(contentsOf: file), "external")
    }

    @MainActor
    private func descendant<T: NSView>(_ type: T.Type, in node: NSView) -> T? {
        if let match = node as? T { return match }
        for child in node.subviews {
            if let match = descendant(type, in: child) { return match }
        }
        return nil
    }

    @MainActor
    func testSidebarEditorSelectionAndPreviews() async throws {
        let root = try folder()
        let navigation = FileNavigation()
        let samples = [
            ("README.md", "# Project Notes\n\nA **native** client with `SwiftUI`.\n\n- Preview\n- Edit\n\n> Local draft\n\n```swift\nlet version = 3\n```"),
            ("data.csv", "Name,Status,Count\nDesktop,Ready,12\nMobile,Review,8"),
            ("code.swift", "import Foundation\n\nlet title = \"Example\"\n// Display the result\nprint(title)"),
            ("config.json", "{\"items\":[1,2,3],\"title\":\"Example\"}"),
            ("test.txt", "alpha beta gamma")
        ]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 332, height: 470), styleMask: .borderless,
                              backing: .buffered, defer: false)
        defer { window.contentView = nil }
        for (name, source) in samples {
            let file = root.appendingPathComponent(name)
            try Data(source.utf8).write(to: file)
            navigation.selection = file
            let draft = FileDraft(try WorkspaceTextFile(file: file, root: root))
            navigation.drafts[file] = draft
            draft.editing = name == "test.txt"
            let scheme: ColorScheme = name == "code.swift" ? .dark : .light
            let palette = Palette(scheme, accent: .clay, glass: false)
            let view = InspectorFiles(root: root, revision: UUID(), navigation: navigation, attach: { _ in })
                .frame(width: 332, height: 470).foregroundStyle(palette.ink).background(palette.canvas)
                .environment(\.colorScheme, scheme).environment(\.inkPalette, palette)
            let host = NSHostingView(rootView: view)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize.width, 332, accuracy: 1)
            if draft.editing {
                let editor = try XCTUnwrap(descendant(LiteralTextEditor.Input.self, in: host))
                XCTAssertTrue(window.makeFirstResponder(editor))
                editor.insertText("new", replacementRange: NSRange(location: 6, length: 4))
                XCTAssertEqual(draft.text, "alpha new gamma")
                let range = NSRange(location: 6, length: 3)
                editor.setSelectedRange(range)
                draft.refresh(try WorkspaceTextFile(file: file, root: root))
                await draft.save()
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(editor.selectedRange(), range)
                XCTAssertTrue(window.firstResponder === editor)
                XCTAssertEqual(try String(contentsOf: file), draft.text)
            }
            if let path = ProcessInfo.processInfo.environment["MOWEN_FILE_PREVIEW"] {
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
            }
        }
    }

    @MainActor
    func testHTMLRendersWithoutPageScripts() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 330, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let source = "<title>Preview</title><script>document.title='Script ran'</script><h1>Offline</h1>"
        let host = NSHostingView(rootView: StaticPage(source: source, svg: false))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let web = try XCTUnwrap(descendant(WKWebView.self, in: host))
        let limit = ContinuousClock.now + .seconds(6)
        while (web.title == nil || web.isLoading) && ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(web.configuration.websiteDataStore.isPersistent)
        XCTAssertEqual(web.title, "Preview")
    }
}

extension FilePreviewTests {
    @MainActor
    func testRecoveryRestoresTabsAndProtectsExternalChanges() async throws {
        let root = try folder(), chat = UUID()
        let file = root.appendingPathComponent("draft.txt")
        let other = root.appendingPathComponent("another.txt")
        let url = root.appendingPathComponent("drafts.plist")
        try Data("old".utf8).write(to: file)
        let sessions = WorkspaceSessions()
        let files = sessions.context(chat, root: root).files
        let draft = try FileDraft(WorkspaceTextFile(file: file, root: root))
        draft.text = "unsaved"
        files.drafts[file] = draft
        files.open(file)
        files.open(other)
        files.open(file)
        XCTAssertEqual(files.opened, [file, other])
        files.close(other)
        XCTAssertEqual(files.selection, file)
        let state = sessions.recovery(drafts: [chat: Draft(text: "queued message", images: [Data([3])])])
        let writer = RecoveryWriter()
        writer.schedule(RecoveryState(), to: url) { XCTFail("stale write") }
        try writer.flush(state, to: url)
        try await Task.sleep(for: .milliseconds(400))
        let saved = try RecoveryState.read(url)
        XCTAssertEqual(saved, state)
        let restored = WorkspaceSessions()
        restored.recover(saved, ids: [chat])
        let recovered = restored.context(chat, root: root).files
        XCTAssertEqual(recovered.opened, [file])
        XCTAssertEqual(recovered.drafts[file]?.text, "unsaved")
        try Data("external".utf8).write(to: file)
        await recovered.drafts[file]?.save()
        XCTAssertEqual(try String(contentsOf: file), "external")
        XCTAssertTrue(restored.recovery(drafts: [:]).hasChanges)
        try writer.flush(RecoveryState(), to: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
