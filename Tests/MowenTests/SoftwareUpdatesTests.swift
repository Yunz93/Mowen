import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

final class SoftwareUpdatesTests: XCTestCase {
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
            let settings = AppearanceSettings(compact: compact, models: {}, pi: {}, updates: {})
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
