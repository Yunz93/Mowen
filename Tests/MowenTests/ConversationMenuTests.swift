// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

@MainActor final class ConversationMenuTests: XCTestCase {
    private func menu(_ chat: Conversation, mini: Bool = false, running: Bool = false, parent: Bool = false) -> ConversationMenu {
        ConversationMenu(chat: chat, compact: mini, running: running, hasParent: parent, dark: mini) { _ in }
    }

    private func sample() -> Conversation {
        var chat = Conversation()
        chat.usage = SessionUsage(tokens: 8083757, window: 272000, calls: 276, compactions: 1, context: 66285, cost: nil)
        chat.meter = [ModelUsage(provider: "test", model: "test", input: 1, output: 2, cache: 0, tokens: 3,
                                 requests: 1, unpriced: 0, cost: 16.6563448, currency: "USD")]
        chat.messages = [Message(id: UUID(), role: .assistant, text: "Sample", images: [], interrupted: false, model: nil)]
        chat.project = UUID()
        return chat
    }

    func testProjectActionsAndDisabledCommands() {
        let chat = sample()
        let standard = menu(chat, running: true)
        XCTAssertEqual(standard.shortcuts.map(\.id), [.pin, .rename, .branches, .export])
        XCTAssertEqual(standard.commands.map(\.id), [.compact, .turns, .checkpoints, .standalone, .delegate])
        XCTAssertEqual(standard.footer.map(\.id), [.models, .settings, .theme, .delete])
        XCTAssertEqual((standard.commands + standard.footer).filter(\.disabled).map(\.id), [.compact, .models])
        XCTAssertEqual(menu(Conversation()).shortcuts.map(\.id), [.pin, .rename])
        var local = chat
        local.project = nil
        local.workspace = "/tmp"
        local.mode = .chat
        XCTAssertEqual(menu(local).commands.map(\.id), [.compact, .inProject, .delegate])
        XCTAssertTrue(menu(local).commands.last?.disabled == true)
    }

    func testMiniKeepsParentActionsWithinPopover() {
        var chat = sample()
        chat.supervisor = UUID()
        var cny = chat.meter![0]
        cny.currency = "CNY"
        chat.meter?.append(cny)
        let mini = menu(chat, mini: true, running: true, parent: true)
        XCTAssertEqual(mini.commands.map(\.id), [.compact, .newChat, .turns, .checkpoints, .standalone, .parent, .returnResult])
        XCTAssertTrue(mini.commands.last?.disabled == true)
        XCTAssertEqual(mini.footer.map(\.id), [.models, .settings, .delete])
        XCTAssertFalse(menu(chat).commands.contains { [.parent, .returnResult, .delegate].contains($0.id) })
        for view in [mini, menu(sample())] {
            let size = NSHostingView(rootView: view).fittingSize
            XCTAssertEqual(size.width, view.compact ? 290 : 320, accuracy: 1)
            XCTAssertLessThan(size.height, 470)
        }
    }

    func testUsageSummaryKeepsPrecisionAndHandlesMissingContext() {
        let chat = sample()
        XCTAssertEqual(UsageFormat.shortNumber(16.6563448, money: true), 16.66.formatted())
        XCTAssertTrue(UsageFormat.shortNumber(0.0000001).hasPrefix("<"))
        XCTAssertEqual(MenuUsage.fraction(chat.usage!)!, 0.24369, accuracy: 0.00001)
        for window in [0, 100] {
            let usage = SessionUsage(tokens: 1, window: window, calls: 0, compactions: 0, context: 150, cost: nil)
            XCTAssertEqual(MenuUsage.fraction(usage), window == 0 ? nil : 1)
        }
        XCTAssertEqual(ModelUsage.estimatedCosts(chat.meter!).first?.amount, 16.6563448)
    }
}
