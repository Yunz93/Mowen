// SPDX-License-Identifier: MPL-2.0
import AppKit
import ChatCore

/// Lives with the app, including while the chat window is closed.
@MainActor
final class MiniStatusItem: NSObject {
    private(set) var item: NSStatusItem?
    private var open: (() -> Void)?

    func install(open: @escaping () -> Void) {
        self.open = open
        if item == nil {
            let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item = status
            let mark = Brand(accent: .clay, dark: false).mark
            // Do not tint or resize the shared image used by the chat window.
            let icon = mark?.copy() as? NSImage ?? NSImage(systemSymbolName: "bubble.left", accessibilityDescription: nil)
            icon?.size = NSSize(width: 20, height: 20)
            icon?.isTemplate = true
            status.button?.image = icon
            status.button?.target = self
            status.button?.action = #selector(showMini)
        }
        let label = tr("打开墨问 Mini 窗口")
        item?.button?.toolTip = label
        item?.button?.setAccessibilityLabel(label)
    }

    @objc private func showMini() {
        NSApp.unhide(nil)
        NSApp.activate()
        open?()
    }

    func remove() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        open = nil
    }
}
