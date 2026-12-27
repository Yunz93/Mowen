// SPDX-License-Identifier: MPL-2.0
import XCTest
#if canImport(CoreGraphics)
import CoreGraphics
#endif
@testable import ChatCore

final class WindowLayoutTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 60, width: 1440, height: 810)
    private let original = CGRect(x: 100, y: 100, width: 1040, height: 740)

    func testInspectorFitsBesideChatOnlyInWideWindows() {
        XCTAssertEqual(InspectorLayout(width: 1099, open: true, mini: false), .drawer(420))
        XCTAssertEqual(InspectorLayout(width: 1100, open: true, mini: false), .beside(360))
        XCTAssertEqual(InspectorLayout(width: 1280, open: true, mini: false), .beside(410))
        XCTAssertEqual(InspectorLayout(width: 2400, open: true, mini: false), .beside(520))
        let drawer = InspectorLayout(width: 400, open: true, mini: false)
        XCTAssertTrue(drawer.overlaysChat)
        XCTAssertEqual(drawer.width, 376)
    }

    func testInspectorDoesNotReserveSpaceWhenClosedOrMini() {
        for width: CGFloat in [400, 740, 1120] {
            for (open, mini) in [(false, false), (true, true), (false, true)] {
                let panel = InspectorLayout(width: width, open: open, mini: mini)
                XCTAssertEqual(panel, .hidden)
                XCTAssertFalse(panel.overlaysChat)
                XCTAssertEqual(panel.width, 0)
            }
        }
    }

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

    func testInspectorPreferenceRespectsReadingSpaceAndWindowMode() {
        func layout(_ width: CGFloat, _ preference: CGFloat, mini: Bool = false) -> InspectorLayout {
            InspectorLayout(width: width, open: true, mini: mini, preferredWidth: preference)
        }
        XCTAssertEqual(layout(1100, 600), .beside(380))
        XCTAssertEqual(InspectorLayout(width: 1100, open: true, mini: false,
                                       preferredWidth: 680, historyVisible: false), .beside(604))
        XCTAssertEqual(layout(1450, 600), .beside(600))
        XCTAssertEqual(layout(1450, 200), .beside(340))
        XCTAssertEqual(layout(1800, 990), .beside(720))
        XCTAssertEqual(layout(1099, 600), .drawer(420))
        XCTAssertEqual(layout(1450, 600, mini: true), .hidden)
        for reset in [CGFloat.zero, -1, .infinity, .nan] {
            XCTAssertEqual(layout(1280, reset), .beside(410))
        }
    }
}
