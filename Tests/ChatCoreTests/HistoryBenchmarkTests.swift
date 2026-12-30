// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class HistoryBenchmarkTests: XCTestCase {
    func testSearchNavigationReusesHits() async throws {
        let chats = (0..<1500).map { i in
            var chat = Conversation()
            chat.name = "记录 \(i)"
            let body = String(repeating: "讨论项目进度。", count: 20) + (i.isMultiple(of: 10) ? "验收" : "")
            chat.messages = [Message(id: UUID(), role: .user, text: body, images: [], interrupted: false, model: nil)]
            return chat
        }
        let clock = ContinuousClock()
        let begin = clock.now
        let hits = try await HistoryHit.search(chats, query: "验收")
        XCTAssertEqual(hits.count, 150)
        let search = begin.duration(to: clock.now)
        let navigation = clock.measure {
            for index in 0..<1000 { XCTAssertEqual(hits[index % hits.count].index, index % hits.count) }
        }
        print("metric=search chats=1500 first=\(search) cached_navigation_1000=\(navigation)")
    }

    func testLargeHistoryGroupingAndReport() {
        let now = Date()
        let chats: [Conversation] = (0..<1500).map { i in
            var chat = Conversation()
            chat.updated = now.addingTimeInterval(-Double((i * 73) % 1500) * 900)
            chat.pinned = i.isMultiple(of: 100)
            chat.meter = [ModelUsage(provider: "demo", model: String(i % 5), input: 1, output: 2, cache: 3,
                                     tokens: 6, requests: 1, unpriced: 1, cost: 0)]
            return chat
        }
        func sample(_ label: String, _ work: () -> Int, expected: Int) {
            var times = [UInt64]()
            for _ in 0..<30 {
                let start = DispatchTime.now().uptimeNanoseconds
                let count = work()
                times.append((DispatchTime.now().uptimeNanoseconds - start) / 1000)
                XCTAssertEqual(count, expected)
            }
            times.sort()
            print("metric=\(label) chats=1500 p50_us=\(times[15]) p95_us=\(times[28])")
        }
        sample("group", { HistorySection.group(chats, now: now).reduce(0) { $0 + $1.chats.count } }, expected: 1500)
        sample("report", { Int(ModelUsage.report(chats).reduce(0) { $0 + $1.tokens }) }, expected: 9000)
    }
}
