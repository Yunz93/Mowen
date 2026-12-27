// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

final class ActivityPanelTests: XCTestCase {
    @MainActor
    func testActivityAndConnectionPanelsFitBothWindows() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ChatStore(directory: root)
        defer { store.shutdown() }
        let vendor = PiCatalog.Vendor(id: "example", name: String(repeating: "Example", count: 15),
                                      oauth: true, apiKey: true, signed: true)
        let recommendation = try XCTUnwrap(ConnectionProvider.list(PiCatalog(providers: [vendor]), saved: []).first)
        for compact in [true, false] {
            let width: CGFloat = compact ? 326 : 480
            let height: CGFloat = compact ? 350 : 480
            let center = ActivityCenter(store: store, compact: compact, close: {})
            let size = NSHostingView(rootView: center).fittingSize
            XCTAssertEqual(size.width, width, accuracy: 1)
            XCTAssertEqual(size.height, height, accuracy: 1)
            let start = ConnectionStart(recommended: recommendation, localDetected: true, compact: compact,
                                        start: {}, other: {}, importPi: {})
            let available = CGSize(width: width - 2 * InkLayout.panelInset(compact), height: height - 80)
            let startSize = NSHostingController(rootView: start).sizeThatFits(in: available)
            XCTAssertLessThanOrEqual(startSize.width, available.width + 1)
            XCTAssertLessThanOrEqual(startSize.height, available.height + 1)
            let editor = ExtensionScopeEditor(name: vendor.name, scope: .init(enabled: true, projects: []),
                                              projects: [], compact: compact, save: { _ in })
            let editorSize = NSHostingView(rootView: editor).fittingSize
            XCTAssertLessThanOrEqual(editorSize.width, width + 1)
            XCTAssertLessThanOrEqual(editorSize.height, height + 1)
        }
    }
}
