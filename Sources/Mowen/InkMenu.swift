// SPDX-License-Identifier: MPL-2.0
import SwiftUI

struct InkMenuItem {
    enum Kind {
        case action(() -> Void)
        case submenu(() -> [InkMenuItem])
        case back
        case note
        case divider
    }

    let title: String
    let kind: Kind
    var selected = false
    var help: String?
    var symbol: String?
    private(set) var shortcutTitle: String?
    private(set) var detail: String?
    var destructive = false
    var disabled = false

    init(_ title: String, selected: Bool = false, help: String? = nil, symbol: String? = nil, detail: String? = nil,
         destructive: Bool = false, disabled: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.kind = .action(action)
        self.selected = selected
        self.help = help
        self.symbol = symbol
        self.detail = detail
        self.destructive = destructive
        self.disabled = disabled
    }

    private init(_ title: String, kind: Kind) {
        self.title = title
        self.kind = kind
    }

    static var divider: Self { Self("", kind: .divider) }
    static func note(_ title: String) -> Self { Self(title, kind: .note) }
    static func shortcut(_ title: String, symbol: String, short: String? = nil, action: @escaping () -> Void) -> Self {
        var item = Self(title, symbol: symbol, action: action)
        item.shortcutTitle = short ?? title
        return item
    }
    static func submenu(_ title: String, symbol: String? = nil, items: @escaping () -> [Self]) -> Self {
        var item = Self(title, kind: .submenu(items))
        item.symbol = symbol
        return item
    }
    static func back(_ title: String) -> Self {
        var item = Self(title, kind: .back)
        item.symbol = "chevron.left"
        return item
    }

    var selectable: Bool {
        switch kind {
        case .action, .submenu, .back: !disabled
        case .note, .divider: false
        }
    }
}

struct MenuShortcutLabel: View {
    let title, symbol: String
    let compact: Bool
    var highlighted = false
    @Environment(\.inkPalette) private var palette

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: compact ? 14 : 15))
                .frame(height: 18).foregroundStyle(highlighted ? palette.accent : palette.ink)
            Text(verbatim: title).font(.system(size: compact ? 11 : 12)).lineLimit(1)
                .minimumScaleFactor(0.85).foregroundStyle(palette.ink)
        }.frame(maxWidth: .infinity).frame(height: compact ? 48 : 54)
    }
}

struct MenuRule: View {
    @Environment(\.inkPalette) private var palette

    var body: some View {
        palette.ink.opacity(0.10).frame(height: 0.5).padding(.horizontal, 8).accessibilityHidden(true)
    }
}

extension View {
    func inkMenuSurface(_ palette: Palette) -> some View {
        padding(8).background(palette.canvas.opacity(palette.glass ? 0.78 : 1))
    }
}

// Native pull-downs can re-enter the hosting view's accessibility graph while
// AppKit creates a menu. Keep the trigger and the popover in separate view trees.
struct InkMenu<Label: View>: View {
    var compact = false
    var width: CGFloat = 244
    let items: () -> [InkMenuItem]
    @ViewBuilder let label: () -> Label
    @Environment(\.isEnabled) private var enabled
    @State private var open = false

    var body: some View {
        Button { open = true } label: { label().contentShape(Rectangle()) }
            .onChange(of: enabled) { if !enabled { open = false } }
            .popover(isPresented: $open, arrowEdge: .bottom) {
                InkMenuContent(items: items(), compact: compact, width: width, enabled: enabled, open: $open)
            }
    }
}

extension View {
    @ViewBuilder func inkContextMenu(enabled: Bool = true, items: @escaping () -> [InkMenuItem]) -> some View {
        if enabled {
            modifier(InkContextMenu(items: items))
        } else {
            self
        }
    }
}

private struct InkContextMenu: ViewModifier {
    let items: () -> [InkMenuItem]
    @Environment(\.isEnabled) private var enabled
    @State private var open = false
    @State private var point: CGPoint?

