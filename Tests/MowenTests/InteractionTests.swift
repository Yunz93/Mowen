// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

final class InteractionTests: XCTestCase {
    @MainActor
    func testChoiceCollapsesToMenuInsteadOfCompressingLongOptions() {
        let names = ["Default", "Minimal", "Low", "Medium", "High", "Extra high", "Maximum"]
        let choice = InkChoice(title: "Thinking", selection: .constant("High"), options: names,
                               segmented: true, compact: true) { $0 }
        let host = NSHostingController(rootView: choice)
        let narrow = host.sizeThatFits(in: CGSize(width: 200, height: 60))
        let wide = host.sizeThatFits(in: CGSize(width: 650, height: 60))
        XCTAssertLessThanOrEqual(narrow.width, 200)
        XCTAssertGreaterThan(wide.width, 300)
        XCTAssertGreaterThanOrEqual(narrow.height, 24)
        XCTAssertGreaterThanOrEqual(wide.height, 24)
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url.resolvingSymlinksInPath()
    }

    func testAgentSkillMentionUsesInstalledMetadataOutsideChatOnlyMode() async throws {
        let home = try folder()
        let dir = home.appendingPathComponent(".agents/skills/folder")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("SKILL.md")
        let text = "---\nname: copy-editor\ndescription: Edit prose\n---\nReview."
        try Data(text.utf8).write(to: file)
        try Data("broken".utf8).write(to: home.appendingPathComponent("resources.json"))
        let runtime = PiRuntime(parent: home)
        var chat = Conversation()
        let choices = try await QuickAction.find("@EDITOR", chat: chat, runtime: runtime, home: home)
        XCTAssertEqual(choices.count, 1)
        guard case let .skill(skill) = choices.first else { return XCTFail("Missing skill") }
        XCTAssertEqual(skill.name, "copy-editor")
        XCTAssertEqual(try runtime.skillReference(skill).text, text)
        chat.mode = .chat
        let excluded = try await QuickAction.find("@EDITOR", chat: chat, runtime: runtime, home: home)
        XCTAssertTrue(excluded.isEmpty)
        try Data(text.replacingOccurrences(of: "copy-editor", with: "other").utf8).write(to: file)
        XCTAssertThrowsError(try runtime.skillReference(skill))
    }

