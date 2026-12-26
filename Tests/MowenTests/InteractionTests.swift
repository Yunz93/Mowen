import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

final class InteractionTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url.resolvingSymlinksInPath()
    }

    func testKeyboardSelectionAndExplicitSendDoNotStopAnActiveTurn() {
        var cursor = ChoiceCursor()
        XCTAssertFalse(cursor.move(.downArrow, count: 0))
        XCTAssertFalse(cursor.move(.leftArrow, count: 2))
        XCTAssertTrue(cursor.move(.downArrow, count: 2))
        XCTAssertTrue(cursor.move(.downArrow, count: 2))
        XCTAssertEqual(cursor.index, 1)
        XCTAssertEqual(ComposerIntent.submit(running: true, explicit: false, loading: false,
                                            count: 2, index: cursor.index), .choose(1))
        XCTAssertEqual(ComposerIntent.submit(running: true, explicit: true, loading: false,
                                            count: 2, index: cursor.index), .queue)
        XCTAssertTrue(cursor.move(.upArrow, count: 2))
        XCTAssertEqual(cursor.index, 0)
        XCTAssertEqual(ComposerIntent.submit(running: false, explicit: false, loading: true, count: 0, index: 0), .wait)
        XCTAssertEqual(ComposerIntent.submit(running: false, explicit: true, loading: true, count: 0, index: 0), .send)
        XCTAssertEqual(ComposerIntent.submit(running: true, explicit: false, loading: false, count: 0, index: 0), .queue)
    }

    @MainActor
    func testSidebarReturnsToPreviousFileAndDraftOnlyWithinSameChatAndRoot() throws {
        let root = try folder(), other = try folder()
        let sessions = WorkspaceSessions()
        let chat = Conversation(), second = Conversation()
        let context = sessions.context(chat.id, root: root)
        context.files.filter = "src"
        context.files.selection = root.appendingPathComponent("first.swift")
        context.review.message = "WIP"
        context.rules.category = "模板"
        XCTAssertNil(sessions.context(second.id, root: root).files.selection)
        XCTAssertEqual(sessions.context(chat.id, root: other).review.message, "")
        let restored = sessions.context(chat.id, root: root)
        XCTAssertEqual(restored.files.filter, "src")
        XCTAssertEqual(restored.files.selection?.lastPathComponent, "first.swift")
        XCTAssertEqual(restored.review.message, "WIP")
        XCTAssertEqual(restored.rules.category, "模板")
        sessions.prune([second])
        XCTAssertFalse(sessions.context(chat.id, root: root) === restored)
    }

    @MainActor
    func testGitRefreshPreservesReviewUntilTheWorktreeChanges() throws {
        let root = try folder(), git = WorkspaceGit(root: root)
        try git.apply(.initialize, expected: nil)
        let file = root.appendingPathComponent("review.txt")
        try "one".write(to: file, atomically: true, encoding: .utf8)
        let review = ReviewSession()
        review.update(try git.summary())
        let change = try XCTUnwrap(review.summary?.changes.first)
        review.expanded = change
        review.viewed.insert(change.path)
        review.message = "Draft"
        let version = review.diffVersion
        review.update(try git.summary())
        XCTAssertEqual(review.diffVersion, version)
        XCTAssertTrue(review.viewed.contains(change.path))
        try "two more lines\n".write(to: file, atomically: true, encoding: .utf8)
        review.update(try git.summary())
        XCTAssertNotEqual(review.diffVersion, version)
        XCTAssertTrue(review.viewed.isEmpty)
        XCTAssertEqual(review.expanded?.path, change.path)
        XCTAssertEqual(review.message, "Draft")
    }

    @MainActor
    func testRulesDraftSurvivesReloadAndRefusesToOverwriteExternalChanges() throws {
        let root = try folder(), draft = RulesDraft()
        try draft.reload(at: root)
        XCTAssertFalse(draft.modified)
        draft.editing = "first"
        try draft.save(at: root)
        draft.editing = "本地编辑"
        let file = root.appendingPathComponent("AGENTS.md")
        try "外部编辑".write(to: file, atomically: true, encoding: .utf8)
        try draft.reload(at: root)
        XCTAssertEqual(draft.editing, "本地编辑")
        XCTAssertThrowsError(try draft.save(at: root))
        XCTAssertEqual(try WorkspaceFiles.rules(at: root), "外部编辑")
        try draft.reload(at: root, discard: true)
        XCTAssertEqual(draft.editing, "外部编辑")
        XCTAssertFalse(draft.modified)
    }

    @MainActor
    func testBrowserLateFinishDoesNotReplaceTypingAndEscapeReverts() {
        let browser = BrowserSession()
        browser.edit("localhost:9000/正在输入")
        browser.webView(browser.view, didFinish: nil)
        XCTAssertEqual(browser.address, "localhost:9000/正在输入")
        browser.current = URL(string: "https://example.org/previous")
        browser.revert()
        XCTAssertEqual(browser.address, "https://example.org/previous")
        browser.edit("file:///tmp")
        browser.navigate()
        XCTAssertNotNil(browser.failure)
        XCTAssertFalse(browser.loading)
        browser.revert()
        XCTAssertNil(browser.failure)
    }

    @MainActor
    func testLogoutAffectsAllSavedModelsOfTheProviderButNotAPIKeys() throws {
        let store = ChatStore(directory: try folder())
        defer { store.shutdown() }
        let vendor = PiCatalog.Vendor(id: "openai", name: "OpenAI", oauth: true, apiKey: true, signed: true)
        let entry = PiCatalog.Entry(id: "test", name: "test", endpoint: "https://example.org", levels: [.off], images: false)
        let saved = Service(vendor: vendor, entry: entry, oauth: true)
        var another = saved
        another.model = "second"
        XCTAssertNil(store.signedIn(saved))
        store.setSignedIn(true, provider: vendor.id)
        XCTAssertEqual(store.signedIn(another), true)
        store.setSignedIn(false, provider: vendor.id)
        XCTAssertEqual(store.signedIn(saved), false)
        XCTAssertEqual(store.signedIn(another), false)
        XCTAssertNil(store.signedIn(Service(vendor: vendor, entry: entry, oauth: false)))
    }

    @MainActor
    func testInvalidProjectActionDoesNotOfferToSaveAgain() throws {
        let store = ChatStore(directory: try folder())
        defer { store.shutdown() }
        let root = try folder()
        XCTAssertTrue(store.addProject(root, trusted: false))
        XCTAssertFalse(store.addProject(root, trusted: true))
        XCTAssertNotNil(store.commandError)
        XCTAssertNil(store.storageError)
        store.dismissCommandError()
        XCTAssertNil(store.commandError)
        XCTAssertFalse(try XCTUnwrap(store.library.currentProject).trusted)
    }

    @MainActor
    func testLongApprovalFitsMiniWindowAndSearchStaysWithinTheSheet() throws {
        let request = ToolRequest(id: UUID(), name: "bash", detail: String(repeating: "echo content\n", count: 100),
                                  options: nil, isExtension: false)
        let file = try Attachment(name: "README.md", text: "sample")
        let draft = Draft(text: String(repeating: "line\n", count: 12), files: Array(repeating: file, count: 4))
        let view = MiniApproval(request: request, draft: draft, runtime: PiRuntime(parent: try folder()))
        let size = NSHostingView(rootView: view).fittingSize
        XCTAssertLessThanOrEqual(size.height, 390 - 42 - 24)
        XCTAssertEqual(size.width, 326, accuracy: 1)
        let search = HistorySearch(chats: [Conversation()], compact: true, select: { _ in })
        XCTAssertEqual(NSHostingView(rootView: search).fittingSize, CGSize(width: 326, height: 296))
    }
}

private struct MiniApproval: View {
    let request: ToolRequest
    let draft: Draft
    let runtime: PiRuntime
    @FocusState private var typing: Bool
    var body: some View {
        VStack(spacing: 8) {
            ToolApproval(request: request, compact: true) { _,_ in }
            Composer(draft: .constant(draft), importing: .constant(false), typing: $typing,
                     compact: true, condensed: true, fastAvailable: false, project: nil,
                     mode: .standard, setMode: { _ in }, references: [], policy: .ai,
                     setPolicy: { _ in }, running: true, palette: Palette(.light, accent: .clay, glass: false),
                     showConfiguration: {}, send: {}, stop: {}, chat: Conversation(), runtime: runtime,
                     command: { _ in }, append: { _ in }, canSteer: true)
        }.frame(width: 326)
    }
}
