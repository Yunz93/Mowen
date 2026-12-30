// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

enum ChatLayout {
    static let column: CGFloat = 720
    static let gutter: CGFloat = 24
    static let panelWidth: CGFloat = 480
    static let compactWidth: CGFloat = 326
}

enum MiniLayout {
    static let inset: CGFloat = 18
    static let inputInset: CGFloat = 12
    static let menuSize: CGFloat = 26
}

private struct MiniHeaderLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? WindowLayout.miniMinimum.width, height: 42)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let title = subviews[0], tools = subviews[1]
        let right = bounds.maxX - 10
        tools.place(at: CGPoint(x: right, y: bounds.midY), anchor: .trailing, proposal: .unspecified)

        // Center on the window, shifting only when the toolbar would cover the title.
        let limit = right - tools.sizeThatFits(.unspecified).width - 12
        let available = max(0, limit - bounds.minX - 86) // macOS window controls
        let width = min(available, ceil(title.sizeThatFits(.unspecified).width))
        let center = min(bounds.midX, limit - width / 2)
        title.place(at: CGPoint(x: center, y: bounds.midY), anchor: .center,
                    proposal: ProposedViewSize(width: width, height: bounds.height))
    }
}

struct MiniWindowHeader<Tools: View>: View {
    let title: String
    @ViewBuilder let tools: () -> Tools
    @Environment(\.inkPalette) private var palette

    var body: some View {
        MiniHeaderLayout {
            Text(verbatim: title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1).truncationMode(.middle)
                .frame(minWidth: 0, maxWidth: .infinity)
                .clipped()
                .allowsHitTesting(false)
                .help(title)
            tools().fixedSize().glassToolbar().foregroundStyle(palette.muted).tint(palette.muted)
        }
        .background(WindowDragArea())
        .overlay(alignment: .bottom) { InkRule() }
    }
}
