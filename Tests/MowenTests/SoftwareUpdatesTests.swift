// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

final class SoftwareUpdatesTests: XCTestCase {
    func testNoticeIsRememberedOnlyAfterDisplayAndPerAppVersion() throws {
        let domain = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let first = ReleaseNotice(version: try XCTUnwrap(ReleaseVersion("1.3.0")))
        let next = ReleaseNotice(version: try XCTUnwrap(ReleaseVersion("1.3.1")))
        XCTAssertFalse(first.shouldPresent(ready: false, defaults: defaults))
        XCTAssertTrue(first.shouldPresent(ready: true, defaults: defaults))
        XCTAssertTrue(first.shouldPresent(ready: true, defaults: defaults))
        first.markPresented(defaults: defaults)
        XCTAssertFalse(first.shouldPresent(ready: true, defaults: defaults))
        XCTAssertTrue(next.shouldPresent(ready: true, defaults: defaults))
        next.markPresented(defaults: defaults)
        XCTAssertFalse(first.shouldPresent(ready: true, defaults: defaults))
    }

    @MainActor
    func testUpdateProgressDoesNotRegressDuringInstallationOrRetry() {
        let first = UpdateActivity(name: "Pi 1.11.0")
        first.receive(DownloadProgress(received: 100))
        XCTAssertNil(first.bytes.fraction)
        first.receive(DownloadProgress(received: 200, total: 400))
        first.receive(DownloadProgress(received: 100, total: 400))
        XCTAssertEqual(first.bytes.fraction, 0.5)
        first.phase = .checksum
        first.receive(DownloadProgress(received: 400, total: 400))
        XCTAssertEqual(first.bytes.received, 200)
        let retry = UpdateActivity(name: first.name)
        XCTAssertEqual(retry.bytes.received, 0)
        XCTAssertNil(retry.phase)
    }

    @MainActor
    func testNotesAndProgressFitMiniAndStandardWindows() throws {
        let notice = ReleaseNotice(version: try XCTUnwrap(ReleaseVersion("1.3.1")))
        for compact in [true, false] {
            let width: CGFloat = compact ? 326 : 480
            let notes = NSHostingView(rootView: WhatsNew(notice: notice, compact: compact, close: {}))
            XCTAssertEqual(notes.fittingSize.width, width, accuracy: 1)
            XCTAssertLessThanOrEqual(notes.fittingSize.height, compact ? 392 : 510)
            let activity = UpdateActivity(name: "Mowen 1.12.34")
            activity.receive(DownloadProgress(received: 100_000_000, total: 200_000_000))
            for phase in [nil, .checksum, .unpacking, .signature, .engineProbe, .installing] as [InstallPhase?] {
                activity.phase = phase
                let view = UpdateProgressView(activity: activity, cancel: {})
                    .frame(width: width - 2 * InkLayout.panelInset(compact))
                let host = NSHostingView(rootView: view)
                XCTAssertLessThan(host.fittingSize.height, 105)
            }
        }
    }

    @MainActor
    func testUpdatePanelsFitBothSizes() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ChatStore(directory: folder)
        defer { store.shutdown() }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        let version = try XCTUnwrap(info?["CFBundleShortVersionString"] as? String)
        for compact in [false, true] {
            let width: CGFloat = compact ? 326 : 480
            let settings = AppearanceSettings(compact: compact, reduceTransparency: false, models: {}, pi: {}, updates: {})
            let size = NSHostingView(rootView: settings).fittingSize
            XCTAssertEqual(size.width, width, accuracy: 1)
            XCTAssertLessThanOrEqual(size.height, compact ? 418 : 570)
            let scheme: ColorScheme = compact ? .dark : .light
            let palette = Palette(scheme, accent: .clay, glass: false)
            let panel = SoftwareUpdates(store: store, compact: compact, close: {}, appVersion: version)
                .environment(\.colorScheme, scheme)
                .environment(\.inkPalette, palette)
                .foregroundStyle(palette.ink)
            let host = NSHostingView(rootView: panel)
            XCTAssertEqual(host.fittingSize.width, width, accuracy: 1)
            if let path = ProcessInfo.processInfo.environment["MOWEN_UPDATES_PREVIEW"] {
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = host
                defer { window.contentView = nil }
                try await Task.sleep(for: .seconds(4))
                window.setContentSize(host.fittingSize)
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("updates-\(compact).png"))
            }
        }
    }
}
