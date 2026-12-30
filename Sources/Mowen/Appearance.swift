// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import AppKit
import ChatCore

extension InkAccent {
    func color(dark: Bool) -> Color {
        switch self {
        case .clay: return Color(rgb: dark ? 0xff9966 : 0xb94718)
        case .ocean: return Color(rgb: dark ? 0x90c3e8 : 0x35668d)
        case .pine: return Color(rgb: dark ? 0x90cdb1 : 0x346c59)
        case .violet: return Color(rgb: dark ? 0xc8abdf : 0x73568c)
        }
    }
}

enum Theme: String, CaseIterable {
    case system = "跟随系统", light = "浅色", dark = "深色"

    var scheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

private extension Color {
    init(rgb: Int) {
        self.init(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}

struct Palette: Equatable {
    let canvas, sidebar, paper, ink, muted, rule, accent, fill, bubble, warning, selection: Color
    let glass: Bool
    let dark: Bool
    let brand: Brand

    init(_ scheme: ColorScheme, accent tone: InkAccent, glass: Bool, reduceTransparency: Bool = false) {
        let dark = scheme == .dark
        self.dark = dark
        brand = Brand(accent: tone, dark: dark)
        self.glass = glass && !reduceTransparency
        canvas = Color(rgb: dark ? 0x1c1d20 : 0xfcfcfd)
        sidebar = Color(rgb: dark ? 0x17181b : 0xf2f3f5)
        paper = Color(rgb: dark ? 0x26272b : 0xffffff)
        ink = Color(rgb: dark ? 0xeeeff2 : 0x202125)
        if self.glass {
            muted = Color(rgb: dark ? 0xc3c6cf : 0x535660)
        } else {
            muted = Color(rgb: dark ? 0xadafb8 : 0x656872)
        }
        rule = Color(rgb: dark ? 0x37383e : 0xe5e6e9)
        warning = Color(rgb: dark ? 0xffb176 : 0x8e3e0c)
        selection = dark ? Color(rgb: 0x42444c) : paper
        accent = tone.color(dark: dark)
        fill = tone.color(dark: false)
        bubble = ink.opacity(dark ? 0.08 : 0.045)
    }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette(.light, accent: .clay, glass: false)
}

extension EnvironmentValues {
    var inkPalette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

extension Font {
    static func inkCode(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }
    static func inkTitle(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .default) }
}

@MainActor
extension Brand {
    private static let images = NSCache<NSURL, NSImage>()

    private static func load(_ url: URL?) -> NSImage? {
        guard let url else { return nil }
        if let cached = images.object(forKey: url as NSURL) { return cached }
        guard let image = NSImage(contentsOf: url) else { return nil }
        images.setObject(image, forKey: url as NSURL)
        return image
    }

    var mark: NSImage? { Self.load(markURL) }
    var icon: NSImage? { Self.load(iconURL) }
}

@MainActor
struct InkMark: View {
    let size: CGFloat
    @Environment(\.inkPalette) private var palette

    var body: some View {
        Group {
            if let mark = palette.brand.mark {
                Image(nsImage: mark).resizable().interpolation(.high)
            } else {
                Image(systemName: "bubble.left").resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct FloatingSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.inkPalette) private var palette

    func body(content: Content) -> some View {
        content.background {
            if palette.glass {
                GlassPlate(radius: radius)
            } else {
                let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                shape.fill(palette.paper).overlay(shape.strokeBorder(palette.rule))
            }
        }
    }
}

extension View {
    func floatingSurface(_ radius: CGFloat) -> some View { modifier(FloatingSurface(radius: radius)) }
}

// The system provides the live, blurred backdrop behind each window.
struct DesktopMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let effect = NSVisualEffectView()
        effect.blendingMode = .behindWindow
        effect.material = .sidebar
        effect.state = .active
        return effect
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

enum InkLayout {
    static let inset: CGFloat = 16
    static let rowRadius: CGFloat = 8
    static let panelRadius: CGFloat = 12
    static let toolHeight: CGFloat = 44
    static func panelInset(_ compact: Bool) -> CGFloat { compact ? 14 : 22 }
    static func panelControlWidth(_ compact: Bool) -> CGFloat { compact ? 154 : 238 }
}

private struct InkSurface: ViewModifier {
    @Environment(\.inkPalette) private var palette
    let radius: CGFloat
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background(palette.paper.opacity(palette.glass ? 0.64 : 1), in: shape)
            .overlay {
                if palette.glass {
                    GlassRim(radius: radius)
                } else {
                    shape.strokeBorder(palette.rule).allowsHitTesting(false)
                }
            }
    }
}

private struct InkRow: ViewModifier {
    @Environment(\.inkPalette) private var palette
    let selected: Bool
    let hovered: Bool
    func body(content: Content) -> some View {
        let color = selected ? palette.accent.opacity(palette.dark ? 0.16 : 0.09)
            : palette.ink.opacity(hovered ? 0.06 : 0)
        content.background(color, in: RoundedRectangle(cornerRadius: InkLayout.rowRadius, style: .continuous))
    }
}

/// Align the first baseline with the arrow, including for multi-line labels.
struct InkDisclosureStyle: DisclosureGroupStyle {
    @Environment(\.inkPalette) private var palette
    private let arrowWidth: CGFloat = 12
    private let gap: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { configuration.isExpanded.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: gap) {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.muted)
                        .frame(width: arrowWidth).accessibilityHidden(true)
                    configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? tr("已展开") : tr("已收起"))
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
                configuration.isExpanded = key.key == .rightArrow
                return .handled
            }
            if configuration.isExpanded {
                configuration.content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, arrowWidth + gap)
            }
        }
    }
}

