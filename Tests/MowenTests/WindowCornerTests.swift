// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

final class WindowCornerTests: XCTestCase {
    @MainActor
    func testDrawerRestoresOnlyTheOriginalDraftSelection() throws {
        _ = NSApplication.shared
        let desktop = DesktopWindow()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 440, height: 80),
                              styleMask: .titled, backing: .buffered, defer: false)
        desktop.window = window
        let text = "Draft 草稿 keep selection"
        let field = ComposerEditor.Input()
        field.string = text
        field.frame = CGRect(x: 10, y: 10, width: 380, height: 28)
        let range = NSRange(location: 6, length: 2)
        XCTAssertFalse(desktop.restoreComposer(field, text: text, selection: range))
        window.contentView?.addSubview(field)
        XCTAssertFalse(desktop.restoreComposer(field, text: "other", selection: range))
        XCTAssertFalse(desktop.restoreComposer(field, text: text, selection: NSRange(location: 99, length: 1)))
        for _ in 0..<6 {
            window.makeFirstResponder(nil)
            XCTAssertTrue(desktop.restoreComposer(field, text: text, selection: range))
            XCTAssertEqual(try XCTUnwrap(window.firstResponder as? NSTextView).selectedRange(), range)
        }
    }

    @MainActor
    func testInspectorTransitionPreservesWindowAndHonorsReducedMotion() throws {
        _ = NSApplication.shared
        let desktop = DesktopWindow()
        for width in [920, 1120] {
            let rect = CGRect(x: 0, y: 0, width: width, height: 640)
            let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
            window.alphaValue = 0
            window.contentView?.wantsLayer = true
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            desktop.window = window
            let layer = try XCTUnwrap(window.contentView?.layer)
            var open = false
            desktop.transitionInspector(reduceMotion: true) { open.toggle() }
            XCTAssertTrue(open)
            XCTAssertNil(layer.animation(forKey: kCATransition))
            desktop.transitionInspector(reduceMotion: false) { open.toggle() }
            XCTAssertFalse(open)
            XCTAssertEqual((layer.animation(forKey: kCATransition) as? CATransition)?.type, .fade)
            XCTAssertEqual(window.frame.size, rect.size)
        }
    }

    @MainActor
    func testWindowMaterialsRespectTransparencyWithoutResizingControls() {
        _ = NSApplication.shared
        func effects(in view: NSView) -> [NSVisualEffectView] {
            if let effect = view as? NSVisualEffectView { return [effect] }
            return view.subviews.flatMap { effects(in: $0) }
        }
        for scheme in [ColorScheme.light, .dark] {
            for (enabled, reduced) in [(true, false), (false, false), (true, true)] {
                let palette = Palette(scheme, accent: .clay, glass: enabled, reduceTransparency: reduced)
                let visible = enabled && !reduced
                XCTAssertEqual(palette.glass, visible)
                for surface in [WindowBackdrop.Surface.main, .mini, .sheet] {
                    let host = NSHostingView(rootView: WindowBackdrop(surface: surface)
                        .frame(width: 400, height: 300).environment(\.inkPalette, palette))
                    host.frame.size = host.fittingSize
                    host.layoutSubtreeIfNeeded()
                    let layers = effects(in: host)
                    XCTAssertEqual(layers.count, visible ? 1 : 0)
                    for layer in layers {
                        XCTAssertEqual(layer.blendingMode, .behindWindow)
                        XCTAssertEqual(layer.state, .active)
                    }
                }
                let tools = Color.clear.frame(width: 108, height: 27).glassToolbar()
                    .environment(\.inkPalette, palette)
                XCTAssertEqual(NSHostingView(rootView: tools).fittingSize, CGSize(width: 108, height: 27))
            }
        }
    }

    @MainActor
    func testViewportLaysOutContentAtDestinationThroughoutResize() throws {
        _ = NSApplication.shared
        let source = CGRect(x: 10, y: 10, width: 1000, height: 700)
        let window = NSWindow(contentRect: source, styleMask: .borderless, backing: .buffered, defer: true)
        var layout = WindowLayout()
        let target = layout.toggle(from: source, visibleScreens: [source], currentScreen: source)
        let change = WindowTransition(window: window, frame: target, reduceMotion: false)
        XCTAssertFalse(change.animated, "A hidden window should settle immediately")
        for width in [1000.0, 660.0, 400.0] {
            let content = Color.white.windowViewport(change, layout: layout)
                .frame(width: width, height: 620)
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: content).cgImage))
            let leading = bitmap.pixelsWide - Int(target.width)
            XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: leading, y: 0)).alphaComponent, 1)
            XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: leading, y: Int(target.height))).alphaComponent, 0)
            if leading > 0 {
                XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: leading - 1, y: 0)).alphaComponent, 0)
            }
        }
    }

    @MainActor
    func testModeChangesRestoreWindowAndRespectReduceMotion() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let frame = CGRect(x: screen.minX, y: screen.minY, width: 760, height: 560)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .fullSizeContentView, .resizable],
                              backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let desktop = DesktopWindow()
        desktop.window = window
        let original = window.frame
        let backing = window.backgroundColor
        let opaque = window.isOpaque
        var layout = WindowLayout()
        for reduceMotion in [false, true] {
            for mini in [true, false] {
                let target = layout.toggle(from: window.frame, visibleScreens: [screen], currentScreen: screen)
                let change = WindowTransition(window: window, frame: target, reduceMotion: reduceMotion)
                XCTAssertEqual(change.animated, !reduceMotion)
                await withCheckedContinuation { continuation in
                    desktop.apply(layout, change: change, pinned: true) { continuation.resume() }
                }
                XCTAssertEqual(window.frame, target)
                XCTAssertEqual(window.contentMinSize, layout.minimum)
                XCTAssertEqual(window.level, mini ? .floating : .normal)
                XCTAssertEqual(window.backgroundColor, backing)
                XCTAssertEqual(window.isOpaque, opaque)
                XCTAssertTrue(window.titlebarAppearsTransparent)
            }
            XCTAssertEqual(window.frame, original)
        }
    }

    @MainActor
    func testTransparentSheetContentHasCanvasBehindAllFourCorners() throws {
        for scheme in [ColorScheme.light, .dark] {
            let palette = Palette(scheme, accent: .clay, glass: true, reduceTransparency: true)
            let view = Color.clear.frame(width: 326, height: 163)
                .sheetSurface()
                .environment(\.inkPalette, palette)
            let pixels = NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: view).cgImage))
            let right = pixels.pixelsWide - 1, bottom = pixels.pixelsHigh - 1
            let center = try XCTUnwrap(pixels.colorAt(x: right / 2, y: bottom / 2))
            XCTAssertEqual(center.alphaComponent, 1)
            for (x, y) in [(0, 0), (0, bottom), (right, 0), (right, bottom)] {
                XCTAssertEqual(pixels.colorAt(x: x, y: y), center)
            }
        }
    }

    @MainActor
    func testWindowSurfacesFillNativeMasksWithoutAnExtraRim() throws {
        for surface in [WindowBackdrop.Surface.main, .mini, .sheet] {
            try checkCorners(of: surface)
        }
    }

    @MainActor
    private func checkCorners(of surface: WindowBackdrop.Surface) throws {
        // Before AppKit clips the window, SwiftUI must fill each corner uniformly.
        for scheme in [ColorScheme.light, .dark] {
            for glass in [true, false] {
                let view = Color.black.frame(width: 350, height: 390)
                    .windowSurface(surface)
                    .environment(\.inkPalette, Palette(scheme, accent: .clay, glass: glass))
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let pixels = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                let right = pixels.pixelsWide - 1, bottom = pixels.pixelsHigh - 1
                for i in 0..<48 {
                    for (x, y) in [(i, i), (right - i, i), (i, bottom - i), (right - i, bottom - i)] {
                        let color = try XCTUnwrap(pixels.colorAt(x: x, y: y))
                        XCTAssertEqual(color.alphaComponent, 1)
                        XCTAssertEqual(color.redComponent, 0, accuracy: 0.01)
                    }
                }
            }
        }
    }
}

