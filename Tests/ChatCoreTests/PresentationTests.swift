import XCTest
@testable import ChatCore

final class PresentationTests: XCTestCase {
    func testModelChoicesIncludeCurrentOnceAndKeepDistinctProviders() {
        let active = Service(endpoint: "https://a.example/v1", model: "gpt-5.6-luna")
        let alternate = Service(endpoint: "https://b.example/v1", model: active.model)
        XCTAssertEqual(active.modelChoices(from: []), [active])
        XCTAssertEqual(active.modelChoices(from: [alternate, active, alternate]), [active, alternate])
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

    func testHeadingsAndCodeRemainSeparate() {
        let reply = "## 海边的一天\n\n早上\n\n下午\n```swift\n# heading in code\n  let a = 1\n```\n最后"
        XCTAssertEqual(ReplyBlock.parse(reply), [
            .heading("海边的一天"), .body("早上\n\n下午"),
            .code("# heading in code\n  let a = 1"), .body("最后")
        ])
    }

    func testMiniParagraphSpacingPreservesSoftBreaksAndCode() {
        let text = "## 路线\n上午\n白堤\n\n  \n下午\n茶博\n\n```swift\nlet x = 1\n\nprint(x)\n```"
        XCTAssertEqual(ReplyBlock.parse(text, splitParagraphs: true), [
            .heading("路线"), .body("上午\n白堤"), .body("下午\n茶博"),
            .code("let x = 1\n\nprint(x)")
        ])
        XCTAssertEqual(ReplyBlock.parse("正文\n\n下一段"), [.body("正文\n\n下一段")])
        XCTAssertEqual(ReplyBlock.parse("正文\n\n", splitParagraphs: true), [.body("正文")])
    }

    func testPartialStreamingBlocks() {
        XCTAssertEqual(ReplyBlock.parse(""), [])
        XCTAssertEqual(ReplyBlock.parse("### 标题\n```swift\nprint(1)"), [.heading("标题"), .code("print(1)")])
        XCTAssertEqual(ReplyBlock.parse("C# 和 #标签"), [.body("C# 和 #标签")])
    }
}