struct InkRule: View {
    @Environment(\.inkPalette) private var palette
    var body: some View {
        Rectangle().fill(palette.rule).frame(height: 0.5).allowsHitTesting(false)
    }
}

extension View {
    func inkSurface(_ radius: CGFloat = InkLayout.panelRadius) -> some View {
        modifier(InkSurface(radius: radius))
    }

    func inkRow(selected: Bool, hovered: Bool = false) -> some View {
        modifier(InkRow(selected: selected, hovered: hovered))
    }

    func inkField() -> some View {
        textFieldStyle(.plain).padding(.horizontal, 9).padding(.vertical, 6)
            .frame(minHeight: 30).inkSurface(InkLayout.rowRadius)
    }

    func inspectorBar() -> some View {
        padding(.horizontal, InkLayout.inset).frame(height: InkLayout.toolHeight)
    }
}

private struct NavigationHighlight: ViewModifier {
    let selected: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content.inkRow(selected: selected, hovered: hovered)
            .onHover { hovered = $0 }
    }
}

extension View {
    func navigationHighlight(selected: Bool = false) -> some View {
        modifier(NavigationHighlight(selected: selected))
    }
}

struct IconControl: View {
    let symbol: String
    let title: String
    var size: CGFloat = 32
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size > 28 ? 15 : 13, weight: .medium))
                .frame(width: size, height: size)
                .inkRow(selected: false, hovered: hovered)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(title).help(title)
        .onHover { hovered = $0 }
    }
}

struct PanelHeader<Trailing: View>: View {
    let title: String
    let symbol: String
    let compact: Bool
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            DialogHeading(title: title, symbol: symbol, compact: compact).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 0)
            trailing()
        }.frame(minHeight: 30)
    }
}

struct PanelGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, InkLayout.inset)
            .inkSurface()
    }
}

struct SettingsLabelStyle: LabelStyle {
    @Environment(\.inkPalette) private var palette
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.icon.frame(width: 18).foregroundStyle(palette.muted)
            configuration.title
        }
    }
}

struct PanelSetting<Control: View>: View {
    let title: String
    let symbol: String
    let compact: Bool
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: compact ? 8 : 12) {
            Label(title, systemImage: symbol).labelStyle(SettingsLabelStyle())
                .fontWeight(.medium).fixedSize().accessibilityHidden(true)
            Spacer(minLength: 0)
            control()
        }.frame(minHeight: compact ? 38 : 46)
    }
}

struct PanelInput: View {
    let title: String
    let symbol: String
    let prompt: String
    let compact: Bool
    var secure = false
    @Binding var text: String
    @FocusState private var focused: Bool
    @Environment(\.inkPalette) private var palette