extension WindowCornerTests {
    @MainActor
    func testMiniTitleLeavesRoomForToolbarAndQueueBadge() async throws {
        let minimum = WindowLayout.miniMinimum.width
        let palette = Palette(.light, accent: .clay, glass: false)
        let long = String(repeating: "杭州旅行计划 Hangzhou ", count: 4)
        let cases: [(CGFloat, CGFloat, String)] = [
            (minimum, 0, long), (minimum, 48, long), (minimum, 56, long),
            (minimum, 0, "灵感收集"), (400, 0, "灵感收集"), (520, 56, "灵感收集")
        ]
        for (width, badge, name) in cases {
            var clicked = false
            let header = MiniWindowHeader(title: name) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: badge, height: 26)
                    IconControl(symbol: "magnifyingglass", title: "搜索", size: 27) { clicked = true }
                    Color.clear.frame(width: 84, height: 27)
                }
            }
            .frame(width: width).environment(\.inkPalette, palette)
            .foregroundStyle(.black).background(.white)
            let host = NSHostingView(rootView: header)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            window.alphaValue = 0
            window.orderFront(nil)
            defer { window.orderOut(nil); window.contentView = nil }
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.size, CGSize(width: width, height: 42))
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / width
            let toolbarX = width - 10 - 111 - badge
            // The title must be visible and stop before the glass plate's four-point overhang.
            let ink = (0..<bitmap.pixelsWide).filter { x in
                (Int(8 * scale)..<Int(34 * scale)).contains { y in
                    (bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)?.redComponent ?? 1) < 0.5
                }
            }
            let title = ink.filter { CGFloat($0) / scale < width - 121 }
            XCTAssertGreaterThanOrEqual(CGFloat(try XCTUnwrap(title.first)) / scale, 85)
            XCTAssertLessThan(CGFloat(try XCTUnwrap(title.last)) / scale, toolbarX - 8)
            if name != long {
                let span = try XCTUnwrap(title.first) + XCTUnwrap(title.last) + 1
                XCTAssertEqual(CGFloat(span) / (2 * scale), width / 2, accuracy: 1)
            }

            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: width - 108, y: 21),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            XCTAssertTrue(clicked)
        }
    }
}
