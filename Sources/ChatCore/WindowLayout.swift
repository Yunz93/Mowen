// SPDX-License-Identifier: MPL-2.0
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

    package static let miniMinimum = CGSize(width: 350, height: 390)

    package var minimum: CGSize {
        isMini ? Self.miniMinimum : CGSize(width: 740, height: 520)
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

package enum InspectorLayout: Equatable {
    case hidden
    case beside(CGFloat)
    case drawer(CGFloat)

    package init(width: CGFloat, open: Bool, mini: Bool, preferredWidth: CGFloat? = nil,
                 historyVisible: Bool = true) {
        guard open, !mini else { self = .hidden; return }
        if width >= 1100 {
            // Reserve 224 points for history and 496 for the conversation.
            let automatic = min(520, max(360, (width * 0.32).rounded()))
            let requested = preferredWidth.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? automatic
            self = .beside(min(720, width - 496 - (historyVisible ? 224 : 0), max(340, requested.rounded())))
        } else {
            self = .drawer(min(420, max(0, width - 24)))
        }
    }

    package var width: CGFloat {
        switch self {
        case .hidden: return 0
        case .beside(let width), .drawer(let width): return width
        }
    }

    package var overlaysChat: Bool {
        if case .drawer = self { return true }
        return false
    }
}