    var body: some View {
        PanelSetting(title: title, symbol: symbol, compact: compact) {
            let shape = RoundedRectangle(cornerRadius: InkLayout.rowRadius, style: .continuous)
            let hint = Text(verbatim: prompt).foregroundColor(palette.muted)
            Group {
                if secure {
                    SecureField(title, text: $text, prompt: hint)
                } else {
                    TextField(title, text: $text, prompt: hint)
                }
            }
            .textFieldStyle(.plain).focused($focused)
            .font(.system(size: compact ? 12 : 13))
            .padding(.horizontal, compact ? 8 : 10)
            .frame(maxWidth: InkLayout.panelControlWidth(compact), minHeight: compact ? 26 : 30)
            .background { shape.fill(palette.bubble).onTapGesture { focused = true } }
            .overlay(shape.strokeBorder(focused ? palette.accent : palette.rule, lineWidth: focused ? 1.5 : 0.5)
                .allowsHitTesting(false))
        }
    }
}

struct PanelNote: View {
    let text: String
    var warning = false
    @Environment(\.inkPalette) private var palette

    var body: some View {
        Text(verbatim: text).font(.callout).foregroundStyle(warning ? palette.warning : palette.muted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LanguagePicker: View {
    @Bindable var settings = LanguageSettings.shared

    var body: some View {
        InkChoice(title: tr("语言"), selection: $settings.selection, options: AppLanguage.allCases,
                  compact: true) { $0.label }
    }
}

enum MessageFontSize {
    static let key = "messageFontSize"
    static let automatic = 0
    static let choices = 12...24

    static func points(_ value: Int, compact: Bool) -> CGFloat {
        choices.contains(value) ? CGFloat(value) : (compact ? 14 : 15)
    }
}

struct MessageFontPicker: View {
    let compact: Bool
    @AppStorage(MessageFontSize.key) private var selection = MessageFontSize.automatic

    var body: some View {
        let value = MessageFontSize.choices.contains(selection) ? selection : MessageFontSize.automatic
        let normal = MessageFontSize.points(MessageFontSize.automatic, compact: compact)
        HStack(spacing: compact ? 5 : 8) {
            Label(tr("消息字号"), systemImage: "textformat.size")
            Spacer(minLength: 4)
            Text(verbatim: "Aa").font(.system(size: MessageFontSize.points(value, compact: compact)))
                .foregroundStyle(.secondary).accessibilityHidden(true)
            InkChoice(title: tr("消息字号"), selection: Binding(get: { value }, set: { selection = $0 }),
                      options: [MessageFontSize.automatic] + Array(MessageFontSize.choices), compact: true) { points in
                if points == MessageFontSize.automatic {
                    return compact ? tr("默认") : "\(tr("默认")) · \(Int(normal)) pt"
                }
                return "\(points) pt"
            }
        }
    }
}

struct AppearanceSettings: View {
    @AppStorage("inkTheme") private var theme = Theme.system
    @AppStorage("inkAccent") private var accent = InkAccent.clay
    @AppStorage("inkGlass") private var glass = true
    @AppStorage("miniWindowPinned") private var pinned = true
    @Environment(\.inkPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    let compact: Bool
    let reduceTransparency: Bool
    let models: () -> Void
    let pi: () -> Void
    let updates: () -> Void
    var notifications: () -> Void = {}
    var bots: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 14) {
            PanelHeader(title: tr("设置"), symbol: "gearshape", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                settings
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .labelStyle(SettingsLabelStyle())
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth,
               height: compact ? 390 : 520)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 14) {
            PanelGroup {
                if compact {
                    HStack {
                        Image(systemName: "circle.lefthalf.filled").accessibilityHidden(true)
                        InkChoice(title: tr("外观"), selection: $theme, options: Theme.allCases,
                                  segmented: true, compact: true) { tr($0.rawValue) }
                    }.frame(height: rowHeight)
                } else {
                    HStack(spacing: 16) {
                        ForEach(Theme.allCases, id: \.self) { item in
                            Button { theme = item } label: {
                                VStack(spacing: 6) {
                                    preview(item)
                                    Text(tr(item.rawValue)).font(.system(size: 12, weight: theme == item ? .semibold : .regular))
                                        .foregroundStyle(theme == item ? palette.accent : palette.ink)
                                }
                            }.buttonStyle(.plain).accessibilityLabel(tr(item.rawValue))
                                .accessibilityAddTraits(theme == item ? .isSelected : [])
                        }
                    }.padding(.vertical, 10)
                }
                InkRule()
                HStack(spacing: compact ? 8 : 14) {
                    Label(tr("强调色"), systemImage: "paintpalette")
                    Spacer()
                    ForEach(InkAccent.allCases, id: \.self) { tone in
                        Button { accent = tone } label: {
                            Circle().fill(tone.color(dark: false)).frame(width: 21, height: 21)
                                .overlay {
                                    if tone == accent { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) }
                                }
                        }.buttonStyle(.plain).accessibilityLabel(tr(tone.rawValue)).help(tr(tone.rawValue))
                            .accessibilityAddTraits(tone == accent ? .isSelected : [])
                    }
                }.frame(height: rowHeight)
                InkRule()
                MessageFontPicker(compact: compact).frame(height: rowHeight)
                InkRule()
                HStack {
                    Label(tr("语言"), systemImage: "globe")
                    Spacer()
                    LanguagePicker()
                }.frame(height: rowHeight)
                InkRule()
                switchRow(tr("液态玻璃"), symbol: "square.on.square", preference: reduceTransparency ? .constant(false) : $glass)
                    .disabled(reduceTransparency)
                if reduceTransparency {
                    Text(tr("系统已开启「降低透明度」，当前使用实色。")).font(.caption)
                        .foregroundStyle(palette.muted).padding(.bottom, 6)
                }
                InkRule()
                switchRow(tr("迷你窗口置顶"), symbol: "pin", preference: $pinned)
            }
            PanelGroup {
                destination(tr("连接模型"), symbol: "link", action: models)
                InkRule()
                destination("Bot 管理", symbol: "person.crop.square", action: bots)
                InkRule()
                destination(tr("任务通知"), symbol: "bell", action: notifications)
                InkRule()
                destination(tr("Pi 引擎与扩展"), symbol: "puzzlepiece.extension", action: pi)
                InkRule()
                destination(tr("软件更新"), symbol: "arrow.triangle.2.circlepath", action: updates)
            }
        }
    }

    private func preview(_ item: Theme) -> some View {
        let shape = RoundedRectangle(cornerRadius: InkLayout.rowRadius, style: .continuous)
        return ZStack {
            sampleWindow(.light)
            if item != .light {
                sampleWindow(.dark)
                    .mask { HStack(spacing: 0) { if item == .system { Color.clear }; Color.black } }
            }
        }
        .frame(height: 58).clipShape(shape)
        .overlay(shape.strokeBorder(theme == item ? palette.accent : palette.rule,
                                    lineWidth: theme == item ? 2 : 1))
        .accessibilityHidden(true)
    }

    private func sampleWindow(_ scheme: ColorScheme) -> some View {
        let colors = Palette(scheme, accent: accent, glass: false)
        return HStack(spacing: 0) {
            colors.sidebar.frame(width: 30)
                .overlay { Capsule().fill(colors.accent.opacity(0.35)).frame(width: 20, height: 6).offset(y: -9) }
            VStack(alignment: .leading, spacing: 5) {
                Capsule().fill(colors.ink.opacity(0.45)).frame(width: 32, height: 3)
                Capsule().fill(colors.muted.opacity(0.3)).frame(height: 3)
                RoundedRectangle(cornerRadius: 5).fill(colors.bubble).frame(height: 14)
                    .overlay(alignment: .trailing) { Circle().fill(colors.accent).frame(width: 8).padding(3) }
            }.padding(.horizontal, 10)
        }.background(colors.canvas)
    }

    private var rowHeight: CGFloat { compact ? 30 : 34 }

    private func switchRow(_ title: String, symbol: String, preference: Binding<Bool>) -> some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            Toggle(title, isOn: preference).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(palette.accent)
        }.frame(height: rowHeight)
    }

    private func destination(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Label(title, systemImage: symbol)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.muted)
            }.frame(height: rowHeight).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
