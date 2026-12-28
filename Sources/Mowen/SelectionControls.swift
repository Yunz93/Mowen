// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// The same shape is used for native menus and controls that open a detail panel.
struct ChoiceButtonStyle: ButtonStyle {
    var compact = false
    var subtle = false

    func makeBody(configuration: Configuration) -> some View {
        Surface(label: configuration.label, pressed: configuration.isPressed,
                compact: compact, subtle: subtle)
    }

    private struct Surface: View {
        let label: ButtonStyleConfiguration.Label
        let pressed, compact, subtle: Bool
        @Environment(\.inkPalette) private var palette
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: compact ? 7 : 9, style: .continuous)
            let active = hovering && enabled
            label
                .font(.system(size: compact ? 12 : 13, weight: .medium))
                .foregroundStyle(palette.ink)
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, subtle ? 3 : compact ? 8 : 10)
                .frame(minHeight: compact ? 25 : 29)
                .background(pressed ? palette.accent.opacity(0.16) : active ? palette.accent.opacity(0.09)
                            : subtle ? .clear : palette.bubble, in: shape)
                .overlay(shape.strokeBorder(active ? palette.accent.opacity(0.28) : .clear))
                .opacity(enabled ? 1 : 0.48)
                .contentShape(shape)
                .onHover { hovering = $0 }
        }
    }
}

struct ChoiceChevron: View {
    @Environment(\.inkPalette) private var palette
    var body: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(palette.muted).accessibilityHidden(true)
    }
}

struct InkChoice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    var segmented = false
    var compact = false
    var showsMenuTitle = true
    var symbol: String?
    var summary: String?
    let name: (Value) -> String
    @Environment(\.inkPalette) private var palette
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focus: Value?
    @State private var hovering: Value?

    var body: some View {
        if segmented {
            ViewThatFits(in: .horizontal) {
                segments
                menu
            }
        } else {
            menu
        }
    }

    private var current: String {
        summary ?? (options.contains(selection) ? name(selection) : title)
    }

    private var menu: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.self) { option in
                    Text(verbatim: name(option)).tag(option)
                }
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 7) {
                if let symbol { Image(systemName: symbol).foregroundStyle(palette.muted) }
                if segmented && showsMenuTitle { Text(verbatim: title).foregroundStyle(palette.muted) }
                Text(verbatim: current)
                ChoiceChevron()
            }
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(ChoiceButtonStyle(compact: compact))
        .disabled(options.isEmpty)
        .accessibilityLabel(title).accessibilityValue(current)
    }

    private var segments: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let active = selection == option
                let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                Button {
                    if !active { selection = option }
                } label: {
                    Text(verbatim: name(option))
                        .font(.system(size: compact ? 12 : 13, weight: active ? .semibold : .medium))
                        .foregroundStyle(active || hovering == option || contrast == .increased ? palette.ink : palette.muted)
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, compact ? 6 : 9)
                        .frame(maxWidth: .infinity, minHeight: compact ? 22 : 26)
                        .background {
                            if active {
                                shape.fill(palette.selection)
                                    .overlay(shape.strokeBorder(contrast == .increased ? palette.ink : palette.accent.opacity(0.55)))
                                    .shadow(color: .black.opacity(0.10), radius: 1.5, y: 1)
                            } else if hovering == option && enabled {
                                shape.fill(palette.bubble)
                            }
                        }
                        .contentShape(shape)
                }
                .buttonStyle(.plain).focused($focus, equals: option)
                .onHover { inside in
                    if inside { hovering = option } else if hovering == option { hovering = nil }
                }
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3)
        .background(contrast == .increased ? palette.sidebar : palette.bubble,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .opacity(enabled ? 1 : 0.5)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selection)
        .accessibilityElement(children: .contain).accessibilityLabel(title)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
            guard enabled, key.modifiers.intersection([.command, .option, .control, .shift]).isEmpty,
                  let focus, let index = options.firstIndex(of: focus) else {
                return .ignored
            }
            let next = index + (key.key == .leftArrow ? -1 : 1)
            guard options.indices.contains(next) else { return .ignored }
            self.focus = options[next]
            selection = options[next]
            return .handled
        }
    }
}

struct ChoiceMark: View {
    var warning = false
    @Environment(\.inkPalette) private var palette

    var body: some View {
        Image(systemName: "checkmark.circle.fill").font(.system(size: 15, weight: .medium))
            .symbolRenderingMode(.palette)
            .foregroundStyle(palette.canvas, warning ? palette.warning : palette.accent)
            .fixedSize().accessibilityHidden(true)
    }
}
