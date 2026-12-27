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
    static let menuWidth: CGFloat = 22
}

struct MiniWindowHeader<Tools: View>: View {
    let title: String
    @ViewBuilder let tools: () -> Tools
    @Environment(\.inkPalette) private var palette

    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1).truncationMode(.middle)
                .frame(minWidth: 0, maxWidth: .infinity)
                .clipped()
                .allowsHitTesting(false)
                .help(title)
            tools().fixedSize().glassToolbar().foregroundStyle(palette.muted).tint(palette.muted)
        }
        .padding(.leading, 86) // Leave the macOS window controls clear.
        .padding(.trailing, 10)
        .frame(height: 42)
        .background(WindowDragArea())
        .overlay(alignment: .bottom) { InkRule() }
    }
}
