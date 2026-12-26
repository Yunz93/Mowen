import SwiftUI
import XCTest
@testable import Mowen

final class TranscriptTests: XCTestCase {
    @MainActor
    func testSwitchIgnoresLateVisibilityChangesFromPreviousChat() {
        let a = UUID(), b = UUID()
        var selected = a
        var following = true
        let state = Binding(get: { following }, set: { following = $0 })
        let first = state.transcriptFollow(for: a) { selected }
        let second = state.transcriptFollow(for: b) { selected }
        first.wrappedValue = false
        XCTAssertFalse(following)
        selected = b
        second.wrappedValue = true
        first.wrappedValue = false
        XCTAssertTrue(following)
        second.wrappedValue = false
        first.wrappedValue = true
        XCTAssertFalse(following)
        second.wrappedValue = true
        XCTAssertTrue(following)
    }

    @MainActor
    func testToolTimeUsesMillisecondsForShortCalls() {
        XCTAssertEqual(ToolSummary.elapsed(0), "不足 1 毫秒")
        XCTAssertEqual(ToolSummary.elapsed(4), "4 毫秒")
        XCTAssertEqual(ToolSummary.elapsed(999), "999 毫秒")
        XCTAssertEqual(ToolSummary.elapsed(1000), "1.0 秒")
        XCTAssertEqual(ToolSummary.elapsed(5311), "5.3 秒")
    }
}
