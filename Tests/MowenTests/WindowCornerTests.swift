import SwiftUI
import XCTest
@testable import Mowen

final class WindowCornerTests: XCTestCase {
    @MainActor
    func testOutlinesClearAllFourCornersWithoutCuttingEdges() throws {
        for radius in [WindowCorners.sheet, WindowCorners.mini, WindowCorners.popover] {
            let view = Color.white.frame(width: 350, height: 390).inkOutline(radius)
            let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
            let pixels = NSBitmapImageRep(cgImage: image)
            let right = image.width - 1, bottom = image.height - 1
            for (x, y) in [(0, 0), (0, bottom), (right, 0), (right, bottom)] {
                XCTAssertEqual(try XCTUnwrap(pixels.colorAt(x: x, y: y)).alphaComponent, 0)
            }
            for (x, y) in [(0, bottom / 2), (right / 2, 0), (right / 2, bottom), (right, bottom / 2)] {
                XCTAssertEqual(try XCTUnwrap(pixels.colorAt(x: x, y: y)).alphaComponent, 1)
            }
        }
    }

    @MainActor
    func testMiniRestoresOriginalWindowBacking() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 540),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.backgroundColor = .blue
        window.isOpaque = true
        window.titlebarAppearsTransparent = false
        let desktop = DesktopWindow()
        desktop.window = window
        desktop.setMiniBacking(true)
        desktop.setMiniBacking(true)
        XCTAssertFalse(window.isOpaque)
        XCTAssertEqual(window.backgroundColor.alphaComponent, 0)
        XCTAssertTrue(window.titlebarAppearsTransparent)
        desktop.setMiniBacking(false)
        XCTAssertTrue(window.isOpaque)
        XCTAssertEqual(window.backgroundColor, .blue)
        XCTAssertFalse(window.titlebarAppearsTransparent)
    }
}
