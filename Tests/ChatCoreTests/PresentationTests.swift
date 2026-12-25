import XCTest
@testable import ChatCore

final class PresentationTests: XCTestCase {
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

    func testPartialStreamingBlocks() {
        XCTAssertEqual(ReplyBlock.parse(""), [])
        XCTAssertEqual(ReplyBlock.parse("### 标题\n```swift\nprint(1)"), [.heading("标题"), .code("print(1)")])
        XCTAssertEqual(ReplyBlock.parse("C# 和 #标签"), [.body("C# 和 #标签")])
    }
}
