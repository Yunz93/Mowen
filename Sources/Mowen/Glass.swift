// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Sample the desktop once per window. Keep the transcript on a denser layer.
struct WindowBackdrop: View {
    enum Surface { case main, mini, sheet }
    let surface: Surface
    @Environment(\.inkPalette) private var palette

    var body: some View {
        if palette.glass {
            ZStack {
                DesktopMaterial()
                palette.canvas.opacity(surface == .main ? 0.12 : 0.36)
                LinearGradient(stops: [
                    .init(color: palette.accent.opacity(palette.dark ? 0.17 : 0.14), location: 0),
                    .init(color: .clear, location: 0.48),
                    .init(color: palette.accent.opacity(palette.dark ? 0.09 : 0.045), location: 1)
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
                LinearGradient(colors: [.white.opacity(palette.dark ? 0.045 : 0.32), .clear],
                               startPoint: .top, endPoint: .center)
            }
            .allowsHitTesting(false)
        } else {
            surface == .main ? palette.sidebar : palette.canvas
        }
    }
}

/// A directional highlight that follows the continuous corners of the actual surface.
struct GlassRim: View {
    let radius: CGFloat
    @Environment(\.inkPalette) private var palette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let highlight = Color.white.opacity(palette.dark ? 0.34 : 0.97)
        let shade = palette.ink.opacity(palette.dark ? 0.045 : 0.12)
        shape.strokeBorder(
            LinearGradient(colors: [highlight, shade, .white.opacity(palette.dark ? 0.1 : 0.58), shade, highlight],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            lineWidth: 1
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Only the backing changes when transparency is toggled, so the editor and
/// toolbar keep their identities, hit regions, shortcuts and selection.
struct GlassPlate: View {
    let radius: CGFloat
    var raised = false
    @Environment(\.inkPalette) private var palette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        material(shape)
            .overlay {
                shape.fill(LinearGradient(colors: [
                    .white.opacity(palette.dark ? 0.15 : 0.66),
                    Color.white.opacity(palette.dark ? 0.025 : 0.23),
                    palette.accent.opacity(palette.dark ? 0.105 : 0.065)
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [
                    .white.opacity(palette.dark ? 0.14 : 0.62), .clear, .black.opacity(palette.dark ? 0.09 : 0.045)
                ], startPoint: .top, endPoint: .bottom), lineWidth: 2)
            }
            .overlay(GlassRim(radius: radius))
            .shadow(color: .black.opacity(palette.dark ? 0.20 : 0.09),
                    radius: raised ? 13 : 5, y: raised ? 5 : 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func material(_ shape: RoundedRectangle) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            shape.fill(.thinMaterial)
        }
        #else
        shape.fill(.thinMaterial)
        #endif
    }
}

extension View {
    // AppKit masks the window, sheet or popover. Fill its entire bounds so a
    // second curve can't expose the system backing around the corners.
    func windowSurface(_ surface: WindowBackdrop.Surface) -> some View {
        background { WindowBackdrop(surface: surface) }
            .clipped()
            .contentShape(Rectangle())
    }

    func glassToolbar() -> some View {
        modifier(GlassToolbar())
    }
}

private struct GlassToolbar: ViewModifier {
    @Environment(\.inkPalette) private var palette
    func body(content: Content) -> some View {
        content.background {
            if palette.glass {
                GlassPlate(radius: 20)
                    .padding(.vertical, -2).padding(.horizontal, -4)
            }
        }
    }
}
