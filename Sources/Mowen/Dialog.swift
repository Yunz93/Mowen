// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct DialogButtonStyle: ButtonStyle {
    enum Kind { case cancel, primary, destructive }
    let kind: Kind
    @Environment(\.inkPalette) private var palette
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let background = kind == .cancel ? palette.paper : kind == .destructive ? Color(red: 0.76, green: 0.19, blue: 0.18) : palette.fill
        configuration.label
            .font(.system(size: 13, weight: kind == .cancel ? .regular : .semibold))
            .foregroundStyle(kind == .cancel ? palette.ink : .white)
            .padding(.horizontal, 16).frame(minWidth: 72, minHeight: 33)
            .background(background, in: shape)
            .overlay(shape.strokeBorder(kind == .cancel ? palette.rule : .clear))
            .contentShape(shape)
            .opacity(!enabled ? 0.44 : configuration.isPressed ? 0.76 : 1)
    }
}

struct DialogHeading: View {
    let title: String
    let symbol: String
    let compact: Bool
    var destructive = false
    @Environment(\.inkPalette) private var palette

    var body: some View {
        let tone = destructive ? Color.red : palette.accent
        HStack(spacing: compact ? 8 : 11) {
            Image(systemName: symbol).font(.system(size: compact ? 14 : 17, weight: .medium))
                .foregroundStyle(tone).frame(width: compact ? 26 : 34, height: compact ? 26 : 34)
                .background(tone.opacity(0.1), in: RoundedRectangle(cornerRadius: compact ? 8 : 10))
                .accessibilityHidden(true)
            Text(title).font(.inkTitle(compact ? 16 : 18)).accessibilityAddTraits(.isHeader)
        }
    }
}

struct ActionDialog<Content: View>: View {
    let title: String
    let symbol: String
    let confirm: String
    var destructive = false
    var enabled = true
    var compact = false
    var defaultAction = false
    var notice = false
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inkPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 14 : 18) {
            DialogHeading(title: title, symbol: symbol, compact: compact, destructive: destructive)
            ViewThatFits(in: .vertical) {
                details.fixedSize(horizontal: false, vertical: true)
                ScrollView { details }.frame(height: compact ? 164 : 284)
            }.frame(maxHeight: compact ? 164 : 284, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Spacer()
                if !notice {
                    Button(tr("取消")) { dismiss() }.buttonStyle(DialogButtonStyle(kind: .cancel))
                        .keyboardShortcut(.cancelAction)
                }
                if destructive {
                    Button(confirm, role: .destructive, action: action)
                        .buttonStyle(DialogButtonStyle(kind: .destructive)).disabled(!enabled)
                } else {
                    Button(confirm, action: action)
                        .buttonStyle(DialogButtonStyle(kind: .primary)).disabled(!enabled)
                        .keyboardShortcut(notice ? .cancelAction : defaultAction ? .defaultAction : nil)
                }
            }
        }
        .foregroundStyle(palette.ink)
        .padding(compact ? 16 : 22)
        .frame(width: compact ? ChatLayout.compactWidth : 454)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.system(size: 13)).lineSpacing(3)
    }
}

struct DialogDetail: View {
    let text: String
    @Environment(\.inkPalette) private var palette

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text).font(.inkCode(12)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10).background(palette.bubble, in: RoundedRectangle(cornerRadius: 8))
    }
}

extension View {
    func inkConfirmation(_ title: String, isPresented: Binding<Bool>, symbol: String, confirm: String,
                         destructive: Bool = false, compact: Bool = false, detail: String? = nil,
                         message: String, action: @escaping () -> Void) -> some View {
        inkSheet(isPresented: isPresented) {
            ActionDialog(title: title, symbol: symbol, confirm: confirm,
                         destructive: destructive, compact: compact, action: {
                isPresented.wrappedValue = false
                action()
            }) {
                if let detail { DialogDetail(detail) }
                Text(message)
            }
        }
    }
}

enum WindowCorners {
    static let mini: CGFloat = 22
    static let sheet: CGFloat = 20
    static let popover: CGFloat = 14
}

// A sheet can keep an AppKit window fill even with a clear presentation background.
private struct SheetBacking: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // AppKit attaches the parent after creating the sheet's content view.
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window, window.sheetParent != nil else { return }
                window.isOpaque = false
                window.backgroundColor = .clear
                window.invalidateShadow()
            }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ nsView: Anchor, context: Context) {}
}

private struct WindowRim: View {
    @Environment(\.inkPalette) private var palette
    let radius: CGFloat

    var body: some View {
        if palette.glass {
            GlassRim(radius: radius)
        } else {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
        }
    }
}

extension View {
    func inkOutline(_ radius: CGFloat) -> some View {
        let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return clipShape(outline)
            .overlay {
                if radius > 0 {
                    WindowRim(radius: radius).allowsHitTesting(false)
                }
            }
            .contentShape(outline)
    }

    private func sheetOutline() -> some View {
        background { WindowBackdrop(surface: .sheet) }
            .inkOutline(WindowCorners.sheet)
            .background(SheetBacking().frame(width: 0, height: 0))
            .presentationBackground(.clear)
            .presentationCornerRadius(WindowCorners.sheet)
    }

    func inkSheet<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                 @ViewBuilder content: @escaping () -> Content) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) { content().sheetOutline() }
    }

    func inkSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
                                                     @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        sheet(item: item, onDismiss: onDismiss) { content($0).sheetOutline() }
    }
}