    @MainActor
    func testTemplateSearchPreservesExactCommandsAndEditorFitsMini() async throws {
        let runtime = PiRuntime(parent: try folder())
        let library = PromptLibrary(runtime: runtime)
        let project = UUID()
        library.select(project)
        try library.save(nil, title: "Git 变更摘要", body: "逐项总结\n输出表格", project: project)
        let chat = Conversation()
        let lookup = try await QuickAction.find("/摘要", chat: chat, runtime: runtime, templates: library.templates)
        guard case let .prompt(item) = lookup.first else { return XCTFail("Missing custom prompt") }
        XCTAssertEqual(item.body, "逐项总结\n输出表格")
        let git = try await QuickAction.find("/git", chat: chat, runtime: runtime, templates: library.templates)
        guard case .command("git", _) = git.first else { return XCTFail("Command was shadowed") }
        let view = PromptEditor(library: library, item: nil, project: project, compact: true)
        let size = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 326, height: 500))
        XCTAssertLessThanOrEqual(size.width, 326)
        XCTAssertLessThanOrEqual(size.height, 350)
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
    func testRulesDraftPreservesUnicodeSpellingAndDetectsExternalNormalization() throws {
        let root = try folder(), draft = RulesDraft()
        let file = root.appendingPathComponent("AGENTS.md")
        let original = "SKU: caf\u{e9}", decomposed = "SKU: cafe\u{301}"
        try Data(original.utf8).write(to: file)
        try draft.reload(at: root)
        draft.editing = decomposed
        XCTAssertTrue(draft.modified)
        try draft.reload(at: root)
        XCTAssertEqual(Data(draft.editing.utf8), Data(decomposed.utf8))
        try draft.save(at: root)
        XCTAssertEqual(try Data(contentsOf: file), Data(decomposed.utf8))
        draft.editing += "!"
        try Data(original.utf8).write(to: file)
        XCTAssertThrowsError(try draft.save(at: root))
        XCTAssertEqual(try Data(contentsOf: file), Data(original.utf8))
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
    func testPublicWebApprovalExplainsItsTurnScopeAndFitsMini() throws {
        let data = Data(#"{"id":"\#(UUID())","name":"mowen_web","extension":false,"detail":"SwiftUI","webTurn":true}"#.utf8)
        let request = try JSONDecoder().decode(ToolRequest.self, from: data)
        let approval = ToolApproval(request: request, compact: true) { _,_ in }
        XCTAssertTrue(approval.explanation.contains("Bing"))
        let view = MiniApproval(request: request, draft: Draft(), runtime: PiRuntime(parent: try folder()))
        let size = NSHostingView(rootView: view).fittingSize
        XCTAssertLessThanOrEqual(size.height, 390 - 42 - 24)
        XCTAssertEqual(size.width, 326, accuracy: 1)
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
    @State private var typing = false
    var body: some View {
        VStack(spacing: 8) {
            ToolApproval(request: request, compact: true) { _,_ in }
            Composer(draft: .constant(draft), importing: .constant(false), typing: $typing,
                     compact: true, condensed: true, fastAvailable: false, project: nil,
                     mode: .standard, setMode: { _ in }, references: [], policy: .ai,
                     setPolicy: { _ in }, running: true, palette: Palette(.light, accent: .clay, glass: false),
                     showConfiguration: {}, send: {}, stop: {}, chat: Conversation(), runtime: runtime,
                     prompts: PromptLibrary(runtime: runtime), command: { _ in }, append: { _ in }, canSteer: true)
        }.frame(width: 326)
    }
}

extension InteractionTests {
    @MainActor
    func testSteeringCommandReachesRustAndRejectsAnExpiredTurn() throws {
        let store = ChatStore(directory: try folder())
        defer { store.shutdown() }
        let chat = store.library.current
        XCTAssertFalse(store.steer(UUID(), reply: UUID()))
        XCTAssertEqual(store.commandError, "本轮已结束，请直接发送。")
        XCTAssertEqual(store.library.current, chat)
        XCTAssertTrue(store.steering.isEmpty)
    }

    func testSteeringIsLimitedToOneTextMessageInTheCurrentTurn() throws {
        let text = Message(id: UUID(), role: .user, text: "guide", images: [], interrupted: false, model: nil)
        let image = Message(id: UUID(), role: .user, text: "", images: [Data([1])], interrupted: false, model: nil)
        let file = Message(id: UUID(), role: .user, text: "", images: [],
                           files: [try Attachment(name: "file", text: "test")], interrupted: false, model: nil)
        func queue(running: Bool = true, compacting: Bool = false, pending: UUID? = nil) -> TurnQueue {
            TurnQueue(messages: [text, image, file], running: running, compacting: compacting,
                      steering: pending.map { [$0] } ?? [])
        }
        XCTAssertTrue(queue().canSteer(text))
        XCTAssertFalse(queue().canSteer(image))
        XCTAssertFalse(queue().canSteer(file))
        XCTAssertFalse(queue(running: false).canSteer(text))
        XCTAssertFalse(queue(compacting: true).canSteer(text))
        XCTAssertFalse(queue(pending: text.id).canSteer)
        XCTAssertTrue(queue(pending: UUID()).canSteer, "An unrelated chat must not block steering")
    }

    @MainActor
    func testResizingModelAndApprovalControlsKeepsDraftEditorAndSelection() async throws {
        let runtime = PiRuntime(parent: try folder())
        let palette = Palette(.light, accent: .clay, glass: false)
        let host = NSHostingView(rootView: QueuePreview(runtime: runtime, compact: false, palette: palette))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 200),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func editorField(in view: NSView) -> ComposerEditor.Input? {
            if let field = view as? ComposerEditor.Input, field.isEditable { return field }
            return view.subviews.lazy.compactMap { editorField(in: $0) }.first
        }
        host.layoutSubtreeIfNeeded()
        let field = try XCTUnwrap(editorField(in: host))
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(window.firstResponder as? ComposerEditor.Input)
        let selection = NSRange(location: 2, length: 2)
        editor.setSelectedRange(selection)
        for width: CGFloat in [440, 720, 496, 720] {
            window.setContentSize(CGSize(width: width, height: 200))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertTrue(editorField(in: host) === field)
            XCTAssertTrue(window.firstResponder === editor)
            XCTAssertEqual(editor.selectedRange(), selection)
        }
    }

    @MainActor
    func testQueueAndSteeringControlsFitStandardAndMiniWindows() async throws {
        let runtime = PiRuntime(parent: try folder())
        for width: CGFloat in [326, 440, 720] {
            let mini = width == 326
            let scheme: ColorScheme = mini ? .dark : .light
            let palette = Palette(scheme, accent: .clay, glass: false)
            let view = QueuePreview(runtime: runtime, compact: mini, palette: palette)
                .frame(width: width).padding(12).background(palette.canvas)
                .environment(\.colorScheme, scheme).environment(\.inkPalette, palette).foregroundStyle(palette.ink)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            try await Task.sleep(for: .milliseconds(100))
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize.width, width + 24, accuracy: 1)
            XCTAssertLessThan(host.fittingSize.height, mini ? 164 : 228)
            if let path = ProcessInfo.processInfo.environment["MOWEN_QUEUE_PREVIEW"] {
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("queue-\(Int(width)).png"))
            }
        }
    }
}

