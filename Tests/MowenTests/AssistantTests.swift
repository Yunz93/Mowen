// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

@MainActor
final class AssistantTests: XCTestCase {
    func testCollaborationDraftRecoveryAndBotCopy() async throws {
        let file = temporaryRoot().appendingPathComponent("draft.plist")
        let id = UUID(), run = UUID()
        let note = CollaborationDraft(goal: "需求", paths: "a.md", supplement: "补充", run: run)
        let state = RecoveryState(drafts: [id: Draft(collaboration: note)])
        XCTAssertFalse(try XCTUnwrap(state.drafts[id]).empty)
        try state.save(to: file)
        let recovered = try RecoveryState.read(file)
        XCTAssertEqual(recovered, state)
        XCTAssertTrue(note.matches(run))
        XCTAssertFalse(note.matches(UUID()))
        var bot = BotProfile.examples(Service.presets[0])[0]
        bot.read = true
        let first = bot.duplicate(in: [bot])
        let next = bot.duplicate(in: [bot, first])
        XCTAssertNotEqual(first.id, bot.id)
        XCTAssertNotEqual(first.name, next.name)
        XCTAssertFalse(first.read)
        XCTAssertEqual(first.capability?.files, false)
        XCTAssertEqual(first.service, bot.service)
    }

    private func temporaryRoot() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testBotSnapshotAndLocalModelAreIsolatedAndRestored() async throws {
        let root = temporaryRoot()
        let store = ChatStore(directory: root)
        let general = store.library.current.service
        let original = store.library.selected
        XCTAssertNil(store.library.current.assistant)
        var bots = BotProfile.examples(Service.presets[1])
        let bot = bots[1]
        XCTAssertTrue(store.saveBots(bots))
        store.setPolicy(.unrestricted, for: original)
        XCTAssertEqual(store.effectivePolicy(for: store.library.current), .unrestricted)
        XCTAssertTrue(store.selectBot(bot.id, for: original))
        XCTAssertEqual(store.library.current.assistant?.bot, bot)
        XCTAssertEqual(store.library.current.service, bot.service)
        XCTAssertNotEqual(store.effectivePolicy(for: store.library.current), .unrestricted)
        XCTAssertTrue(store.configure(Service.presets[2]))
        XCTAssertEqual(store.library.bots?[1].service, bot.service)
        let picker = AssistantPicker(store: store, compact: false, configure: {}, manage: {}, close: {})
        XCTAssertEqual(picker.displayedService(for: bot), Service.presets[2])
        XCTAssertEqual(picker.displayedService(for: nil), general)
        XCTAssertEqual(picker.displayedService(for: bots[0]), bots[0].service)
        bots[1].name = "改名后的工程师"
        XCTAssertTrue(store.saveBots(bots))
        XCTAssertEqual(store.library.current.assistant?.bot, bot)
        XCTAssertEqual(picker.displayedService(for: bots[1]), bot.service)
        XCTAssertEqual(picker.displayedService(for: bot), Service.presets[2])
        store.create()
        XCTAssertEqual(store.library.current.service, general)
        XCTAssertNil(store.library.current.assistant)
        XCTAssertFalse(store.selectBot(bot.id, for: original))
        store.select(original)
        store.shutdown()
        let reopened = ChatStore(directory: root)
        defer { reopened.shutdown() }
        XCTAssertEqual(reopened.library.current.service, Service.presets[2])
        XCTAssertEqual(reopened.library.current.assistant?.bot, bot)
        XCTAssertTrue(reopened.selectBot(bot.id, for: original))
        XCTAssertEqual(reopened.library.current.assistant?.bot, bots[1])
        XCTAssertEqual(reopened.library.current.service, bot.service)
        XCTAssertTrue(reopened.selectBot(nil, for: original))
        XCTAssertEqual(reopened.library.current.service, general)
        XCTAssertNil(reopened.library.current.assistant)
        XCTAssertFalse(reopened.selectBot(UUID(), for: original))
        XCTAssertTrue(reopened.startChat(in: .independent, group: InitialGroup(name: "群聊", members: [bot.id], lead: bot.id, goal: "")))
        XCTAssertFalse(reopened.selectBot(bot.id, for: reopened.library.selected))
    }

    func testBotUsageCountsSnapshotsAndGroupMembershipSeparately() throws {
        let bots = BotProfile.examples(Service.presets[0])
        var solo = Conversation()
        solo.assistant = ChatAssistant(bot: bots[1], general: Service.presets[0])
        let archived = BotUsage(bots[1].id, chats: [solo])
        XCTAssertEqual(archived.snapshots, 1)
        XCTAssertTrue(archived.canDelete)
        var group = Conversation()
        group.group = AgentGroup(config: GroupConfig(members: [bots[1].id]), turns: [])
        let usage = BotUsage(bots[1].id, chats: [solo] + Array(repeating: group, count: 6))
        XCTAssertEqual(usage.snapshots, 1)
        XCTAssertEqual(usage.groups, 6)
        XCTAssertFalse(usage.canDelete)
        XCTAssertEqual(usage.examples.count, 3)
        XCTAssertTrue(BotUsage(bots[0].id, chats: [solo, group]).canDelete)
    }

    func testPickerFitsBothWindowSizes() async throws {
        let store = ChatStore(directory: temporaryRoot())
        defer { store.shutdown() }
        var bots = BotProfile.examples(Service.presets[0])
        bots[1].service = Service.presets[1]
        bots[2].service = Service.presets[2]
        XCTAssertTrue(store.saveBots(bots))
        XCTAssertTrue(store.selectBot(bots[1].id, for: store.library.selected))
        XCTAssertTrue(store.configure(Service.presets[2]))
        for compact in [false, true] {
            let width: CGFloat = compact ? 326 : 456
            let palette = Palette(compact ? .dark : .light, accent: .clay, glass: false)
            let view = AssistantPicker(store: store, compact: compact, configure: {}, manage: {}, close: {})
                .environment(\.inkPalette, palette).environment(\.colorScheme, compact ? .dark : .light)
                .background(palette.canvas)
            let host = NSHostingView(rootView: view)
            let size = host.fittingSize
            XCTAssertEqual(size.width, width, accuracy: 1)
            XCTAssertLessThanOrEqual(size.height, compact ? 370 : 530)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            try await Task.sleep(for: .milliseconds(160))
            host.layoutSubtreeIfNeeded()
            if let path = ProcessInfo.processInfo.environment["MOWEN_GROUP_PREVIEW"],
               let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: path).appendingPathComponent("assistant-\(compact).png"))
            }
        }
    }
}
