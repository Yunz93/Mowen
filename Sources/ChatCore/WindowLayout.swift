import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// AppKit uses screen coordinates with the origin at the lower left.
package struct WindowLayout {
    package private(set) var isMini = false
    private var standardFrame: CGRect?
    private var miniFrame: CGRect?

    package init() {}

    package var minimum: CGSize {
        isMini ? CGSize(width: 350, height: 390) : CGSize(width: 740, height: 520)
    }

    package mutating func toggle(from current: CGRect, visibleScreens: [CGRect], currentScreen: CGRect) -> CGRect {
        if isMini { miniFrame = current } else { standardFrame = current }
        isMini.toggle()
        let saved = isMini ? miniFrame : standardFrame
        let proposed = saved ?? CGRect(x: current.maxX - 400, y: current.maxY - 540, width: 400, height: 540)
        let screen = visibleScreens.first { $0.contains(CGPoint(x: proposed.midX, y: proposed.midY)) } ?? currentScreen
        let width = min(screen.width, max(minimum.width, proposed.width))
        let height = min(screen.height, max(minimum.height, proposed.height))
        let x = max(screen.minX, min(proposed.minX, screen.maxX - width))
        let y = max(screen.minY, min(proposed.minY, screen.maxY - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
