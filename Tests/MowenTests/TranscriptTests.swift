import ChatCore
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
        let english = LanguageSettings.shared.resolved == .english
        XCTAssertEqual(ToolSummary.elapsed(0), english ? "Under 1 ms" : "不足 1 毫秒")
        XCTAssertEqual(ToolSummary.elapsed(4), english ? "4 ms" : "4 毫秒")
        XCTAssertEqual(ToolSummary.elapsed(999), english ? "999 ms" : "999 毫秒")
        XCTAssertEqual(ToolSummary.elapsed(1000), english ? "1.0 s" : "1.0 秒")
        XCTAssertEqual(ToolSummary.elapsed(5311), english ? "5.3 s" : "5.3 秒")
    }
}