private struct QueuePreview: View {
    let runtime: PiRuntime
    let compact: Bool
    let palette: Palette
    @State private var typing = false
    var body: some View {
        let messages = (1...3).map { _ in
            Message(id: UUID(), role: .user, text: "整理测试结果，按优先级列出需要跟进的问题。",
                    images: [], interrupted: false, model: nil)
        }
        let queue = TurnQueue(messages: messages, running: true, compacting: false, steering: [])
        VStack(alignment: .trailing, spacing: 8) {
            QueueBar(queue: queue, compact: compact, badgeOnly: false, steer: { _ in }, edit: { _ in },
                     remove: { _ in }, resume: {})
            Composer(draft: .constant(Draft(text: "优先检查登录流程")), importing: .constant(false), typing: $typing,
                     compact: compact, condensed: false, fastAvailable: false, project: nil,
                     mode: .standard, setMode: { _ in }, references: [], policy: .ai,
                     setPolicy: { _ in }, running: true, palette: palette,
                     showConfiguration: {}, send: {}, stop: {}, chat: Conversation(), runtime: runtime,
                     prompts: PromptLibrary(runtime: runtime), command: { _ in }, append: { _ in }, canSteer: queue.canSteer)
        }
    }
}

extension InteractionTests {
    @MainActor
    func testApprovalModesFitStandardAndMiniWindows() async throws {
        let store = ChatStore(directory: try folder())
        defer { store.shutdown() }
        let project = try folder().appendingPathComponent("Mowen")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        XCTAssertTrue(store.addProject(project, trusted: true))
        for compact in [false, true] {
            let scheme: ColorScheme = compact ? .dark : .light
            let palette = Palette(scheme, accent: .clay, glass: false)
            let panel = ApprovalSettings(compact: compact, chat: store.library.current,
                                         project: store.library.currentProject, policy: .ai,
                                         setMode: { _ in }, setPolicy: { _ in })
                .environment(\.colorScheme, scheme).environment(\.inkPalette, palette)
                .foregroundStyle(palette.ink)
            let host = NSHostingView(rootView: panel)
            XCTAssertEqual(host.fittingSize.width, compact ? 326 : 454, accuracy: 1)
            XCTAssertLessThanOrEqual(host.fittingSize.height, compact ? 418 : 500)
            if let path = ProcessInfo.processInfo.environment["MOWEN_APPROVAL_PREVIEW"] {
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = host
                defer { window.contentView = nil }
                try await Task.sleep(for: .milliseconds(300))
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("approval-\(compact).png"))
            }
        }
    }
}

extension InteractionTests {
    @MainActor
    func testApprovalExplainsActualSandboxBoundary() throws {
        let input = #"{"id":"00000000-0000-0000-0000-000000000001","name":"bash","detail":"python3 -m unittest","extension":false,"sandboxed":true}"#
        var request = try JSONDecoder().decode(ToolRequest.self, from: Data(input.utf8))
        XCTAssertEqual(ToolApproval(request: request, compact: true) { _,_ in }.explanation,
                       tr("仅在项目沙箱中执行，无法联网或监听本机端口。结果会发给当前模型。"))
        request.sandboxed = false
        XCTAssertEqual(ToolApproval(request: request, compact: false) { _,_ in }.explanation,
                       tr("以你的本机权限运行，结果会发给当前模型。请核对参数。"))
    }
}