    func body(content: Content) -> some View {
        content
            .overlay {
                if enabled {
                    SecondaryClick { location in
                        point = location
                        open = true
                    }
                    .accessibilityHidden(true)
                }
            }
            .accessibilityAction(.showMenu) {
                guard enabled else { return }
                point = nil
                open = true
            }
            .onChange(of: enabled) { if !enabled { open = false } }
            .popover(isPresented: $open, attachmentAnchor: point.map {
                .rect(.rect(CGRect(origin: $0, size: CGSize(width: 1, height: 1))))
            } ?? .point(.center)) {
                InkMenuContent(items: items(), compact: false, width: 244, enabled: enabled, open: $open)
            }
    }
}

// Only claim secondary clicks inside this view. Left clicks, drags, scrolling
// and the system's own commands for a text selection stay with the content.
private struct SecondaryClick: NSViewRepresentable {
    let show: (CGPoint) -> Void

    final class Target: NSView {
        var show: ((CGPoint) -> Void)?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.window === window,
                  event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
                  super.hitTest(point) != nil else { return nil }
            if let text = window?.firstResponder as? NSTextView, text.selectedRange().length > 0,
               text.visibleRect.contains(text.convert(event.locationInWindow, from: nil)) { return nil }
            return self
        }

        override func rightMouseDown(with event: NSEvent) {
            show?(convert(event.locationInWindow, from: nil))
        }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { rightMouseDown(with: event) }
            else { super.mouseDown(with: event) }
        }
    }

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.show = show }
}

private struct InkMenuContent: View {
    let items: [InkMenuItem]
    let compact: Bool
    let width: CGFloat
    let enabled: Bool
    @Binding var open: Bool
    @State private var submenu: Int?
    @State private var returnTo: Int?

    var body: some View {
        if let submenu, items.indices.contains(submenu), case let .submenu(children) = items[submenu].kind {
            page([.back(items[submenu].title), .divider] + children(), initial: 2)
        } else {
            page(items, initial: returnTo)
        }
    }

    private func page(_ rows: [InkMenuItem], initial: Int?) -> some View {
        InkMenuPage(items: rows, compact: compact, width: width, initial: initial, back: {
            if submenu != nil { submenu = nil } else { open = false }
        }) { index in
            guard enabled, open, rows.indices.contains(index), rows[index].selectable else { return }
            switch rows[index].kind {
            case let .action(action):
                open = false
                action()
            case .back: submenu = nil
            case .submenu:
                returnTo = index
                submenu = index
            case .note, .divider: break
            }
        }
    }
}

struct InkMenuPage: View {
    let items: [InkMenuItem]
    let compact: Bool
    let width: CGFloat
    let initial: Int?
    let back: () -> Void
    let choose: (Int) -> Void
    @Environment(\.inkPalette) private var palette
    @State private var hovered: Int?
    @FocusState private var focused: Int?

    private var rowHeight: CGFloat { compact ? 29 : 32 }
    // Keep original indices across the shortcut strip and list so keyboard
    // navigation, submenu return and the selected item share one order.
    private var shortcutCount: Int {
        let count = items.prefix { $0.shortcutTitle != nil }.count
        return (2...4).contains(count) ? count : 0
    }

    private func height(_ item: InkMenuItem) -> CGFloat {
        switch item.kind {
        case .divider: 11
        case .note: 24
        default: item.detail == nil ? rowHeight : rowHeight + 16
        }
    }

    private func exceeds(_ limit: CGFloat, rows: Range<Int>) -> Bool {
        var total: CGFloat = 0
        for index in rows {
            total += height(items[index])
            if total > limit { return true }
        }
        return false
    }

