// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import AppKit
import ChatCore

/// Keep the conversation at its final width while AppKit moves the window edges.
struct WindowTransition {
    static let duration = 0.24
    let frame: CGRect
    let animated: Bool

    @MainActor
    init(window: NSWindow, frame: CGRect, reduceMotion: Bool) {
        self.frame = frame
        animated = !reduceMotion && window.isVisible && !window.isMiniaturized && !window.inLiveResize
            && window.frame != frame && window.screen?.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) == true
    }
}

extension View {
    func windowViewport(_ change: WindowTransition?, layout: WindowLayout) -> some View {
        let minimum = change == nil ? layout.minimum : WindowLayout.miniMinimum
        return frame(width: change?.frame.width, height: change?.frame.height)
            .frame(minWidth: minimum.width, maxWidth: .infinity,
                   minHeight: minimum.height, maxHeight: .infinity, alignment: .topTrailing)
    }
}

/// Keep a weak reference to this scene's window, even when a sheet has key focus.
@MainActor
@Observable
final class DesktopWindow {
    weak var window: NSWindow?
    weak var drawerComposer: NSTextField?

    // AppKit selects all on focus. Restore the range on the attached editor
    // in the same turn, before the next keystroke can replace the draft.
    func restoreComposer(_ field: NSTextField, text: String, selection: NSRange) -> Bool {
        guard let window, field.window === window, field.isEnabled, field.stringValue == text,
              selection.location <= text.utf16.count, selection.length <= text.utf16.count - selection.location,
              window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView,
              !editor.hasMarkedText(), editor.string == text else { return false }
        editor.setSelectedRange(selection)
        return true
    }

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

    func transitionInspector(reduceMotion: Bool, change: () -> Void) {
        if !reduceMotion { crossfade(duration: 0.15) }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    // Composite the old and new layers without reflowing text on each frame.
    private func crossfade(duration: TimeInterval) {
        guard let window, window.isVisible, !window.isMiniaturized, !window.inLiveResize else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        window.contentView?.layer?.add(fade, forKey: kCATransition)
    }

    func apply(_ layout: WindowLayout, change: WindowTransition, pinned: Bool, afterResize: @escaping () -> Void) {
        if change.animated { crossfade(duration: WindowTransition.duration * 0.65) }
        setMiniBacking(layout.isMini)
        window?.level = layout.isMini && pinned ? .floating : .normal
        // Let SwiftUI install the fixed viewport before the first resize notification.
        DispatchQueue.main.async { [weak window] in
            guard let window, !window.styleMask.contains(.fullScreen) else { afterResize(); return }
            window.contentMinSize = WindowLayout.miniMinimum
            let finish = { @MainActor in
                window.contentMinSize = layout.minimum
                window.contentView?.layoutSubtreeIfNeeded()
                window.invalidateShadow()
                afterResize()
            }
            guard change.animated else {
                window.setFrame(change.frame, display: true)
                finish()
                return
            }
            WindowResize(window: window, target: change.frame, completion: finish).start()
        }
    }
}

/// Start the clock on the first display tick. A busy SwiftUI layout pass before
/// that tick must not consume part of the animation or skip the opening frames.
@MainActor
private final class WindowResize {
    private let window: NSWindow
    private let origin: CGRect
    private let target: CGRect
    private let completion: () -> Void
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval?
    private var elapsed: CFTimeInterval = 0

    init(window: NSWindow, target: CGRect, completion: @escaping () -> Void) {
        self.window = window
        origin = window.frame
        self.target = target
        self.completion = completion
    }

    func start() {
        let display = window.displayLink(target: self, selector: #selector(step))
        link = display
        display.add(to: .main, forMode: .common)
        // A window moved off all displays stops receiving display ticks.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in self?.finish() }
    }

    @objc private func step(_ display: CADisplayLink) {
        guard window.isVisible, !window.inLiveResize, !window.styleMask.contains(.fullScreen) else {
            finish()
            return
        }
        let now = CACurrentMediaTime()
        if let lastTick { elapsed += min(now - lastTick, 1.0 / 30) }
        lastTick = now
        let t = elapsed / WindowTransition.duration
        guard t < 1 else { finish(); return }
        let eased = t * t * (3 - 2 * t)
        func edge(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            ((a + (b - a) * eased) * window.backingScaleFactor).rounded() / window.backingScaleFactor
        }
        // Round edges, not origin and size separately, to keep shared edges still.
        let x = edge(origin.minX, target.minX), y = edge(origin.minY, target.minY)
        let frame = CGRect(x: x, y: y, width: edge(origin.maxX, target.maxX) - x,
                           height: edge(origin.maxY, target.maxY) - y)
        if frame != window.frame { window.setFrame(frame, display: true) }
    }

    private func finish() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        if !window.styleMask.contains(.fullScreen), !window.inLiveResize {
            window.setFrame(target, display: true)
        }
        completion()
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
