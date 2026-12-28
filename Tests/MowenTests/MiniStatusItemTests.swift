// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

final class MiniStatusItemTests: XCTestCase {
    @MainActor
    func testDockReopenTargetsChatEvenWithOnlyAVisibleStatusItem() {
        let app = NSApplication.shared
        let delegate = QuitGuard()
        XCTAssertTrue(delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false))
        var requests = 0
        delegate.installChatOpener { XCTFail("Stale scene action") }
        delegate.installChatOpener { requests += 1 }
        for visible in [true, false] {
            XCTAssertFalse(delegate.applicationShouldHandleReopen(app, hasVisibleWindows: visible))
        }
        XCTAssertEqual(requests, 2)
        XCTAssertNil(delegate.miniStatus.item)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertTrue(delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false))
    }

    @MainActor
    func testMenuBarButtonUsesOneTemplateIconAndDirectAction() throws {
        _ = NSApplication.shared
        let launcher = MiniStatusItem()
        defer { launcher.remove() }
        let mark = try XCTUnwrap(Brand(accent: .clay, dark: false).mark)
        let originalSize = mark.size
        var count = 0
        launcher.install { XCTFail("Stale action") }
        let item = try XCTUnwrap(launcher.item)
        launcher.install { count += 1 }
        XCTAssertTrue(launcher.item === item)
        XCTAssertNil(item.menu)
        let button = try XCTUnwrap(item.button)
        XCTAssertTrue(button.image?.isTemplate == true)
        XCTAssertFalse(button.image === mark)
        XCTAssertEqual(mark.size, originalSize)
        XCTAssertEqual(button.toolTip, tr("打开墨问 Mini 窗口"))
        button.performClick(nil)
        button.performClick(nil)
        XCTAssertEqual(count, 2)
        launcher.remove()
        XCTAssertNil(launcher.item)
    }

    @MainActor
    func testPendingClickOpensMiniOnceAndKeepsCurrentChat() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ChatStore(directory: directory, runtime: directory)
        let previousCheck = QuitGuard.check
        defer {
            QuitGuard.check = previousCheck
            store.shutdown()
            try? FileManager.default.removeItem(at: directory)
        }
        let chat = store.library.selected
        let pending = PendingClick()
        let request = Binding(get: { pending.value }, set: { pending.value = $0 })
        let host = NSHostingView(rootView: ChatWindow(store: store, panel: .constant(nil),
                                                      windowRequest: request, releaseNotice: nil))
        let window = NSWindow(contentRect: CGRect(x: 20, y: 20, width: 980, height: 680),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.contentView = host
        defer { window.orderOut(nil) }
        window.orderFront(nil)

        let standard = window.frame.size
        for mode in [ChatWindowRequest.mini, .mini, .standard, .standard] {
            let expected = mode == .mini ? CGSize(width: 400, height: 540) : standard
            pending.value = mode
            for _ in 0..<100 {
                if pending.value == nil && window.frame.size == expected { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertNil(pending.value)
            XCTAssertEqual(window.frame.size, expected)
            XCTAssertEqual(store.library.selected, chat)
        }
    }
}

@Observable
private final class PendingClick {
    var value: ChatWindowRequest? = .mini
}
