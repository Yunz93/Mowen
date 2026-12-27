// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class HistoryBenchmarkTests: XCTestCase {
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
