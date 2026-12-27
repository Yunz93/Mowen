// SPDX-License-Identifier: MPL-2.0
import AppKit
import XCTest
@testable import Mowen

final class InspectorDividerTests: XCTestCase {
    @MainActor
    func testDividerUsesWindowCoordinatesAndCommitsOnlyOnRelease() throws {
        let handle = DividerHandle.Handle()
        var previews: [CGFloat] = []
        var saved: [CGFloat?] = []
        handle.update = { delta, finished in
            if finished { saved.append(delta) }
            else if let delta { previews.append(delta) }
        }
        func event(_ type: NSEvent.EventType, _ x: CGFloat, clicks: Int = 1) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 20),
                                             modifierFlags: [], timestamp: 0, windowNumber: 0,
                                             context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
        }

        XCTAssertTrue(handle.acceptsFirstMouse(for: try event(.leftMouseDown, 760)))
        handle.mouseDown(with: try event(.leftMouseDown, 760))
        handle.mouseUp(with: try event(.leftMouseUp, 760))
        XCTAssertTrue(saved.isEmpty)

        handle.mouseDown(with: try event(.leftMouseDown, 760))
        handle.mouseDragged(with: try event(.leftMouseDragged, 740))
        handle.setFrameOrigin(CGPoint(x: 735, y: 0))
        handle.mouseDragged(with: try event(.leftMouseDragged, 726))
        XCTAssertEqual(previews, [-20, -34])
        XCTAssertTrue(saved.isEmpty)
        handle.mouseUp(with: try event(.leftMouseUp, 726))
        XCTAssertEqual(saved, [-34])

        handle.mouseDown(with: try event(.leftMouseDown, 726, clicks: 2))
        handle.mouseUp(with: try event(.leftMouseUp, 726, clicks: 2))
        XCTAssertEqual(saved, [-34, nil])
    }
}
