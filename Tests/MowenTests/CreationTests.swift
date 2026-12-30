// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

@MainActor
final class CreationTests: XCTestCase {
    private func fixture(_ body: (ChatStore, [BotProfile], URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ChatStore(directory: root)
        defer { store.shutdown() }
        let bots = BotProfile.examples(Service.presets[0])
        XCTAssertTrue(store.saveBots(bots))
        try body(store, bots, root)
    }

    private func directory(_ root: URL, _ name: String) throws -> URL {
        let folder = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func testGroupAutomaticallyCreatesOnlyOneProjectAndChat() async throws {
        try fixture { store, bots, root in
            let before = store.library.chats.count
            let d = CreationDraft(library: store.library)
            XCTAssertFalse(d.dirty)
            d.choose(try directory(root, "橘子账本"), library: store.library)
            XCTAssertTrue(store.library.projects.isEmpty)
            d.name = "  开发组  "
            d.goal = "月度预算"
            d.lead = bots[2].id
            d.toggle(bots[1].id)
            XCTAssertTrue(d.submit(to: store), d.issue ?? "")
            XCTAssertFalse(d.submit(to: store))
            XCTAssertEqual(store.library.projects.count, 1)
            XCTAssertEqual(store.library.chats.count, before + 1)
            XCTAssertFalse(try XCTUnwrap(store.library.currentProject).trusted)
            let c = store.library.current
            XCTAssertEqual(c.name, "开发组")
            XCTAssertEqual(c.project, store.library.projects[0].id)
            let g = try XCTUnwrap(c.group)
            XCTAssertEqual(g.config.members, [bots[0].id, bots[2].id])
            XCTAssertEqual(g.config.lead, bots[2].id)
            XCTAssertEqual(g.config.goal, "月度预算")
            XCTAssertFalse(g.config.read)
            XCTAssertTrue(g.turns.isEmpty)
            XCTAssertTrue(store.running(c.id) == false)
        }
    }

    func testDirectoryClearingAndReuseWithAliases() async throws {
        try fixture { store, bots, root in
            let a = try directory(root, "A/笔记"), b = try directory(root, "B/笔记")
            let draft = CreationDraft(library: store.library)
            XCTAssertEqual(draft.destination, .independent)
            draft.name = "产品组"
            draft.choose(a, library: store.library)
            draft.lead = bots[1].id
            draft.choose(nil, library: store.library)
            XCTAssertTrue(draft.submit(to: store))
            XCTAssertNil(store.library.current.project)
            XCTAssertTrue(store.library.projects.isEmpty)
            store.create()
            let firstChat = store.library.selected
            store.rename(firstChat, name: "保留对话")
            XCTAssertTrue(store.setWorkspace(a))
            XCTAssertEqual(store.library.selected, firstChat)
            let first = try XCTUnwrap(store.library.currentProject)
            XCTAssertFalse(first.trusted)
            store.create()
            XCTAssertFalse(store.setWorkspace(b, for: firstChat))
            XCTAssertTrue(store.setWorkspace(b))
            let second = try XCTUnwrap(store.library.currentProject)
            XCTAssertNotEqual(first.id, second.id)
            store.trustProject(second.id, trusted: true)
            let d = CreationDraft(library: store.library)
            XCTAssertEqual(d.destination, .independent)
            XCTAssertEqual(d.lead, bots[1].id)
            d.name = "设计组"
            d.select(first.id, library: store.library)
            XCTAssertEqual(d.destination, .existing(first.id, try ProjectFolder(a)))
            let alias = root.appendingPathComponent("alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: b)
            d.choose(alias, library: store.library)
            XCTAssertEqual(d.destination, .existing(second.id, try ProjectFolder(b)))
            XCTAssertTrue(d.submit(to: store), d.issue ?? "")
            XCTAssertEqual(store.library.current.project, second.id)
            XCTAssertFalse(try XCTUnwrap(store.library.current.group).config.read)
            XCTAssertEqual(store.library.projects.count, 2)
            XCTAssertTrue(try XCTUnwrap(store.library.currentProject).trusted)
            store.create()
            XCTAssertTrue(store.setWorkspace(alias))
            XCTAssertEqual(store.library.current.project, second.id)
            XCTAssertEqual(store.library.projects.count, 2)
            store.select(firstChat)
            XCTAssertEqual(store.library.current.name, "保留对话")
            XCTAssertEqual(store.library.current.project, first.id)
        }
    }

    func testUnavailableOrRemovedFolderCannotSilentlyCreateIndependentGroup() async throws {
        try fixture { store, _, root in
            let dir = try directory(root, "旧项目")
            XCTAssertTrue(store.setWorkspace(dir))
            let id = try XCTUnwrap(store.library.current.project)
            let d = CreationDraft(library: store.library, project: id)
            d.name = "资料组"
            store.removeProject(id)
            XCTAssertFalse(d.submit(to: store))
            d.choose(root.appendingPathComponent("不存在"), library: store.library)
            XCTAssertNotNil(d.folderError)
            XCTAssertFalse(d.submit(to: store))
            XCTAssertTrue(store.library.projects.isEmpty)
            d.choose(nil, library: store.library)
            XCTAssertTrue(d.submit(to: store))
            XCTAssertNil(store.library.current.project)
        }
    }

    func testRejectedDraftKeepsInputsAndDoesNotCreateOrGrant() async throws {
        try fixture { store, bots, root in
            let selected = store.library.selected
            let d = CreationDraft(library: store.library)
            let dir = try directory(root, "目录")
            d.choose(dir, library: store.library)
            d.name = "  "
            XCTAssertFalse(d.submit(to: store))
            d.name = "开发"
            d.toggle(bots[0].id)
            XCTAssertNil(d.lead)
            XCTAssertFalse(d.submit(to: store))
            d.lead = bots[1].id
            d.goal = String(repeating: "甲", count: 2001)
            XCTAssertFalse(d.submit(to: store))
            d.goal = "原始目标"
            try FileManager.default.moveItem(at: dir, to: root.appendingPathComponent("moved"))
            _ = try directory(root, "目录")
            XCTAssertFalse(d.submit(to: store))
            XCTAssertEqual(store.library.selected, selected)
            XCTAssertTrue(store.library.projects.isEmpty)
            XCTAssertEqual(d.goal, "原始目标")
            d.choose(dir, library: store.library)
            XCTAssertTrue(store.saveBots([bots[2]]))
            XCTAssertFalse(d.submit(to: store))
            d.refreshBots([bots[2]])
            XCTAssertNil(d.lead)
            d.lead = bots[2].id
            XCTAssertTrue(d.submit(to: store), d.issue ?? "")
            XCTAssertFalse(store.library.projects[0].trusted)
        }
    }

    func testCreationIsParkedInMiniAndKeepsDestination() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let runtime = ProcessInfo.processInfo.environment["MOWEN_PI_RUNTIME"].map { URL(fileURLWithPath: $0) }
        let store = ChatStore(directory: root, runtime: runtime ?? root)
        let check = QuitGuard.check
        defer {
            QuitGuard.check = check
            store.shutdown()
            try? FileManager.default.removeItem(at: root)
        }
        var bots = BotProfile.examples(Service.presets[0])
        bots += [
            BotProfile(name: "知行", symbol: "person.2", role: "项目统筹", prompt: "协调", service: Service.presets[0]),
            BotProfile(name: "南星", symbol: "magnifyingglass", role: "业务开发", prompt: "实现", service: Service.presets[0]),
            BotProfile(name: "明镜", symbol: "ladybug", role: "质量保障", prompt: "验证", service: Service.presets[0])
        ]
        XCTAssertTrue(store.saveBots(bots))
        XCTAssertTrue(store.startChat(in: .independent, group: InitialGroup(
            name: "灵感收集", members: [bots[0].id], lead: bots[0].id, goal: "")))
        let other = store.library.selected
        let folder = try ProjectFolder(directory(root, "示例项目/橘子账本"))
        XCTAssertTrue(store.startChat(in: .new(folder, trusted: false), group: InitialGroup(
            name: "预算与分类方案", members: [1, 2, 3, 5].map { bots[$0].id }, lead: bots[3].id, goal: "")))
        let draft = CreationDraft(library: store.library, project: store.library.current.project)
        draft.name = "iOS 开发组"
        let target = draft.destination
        let requested = ModeRequest()
        let request = Binding(get: { requested.value }, set: { requested.value = $0 })
        let host = NSHostingView(rootView: ChatWindow(store: store, panel: .constant(nil),
                                                      windowRequest: request, creation: draft, releaseNotice: nil))
        let window = NSWindow(contentRect: CGRect(x: 20, y: 20, width: 1040, height: 740),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.contentView = host
        defer { window.orderOut(nil) }
        window.orderFront(nil)
        let standard = window.frame.size
        func containsComposer(_ view: NSView) -> Bool {
            view is ComposerEditor.Input || view.subviews.contains { containsComposer($0) }
        }
        for mode in [ChatWindowRequest.mini, .standard] {
            let mini = mode == .mini
            let expected = mini ? CGSize(width: 400, height: 540) : standard
            requested.value = mode
            for _ in 0..<120 {
                if requested.value == nil && window.frame.size == expected { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertNil(requested.value)
            XCTAssertEqual(window.frame.size, expected)
            if mini { store.select(other) }
            try await Task.sleep(for: .milliseconds(300))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(containsComposer(host), mini)
            XCTAssertEqual(store.library.selected, other)
            XCTAssertEqual(draft.name, "iOS 开发组")
            XCTAssertEqual(draft.destination, target)
            XCTAssertEqual(draft.lead, bots[3].id)
            if let path = ProcessInfo.processInfo.environment["MOWEN_GROUP_PREVIEW"],
               let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let name = mini ? "mini" : "restored"
                try bitmap.representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: path).appendingPathComponent("window-\(name).png"))
            }
        }
        XCTAssertTrue(draft.submit(to: store))
        XCTAssertEqual(store.library.currentProject?.name, "橘子账本")
    }

    func testOrdinaryDirectoryAssignmentPreservesDraftAndSelection() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let runtime = ProcessInfo.processInfo.environment["MOWEN_PI_RUNTIME"].map { URL(fileURLWithPath: $0) }
        let store = ChatStore(directory: root, runtime: runtime ?? root)
        let check = QuitGuard.check
        defer {
            QuitGuard.check = check
            store.shutdown()
            try? FileManager.default.removeItem(at: root)
        }
        let folder = try directory(root, "示例项目/橘子账本")
        let original = store.library.selected
        let requested = ModeRequest()
        let request = Binding(get: { requested.value }, set: { requested.value = $0 })
        let host = NSHostingView(rootView: ChatWindow(store: store, panel: .constant(nil), windowRequest: request, releaseNotice: nil))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1040, height: 740),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil }
        window.makeKeyAndOrderFront(nil)
        func capture(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(220))
            host.layoutSubtreeIfNeeded()
            if let path = ProcessInfo.processInfo.environment["MOWEN_GROUP_PREVIEW"],
               let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
            }
        }
        func input(in view: NSView) -> ComposerEditor.Input? {
            if let input = view as? ComposerEditor.Input { return input }
            for child in view.subviews {
                if let editor = input(in: child) { return editor }
            }
            return nil
        }
        try await capture("ordinary")
        let editor = try XCTUnwrap(input(in: host))
        XCTAssertTrue(window.makeFirstResponder(editor))
        let message = "整理本月预算和分类"
        editor.insertText(message, replacementRange: NSRange(location: 0, length: 0))
        let range = NSRange(location: 2, length: 4)
        editor.setSelectedRange(range)
        XCTAssertTrue(store.setWorkspace(folder, for: original))
        try await capture("archived")
        XCTAssertEqual(store.library.selected, original)
        XCTAssertEqual(store.library.chats.count, 1)
        XCTAssertEqual(store.library.currentProject?.name, "橘子账本")
        XCTAssertTrue(input(in: host) === editor)
        XCTAssertEqual(editor.string, message)
        XCTAssertEqual(editor.selectedRange(), range)
        let bots = BotProfile.examples(Service.presets[1])
        XCTAssertTrue(store.saveBots(bots))
        XCTAssertTrue(store.selectBot(bots[1].id, for: original))
        try await capture("bot-chat")
        XCTAssertEqual(editor.string, message)
        XCTAssertEqual(editor.selectedRange(), range)
        requested.value = .mini
        try await Task.sleep(for: .milliseconds(400))
        try await capture("bot-mini")
        XCTAssertEqual(store.library.current.assistant?.bot.id, bots[1].id)
        XCTAssertEqual(input(in: host)?.string, message)
    }

    func testCreationSurfaces() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ChatStore(directory: root)
        defer { store.shutdown() }
        var bots = BotProfile.examples(Service.presets[0])
        bots += [
            BotProfile(name: "知行", symbol: "person.2", role: "项目统筹", prompt: "协调", service: Service.presets[0]),
            BotProfile(name: "南星", symbol: "magnifyingglass", role: "业务开发", prompt: "实现", service: Service.presets[0]),
            BotProfile(name: "明镜", symbol: "ladybug", role: "质量保障", prompt: "验证", service: Service.presets[0])
        ]
        XCTAssertTrue(store.saveBots(bots))
        XCTAssertTrue(store.addProject(try directory(root, "橘子账本"), trusted: false))
        let d = CreationDraft(library: store.library)
        d.name = "iOS 开发组"
        d.toggle(bots[0].id)
        d.lead = bots[3].id
        for (label, width, height) in [("team", 760, 650), ("narrow", 392, 490), ("project", 720, 690), ("existing", 592, 528)] {
            if label == "project" {
                d.choose(try directory(root, "示例项目/松果笔记"), library: store.library)
            }
            if label == "existing" { d.select(store.library.projects[0].id, library: store.library) }
            let dark = label == "narrow"
            let palette = Palette(dark ? .dark : .light, accent: .clay, glass: false)
            let view = ConversationSetup(store: store, draft: d, manageBots: {}, cancel: {}, created: {})
                .environment(\.inkPalette, palette).environment(\.colorScheme, dark ? .dark : .light)
                .background(palette.canvas).tint(palette.accent)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            try await Task.sleep(for: .milliseconds(180))
            host.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(host.fittingSize.width, CGFloat(width + 1))
            XCTAssertLessThanOrEqual(host.fittingSize.height, CGFloat(height + 1))
            if let path = ProcessInfo.processInfo.environment["MOWEN_GROUP_PREVIEW"],
               let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: path).appendingPathComponent("create-\(label).png"))
            }
        }
    }
}

@Observable private final class ModeRequest {
    var value: ChatWindowRequest?
}
