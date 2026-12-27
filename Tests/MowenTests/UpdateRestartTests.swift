// SPDX-License-Identifier: MPL-2.0
import AppKit
import XCTest
@testable import Mowen

final class UpdateRestartTests: XCTestCase {
    @MainActor
    func testOnlyRelaunchAfterSheetDismissalAndApproval() {
        var launches = 0
        let update = UpdateRestart { launches += 1 }
        XCTAssertFalse(update.request())
        update.installed()
        XCTAssertTrue(update.request())
        XCTAssertFalse(update.request())
        XCTAssertTrue(update.requested)
        XCTAssertEqual(launches, 0)
        update.afterDismissal(busy: false) {
            XCTAssertEqual(update.resolve(.terminateNow), .terminateNow)
        }
        update.afterDismissal(busy: false) { XCTFail("duplicate termination") }
        XCTAssertEqual(launches, 1)
        XCTAssertFalse(update.required)
    }

    @MainActor
    func testCancelAndOrdinaryQuitNeverRelaunch() {
        var launches = 0
        let update = UpdateRestart { launches += 1 }
        update.installed()
        for deferred in [false, true] {
            XCTAssertTrue(update.request())
            update.afterDismissal(busy: false) {
                if deferred { XCTAssertEqual(update.resolve(.terminateLater), .terminateLater) }
                XCTAssertEqual(update.resolve(.terminateCancel), .terminateCancel)
            }
            XCTAssertTrue(update.required)
            XCTAssertFalse(update.requested)
            XCTAssertEqual(update.resolve(.terminateNow), .terminateNow)
            XCTAssertEqual(launches, 0)
        }
        XCTAssertTrue(update.request())
        update.afterDismissal(busy: false) {
            XCTAssertEqual(update.resolve(.terminateLater), .terminateLater)
        }
        XCTAssertEqual(launches, 0)
        XCTAssertEqual(update.resolve(.terminateNow), .terminateNow)
        XCTAssertEqual(launches, 1)
    }

    @MainActor
    func testBusyIgnoredTerminationAndHelperFailureAreRetryable() {
        let update = UpdateRestart { throw CocoaError(.executableNotLoadable) }
        update.installed()
        XCTAssertTrue(update.request())
        update.afterDismissal(busy: true) { XCTFail("busy") }
        XCTAssertTrue(update.request())
        update.afterDismissal(busy: false) {}
        XCTAssertNotNil(update.error)
        XCTAssertTrue(update.request())
        XCTAssertNil(update.error)
        update.afterDismissal(busy: false) {
            XCTAssertEqual(update.resolve(.terminateNow), .terminateCancel)
        }
        XCTAssertNotNil(update.error)
        XCTAssertTrue(update.request())
    }

    func testHelperUsesLiteralAppPathAndStableWorkingDirectory() {
        let app = URL(fileURLWithPath: "/Applications/墨问 '$(other)'.app")
        let process = UpdateRestart.helper(app: app)
        XCTAssertEqual(process.arguments?.last, app.path)
        XCTAssertEqual(process.currentDirectoryURL?.path, "/")
    }
}
