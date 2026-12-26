import SwiftUI
import AppKit
import ChatCore

/// Keep a weak reference to this scene's window, even when a sheet has key focus.
@MainActor
final class DesktopWindow {
    weak var window: NSWindow?
    private var resize: Task<Void, Never>?
    private var standardBacking: (color: NSColor, opaque: Bool, transparentTitle: Bool)?

    // SwiftUI clips the contents, but the window behind them must also be clear.
    func setMiniBacking(_ mini: Bool) {
        guard let window else { return }
        if mini {
            guard standardBacking == nil else { return }
            standardBacking = (window.backgroundColor, window.isOpaque, window.titlebarAppearsTransparent)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.titlebarAppearsTransparent = true
        } else if let saved = standardBacking {
            window.backgroundColor = saved.color
            window.isOpaque = saved.opaque
            window.titlebarAppearsTransparent = saved.transparentTitle
            standardBacking = nil
        }
    }

    func apply(_ layout: WindowLayout, frame: CGRect, pinned: Bool, afterResize: @escaping () -> Void) {
        resize?.cancel()
        setMiniBacking(layout.isMini)
        window?.level = layout.isMini && pinned ? .floating : .normal
        // Let SwiftUI replace the split view and its minimum size before shrinking.
        resize = Task { @MainActor [weak window] in
            await Task.yield()
            guard !Task.isCancelled, let window, !window.styleMask.contains(.fullScreen) else { return }
            window.contentMinSize = layout.minimum
            window.setFrame(frame, display: true)
            window.contentView?.layoutSubtreeIfNeeded()
            window.invalidateShadow()
            afterResize()
        }
    }
}

struct WindowAnchor: NSViewRepresentable {
    let desktop: DesktopWindow

    final class Anchor: NSView {
        weak var desktop: DesktopWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { desktop?.window = window }
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.desktop = desktop
        return anchor
    }

    func updateNSView(_ nsView: Anchor, context: Context) {
        if let window = nsView.window { desktop.window = window }
    }
}

struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil) }
            else { window?.performDrag(with: event) }
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}
