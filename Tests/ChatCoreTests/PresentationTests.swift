// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class PresentationTests: XCTestCase {
    func testModelDisplayName() {
        let active = Service(endpoint: "https://a.example/v1", model: "gpt-5.6-luna")
        XCTAssertEqual(active.displayName, "GPT-5.6 Luna")
    }

    func testCompactionEligibilityFollowsHistoryWithoutUsage() {
        var chat = Conversation()
        XCTAssertFalse(chat.hasCompletedReply)
        chat.messages = [Message(id: UUID(), role: .user, text: "问题", images: [], interrupted: false, model: nil),
                         Message(id: UUID(), role: .assistant, text: "答复", images: [], interrupted: true, model: nil)]
        XCTAssertFalse(chat.hasCompletedReply)
        chat.messages[1].interrupted = false
        XCTAssertNil(chat.usage)
        XCTAssertTrue(chat.hasCompletedReply)
    }

    func testMiniShowsOnlyTheLatestInterruptedRetryInline() {
        for compact in [true, false] {
            XCTAssertEqual(ReplyControls.presentation(compact: compact, streaming: true,
                                                       interrupted: true, canRetry: false), .hidden)
        }
        XCTAssertEqual(ReplyControls.presentation(compact: true, streaming: false,
                                                  interrupted: false, canRetry: true), .hoverMenu)
        XCTAssertEqual(ReplyControls.presentation(compact: true, streaming: false,
                                                  interrupted: true, canRetry: false), .hoverMenu)
        XCTAssertEqual(ReplyControls.presentation(compact: true, streaming: false,
                                                  interrupted: true, canRetry: true), .retryLink)
        XCTAssertEqual(ReplyControls.presentation(compact: false, streaming: false,
                                                  interrupted: false, canRetry: false), .hoverMenu)
        XCTAssertEqual(ReplyControls.presentation(compact: false, streaming: false,
                                                  interrupted: false, canRetry: true), .toolbar)
    }

    func testCalendarSectionsAndPins() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 0, minute: 5)))
        func chat(_ days: Int, pinned: Bool = false) -> Conversation {
            var item = Conversation()
            item.updated = calendar.date(byAdding: .day, value: -days, to: now)!
            item.pinned = pinned
            return item
        }
        let pin = chat(30, pinned: true)
        let sections = HistorySection.group([chat(2), chat(7), pin, chat(6), chat(1), chat(0)],
                                            now: now, calendar: calendar)
        XCTAssertEqual(sections.map(\.id), [.pinned, .today, .yesterday, .week, .earlier])
        XCTAssertEqual(sections[0].chats.map(\.id), [pin.id])
        XCTAssertEqual(sections[3].chats.map(\.updated), [chat(2).updated, chat(6).updated])
        XCTAssertEqual(sections.flatMap(\.chats).count, 6)
        XCTAssertTrue(HistorySection.group([]).isEmpty)
    }

    func testSearchAcrossGroupsAndDisplayNames() {
        var item = Conversation()
        item.name = "Tea"
        item.messages = [Message(id: UUID(), role: .user, text: "海边的一天", images: [], interrupted: false, model: nil)]
        XCTAssertTrue(item.matches("tea"))
        XCTAssertTrue(item.matches("海边"))
        XCTAssertNil(item.searchPreview("Tea"))
        XCTAssertNil(item.searchPreview("  "))
        item.messages[0].text = "明天早晨先去湖边散步，下午去\nTea House。"
        XCTAssertEqual(item.searchPreview(" tea house "), "…步，下午去 Tea House。")
        XCTAssertNil(item.searchPreview("咖啡"))
        XCTAssertFalse(item.matches("咖啡"))
        XCTAssertEqual(Service.presets[2].displayName, "Gemini 2.5 Flash")
        XCTAssertEqual(Service(endpoint: "https://example.com", model: "my-model").displayName, "my-model")
    }

    func testHistorySearchIncludesGroupSnippetsAndCancelsStaleQueries() async throws {
        var chat = Conversation()
        chat.name = "评审组"
        let bot = BotProfile(name: "南星", service: Service.presets[0])
        let reply = GroupReply(id: UUID(), bot: bot, task: "", text: "累计金额用整数分",
                               summary: false, stale: false, error: nil, state: .done)
        let turn = GroupTurn(id: UUID(), question: "如何避免溢出", replies: [reply], tasks: [])
        var config = GroupConfig(members: [bot.id])
        config.goal = "开发离线账本"
        chat.group = AgentGroup(config: config, turns: [turn])
        for term in ["离线", "溢出", "整数分", "南星"] {
            let hits = try await HistoryHit.search([Conversation(), chat], query: " \(term) ")
            XCTAssertEqual(hits.map(\.id), [chat.id])
            XCTAssertEqual(hits.first?.index, 0)
            XCTAssertTrue(hits.first?.snippet?.contains(term) == true)
            if term == "溢出" { XCTAssertEqual(hits.first?.location, .group(turn.id)) }
            if term == "整数分" { XCTAssertEqual(hits.first?.location, .group(reply.id)) }
        }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await HistoryHit.search([chat], query: "溢出")
        }
        do { _ = try await task.value; XCTFail("已取消的搜索不能替换当前结果") }
        catch is CancellationError {}
    }

    func testHistorySearchPrioritizesRecentMessagesAndChecksCancellationInsideAChat() throws {
        var chat = Conversation()
        chat.name = "开发计划"
        let first = Message(id: UUID(), role: .user, text: "上周进度", images: [], interrupted: false, model: nil)
        let last = Message(id: UUID(), role: .assistant, text: "本周进度", images: [],
                           files: [try Attachment(name: "需求清单.txt", text: "不应搜索附件正文")],
                           interrupted: false, model: nil, botName: "南星")
        chat.messages = [first, last]
        XCTAssertEqual(chat.searchPreview("进度"), "本周进度")
        XCTAssertEqual(chat.searchPreview("南星"), "南星")
        XCTAssertEqual(chat.searchPreview("需求"), "需求清单.txt")
        XCTAssertFalse(chat.matches("附件正文"))
        chat.messages = [first] + Array(repeating: last, count: 10000)
        var scanned = 0
        let cancelled = chat.searchHit("上周", index: 0) {
            scanned += 1
            return scanned > 10
        }
        XCTAssertNil(cancelled)
        XCTAssertEqual(scanned, 11)
    }

    func testHeadingsAndCodeRemainSeparate() {
        let reply = "## 海边的一天\n\n早上\n\n下午\n```swift\n# heading in code\n  let a = 1\n```\n最后"
        XCTAssertEqual(ReplyBlock.parse(reply).map(\.content), [
            .heading(2, "海边的一天"), .body("早上"), .body("下午"),
            .code(language: "swift", text: "# heading in code\n  let a = 1"), .body("最后")
        ])
    }

    func testMiniParagraphSpacingPreservesSoftBreaksAndCode() {
        let text = "## 路线\n上午\n白堤\n\n  \n下午\n茶博\n\n```swift\nlet x = 1\n\nprint(x)\n```"
        XCTAssertEqual(ReplyBlock.parse(text).map(\.content), [
            .heading(2, "路线"), .body("上午\n白堤"), .body("下午\n茶博"),
            .code(language: "swift", text: "let x = 1\n\nprint(x)")
        ])
        XCTAssertEqual(ReplyBlock.parse("正文\n\n下一段").map(\.content), [.body("正文"), .body("下一段")])
        XCTAssertEqual(ReplyBlock.parse("正文\n\n").map(\.content), [.body("正文")])
    }

    func testPartialStreamingBlocks() {
        XCTAssertEqual(ReplyBlock.parse(""), [])
        XCTAssertEqual(ReplyBlock.parse("### 标题\n```swift\nprint(1)").map(\.content), [.heading(3, "标题"), .code(language: "swift", text: "print(1)")])
        XCTAssertEqual(ReplyBlock.parse("C# 和 #标签").map(\.content), [.body("C# 和 #标签")])
    }
}