    var body: some View {
        let firstRow = shortcutCount
        let rows = firstRow..<items.count
        let maxHeight = (compact ? 7 : 10) * rowHeight
        let scrolls = exceeds(maxHeight, rows: rows)
        let entries = ForEach(rows, id: \.self) { index in
            row(items[index], index: index).frame(height: height(items[index]))
        }
        ScrollViewReader { reader in
            VStack(spacing: 0) {
                if firstRow > 0 {
                    HStack(spacing: 2) {
                        ForEach(0..<firstRow, id: \.self) { index in
                            control(items[index], index: index, shortcut: true)
                        }
                    }
                }
                if scrolls {
                    ScrollView {
                        LazyVStack(spacing: 0) { entries }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: maxHeight)
                } else {
                    entries
                }
            }
            .frame(width: width)
            .inkMenuSurface(palette)
            .task {
                // Let the popover establish its default focus before scrolling.
                await Task.yield()
                let target = items.firstIndex { $0.selected && $0.selectable }
                    ?? items.indices.first { $0 >= (initial ?? 0) && items[$0].selectable }
                    ?? items.firstIndex(where: \.selectable)
                guard !Task.isCancelled, let target else { return }
                if scrolls && rows.contains(target) { reader.scrollTo(target, anchor: .center) }
                // An offscreen button only accepts focus once the lazy stack creates it.
                await Task.yield()
                if !Task.isCancelled { focused = target }
            }
            .onChange(of: focused) { if scrolls, let focused, rows.contains(focused) { reader.scrollTo(focused) } }
            .onExitCommand(perform: back)
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return]) { key in
                guard key.modifiers.intersection([.command, .control, .option]).isEmpty,
                      let index = focused, items.indices.contains(index) else { return .ignored }
                switch key.key {
                case .return: choose(index)
                case .leftArrow:
                    if index < firstRow {
                        hovered = nil
                        if index > 0 { focused = index - 1 }
                    } else { back() }
                case .rightArrow:
                    if index + 1 < firstRow { hovered = nil; focused = index + 1 }
                    else if case .submenu = items[index].kind { choose(index) }
                default:
                    hovered = nil
                    let step = key.key == .upArrow ? -1 : 1
                    var next = index + step
                    while items.indices.contains(next), !items[next].selectable { next += step }
                    if items.indices.contains(next) { focused = next }
                }
                return .handled
            }
        }
    }

    @ViewBuilder private func row(_ item: InkMenuItem, index: Int) -> some View {
        switch item.kind {
        case .divider:
            MenuRule()
        case .note:
            Text(verbatim: item.title).font(.inkTitle(11)).foregroundStyle(palette.muted)
                .lineLimit(1).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: height(item), alignment: .leading)
        case .action, .submenu, .back:
            control(item, index: index, shortcut: false)
        }
    }

    private func control(_ item: InkMenuItem, index: Int, shortcut: Bool) -> some View {
        let active = (hovered ?? focused) == index && !item.disabled
        let button = Button(role: item.destructive ? .destructive : nil) { choose(index) } label: {
            Group {
                if shortcut, let title = item.shortcutTitle, let symbol = item.symbol {
                    MenuShortcutLabel(title: title, symbol: symbol, compact: compact, highlighted: item.selected)
                } else {
                    line(item)
                }
            }
            .inkRow(selected: active, hovered: item.selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable().focused($focused, equals: index).focusEffectDisabled()
        .onHover { inside in
            if inside { hovered = index } else if hovered == index { hovered = nil }
        }
        .accessibilityLabel(item.title)
        .accessibilityValue(item.detail ?? "")
        .accessibilityAddTraits(item.selected ? .isSelected : [])
        .disabled(item.disabled)
        return button.menuHelp(item.help)
    }

    private func line(_ item: InkMenuItem) -> some View {
        HStack(spacing: 10) {
            if let symbol = item.symbol {
                Image(systemName: symbol).frame(width: 17).accessibilityHidden(true)
                    .foregroundStyle(item.destructive ? Color.red : item.selected ? palette.accent : palette.muted)
            }
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: item.title).lineLimit(1).fixedSize()
                    Text(verbatim: item.title).lineLimit(1).truncationMode(.middle)
                        .menuHelp(item.help == nil ? item.title : nil)
                }
                if let detail = item.detail {
                    Text(verbatim: detail).font(.caption).foregroundStyle(palette.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if item.selected { ChoiceMark() }
            if case .submenu = item.kind {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.muted).accessibilityHidden(true)
            }
        }
        .font(.system(size: compact ? 12 : 13, weight: item.selected ? .medium : .regular))
        .foregroundStyle(item.destructive ? Color.red : palette.ink)
        .padding(.horizontal, 10).frame(height: height(item))
    }
}

private extension View {
    @ViewBuilder func menuHelp(_ value: String?) -> some View {
        if let value { help(value) } else { self }
    }
}
