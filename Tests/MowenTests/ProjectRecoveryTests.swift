// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore
@testable import Mowen

@MainActor
final class ProjectRecoveryTests: XCTestCase {
    func testLineAuthorizationBindsBytes() throws {
        let source = "标题\n旧版\n结尾\n"
        let result = try XCTUnwrap(EditWindow(source: source, ranges: "1， 2-3"))
        XCTAssertEqual(result.lines, [[1,1],[2,3]])
        XCTAssertEqual(result.digest,"b30baf747ca3046219f898f1170c715461479c845f83704d84ee93a3b98f843d")
        XCTAssertNotNil(EditWindow(source: "一\r\n二", ranges: "2"))
        for bad in ["", "0", "2-1", "1-2,2-3", "4", "1,", " 2--3"] {
            XCTAssertNil(EditWindow(source: source, ranges: bad))
        }
    }

    func testFirstTeamAndActionRouting() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ChatStore(directory: dir)
        defer { store.shutdown() }
        let draft = CreationDraft(library: store.library)
        draft.goal = "修复 watering.test.js 的日期断言"
        draft.name = "浇水项目"
        draft.addRecommended(to: store)
        let members = draft.members
        XCTAssertEqual(members.count, 3)
        XCTAssertEqual(draft.lead, members.first)
        draft.addRecommended(to: store)
        XCTAssertEqual(draft.members, members)
        XCTAssertTrue(draft.submit(to: store))
        let chatID = store.library.selected
        XCTAssertTrue(try store.projectRun("propose", chat: chatID, run: nil, text: draft.goal, credential: { _ in "fake" }))
        var chat = store.library.current
        let initial = try XCTUnwrap(chat.group?.projects?.last)
        XCTAssertTrue(try store.projectRun("stop", chat: chatID, run: initial))
        var data = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(initial)) as? [String:Any])
        data["phase"] = "working"
        data["paused"] = true
        func decode() throws -> ProjectRun {
            try JSONDecoder().decode(ProjectRun.self, from: JSONSerialization.data(withJSONObject: data))
        }
        XCTAssertEqual(try decode().recovery, .resume)
        let spec: [String:Any] = ["id":"T4","title":"日期断言","skill":"JS","instruction":"交付","check":"20 项",
                                  "op":"write","path":"tests/watering.test.js","source":"","deps":[],"independent":true]
        var task: [String:Any] = ["spec":spec,"version":1,"reason":"能力","locked":false,"moved":false,"state":"failed"]
        data["tasks"] = [task]
        let blocked = try decode()
        XCTAssertEqual(blocked.recovery, .task("T4"))
        chat.group?.projects = [blocked]
        for term in ["watering.test.js", "日期断言"] {
            let hits = try await HistoryHit.search([chat], query: term, scope: .groups)
            XCTAssertEqual(hits.first?.location, .project(initial.id, "T4"))
        }
        data["phase"] = "failed"
        data["paused"] = false
        task["state"] = "done"
        data["tasks"] = [task]
        var live = try XCTUnwrap(data["live"] as? [String:Any])
        live["frozen"] = ["tests/watering.test.js":"hash"]
        data["live"] = live
        XCTAssertEqual(try decode().recovery, .approveChange)
    }
}
