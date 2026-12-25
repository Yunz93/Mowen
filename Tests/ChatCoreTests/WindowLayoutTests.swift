import XCTest
#if canImport(CoreGraphics)
import CoreGraphics
#endif
@testable import ChatCore

final class WindowLayoutTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 60, width: 1440, height: 810)
    private let original = CGRect(x: 100, y: 100, width: 1040, height: 740)

    func testRoundTripRetainsBothFrames() {
        var layout = WindowLayout()
        let mini = layout.toggle(from: original, visibleScreens: [screen], currentScreen: screen)
        XCTAssertTrue(layout.isMini)
        XCTAssertEqual(mini, CGRect(x: 740, y: 300, width: 400, height: 540))
        let moved = CGRect(x: 260, y: 80, width: 370, height: 450)
        XCTAssertEqual(layout.toggle(from: moved, visibleScreens: [screen], currentScreen: screen), original)
        XCTAssertFalse(layout.isMini)
        XCTAssertEqual(layout.toggle(from: original, visibleScreens: [screen], currentScreen: screen), moved)
    }

    func testDisconnectedDisplayAndDock() {
        var layout = WindowLayout()
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let standard = CGRect(x: -1800, y: 50, width: 1590, height: 920)
        let mini = layout.toggle(from: standard, visibleScreens: [left, screen], currentScreen: left)
        XCTAssertTrue(left.contains(mini))
        let restored = layout.toggle(from: mini, visibleScreens: [screen], currentScreen: screen)
        XCTAssertTrue(screen.contains(restored))
        XCTAssertEqual(restored.size, screen.size)
    }

    func testOffscreenOriginAndMinimumSize() {
        var layout = WindowLayout()
        let mini = layout.toggle(from: original.offsetBy(dx: 800, dy: -400), visibleScreens: [], currentScreen: screen)
        XCTAssertTrue(screen.contains(mini))
        _ = layout.toggle(from: CGRect(x: 200, y: 200, width: 200, height: 250),
                          visibleScreens: [screen], currentScreen: screen)
        let resized = layout.toggle(from: original, visibleScreens: [screen], currentScreen: screen)
        XCTAssertEqual(resized.size, layout.minimum)
    }
}
