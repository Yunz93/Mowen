import SwiftUI
import AppKit
import ChatCore

extension InkAccent {
    func color(dark: Bool) -> Color {
        switch self {
        case .clay: return Color(rgb: dark ? 0xe8a487 : 0x9f573c)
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

struct Palette {
    let canvas, sidebar, paper, ink, muted, rule, accent, fill, bubble: Color
    let glass: Bool
    let dark: Bool
    let brand: Brand

    init(_ scheme: ColorScheme, accent tone: InkAccent, glass: Bool) {
        let dark = scheme == .dark
        self.dark = dark
        brand = Brand(accent: tone, dark: dark)
        self.glass = glass
        canvas = Color(rgb: dark ? 0x24272b : 0xf8f7f3)
        sidebar = Color(rgb: dark ? 0x1d2024 : 0xeeede8)
        paper = Color(rgb: dark ? 0x2b2e33 : 0xfffefa)
        ink = Color(rgb: dark ? 0xefe9e0 : 0x292621)
        muted = Color(rgb: dark ? 0xbbb3a8 : 0x706960)
        rule = Color(rgb: dark ? 0x3a3b3e : 0xe6e0d5)
        accent = tone.color(dark: dark)
        fill = tone.color(dark: false)
        bubble = accent.opacity(dark ? 0.14 : 0.09)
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

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if !palette.glass {
            content.background(palette.paper, in: shape).overlay(shape.strokeBorder(palette.rule))
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content.glassEffect(.regular, in: shape)
            } else {
                material(content, shape)
            }
            #else
            material(content, shape)
            #endif
        }
    }

    private func material(_ content: Content, _ shape: RoundedRectangle) -> some View {
        content
            .background {
                shape.fill(.thinMaterial)
                    .overlay(shape.fill(palette.paper.opacity(0.44)))
                    .overlay(shape.strokeBorder(
                        LinearGradient(colors: [.white.opacity(palette.dark ? 0.24 : 0.95), palette.rule],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)))
                    .shadow(color: .black.opacity(0.09), radius: 9, y: 4)
            }
    }
}

extension View {
    func floatingSurface(_ radius: CGFloat) -> some View { modifier(FloatingSurface(radius: radius)) }
}

// The sidebar samples the desktop. The reading column remains opaque.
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
                .background(.primary.opacity(hovered ? 0.07 : 0), in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(title).help(title)
        .onHover { hovered = $0 }
    }
}

struct AppearanceSettings: View {
    @AppStorage("inkTheme") private var theme = Theme.system
    @AppStorage("inkAccent") private var accent = InkAccent.clay
    @AppStorage("inkGlass") private var glass = true
    @AppStorage("miniWindowPinned") private var pinned = true
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.inkPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    let compact: Bool
    let models: () -> Void
    let pi: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 18) {
            HStack {
                if let icon = palette.brand.icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                        .frame(width: compact ? 36 : 46, height: compact ? 36 : 46)
                        .accessibilityHidden(true)
                }
                Text("设置").font(.inkTitle(22))
                Spacer()
                IconControl(symbol: "xmark", title: "关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("外观", selection: $theme) {
                ForEach(Theme.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            HStack(spacing: 14) {
                Text("强调色")
                Spacer()
                ForEach(InkAccent.allCases, id: \.self) { tone in
                    Button { accent = tone } label: {
                        Circle().fill(tone.color(dark: false)).frame(width: 24, height: 24)
                            .overlay {
                                if tone == accent { Image(systemName: "checkmark").foregroundStyle(.white) }
                            }
                    }.buttonStyle(.plain).accessibilityLabel(tone.rawValue).help(tone.rawValue)
                }
            }
            Divider()
            Toggle("液态玻璃", isOn: reduceTransparency ? .constant(false) : $glass).disabled(reduceTransparency)
            if reduceTransparency {
                Text("系统已开启「降低透明度」，当前使用实色。").font(.caption).foregroundStyle(palette.muted)
            }
            Toggle("迷你窗口置顶", isOn: $pinned)
            Divider()
            Button(action: models) {
                HStack { Text("模型与密钥"); Spacer(); Image(systemName: "chevron.right") }
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button(action: pi) {
                HStack { Text("Pi 命令行工具"); Spacer(); Image(systemName: "chevron.right") }
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .toggleStyle(.switch).padding(compact ? 16 : 24).frame(width: compact ? 330 : 412)
        .background(palette.canvas)
    }
}
