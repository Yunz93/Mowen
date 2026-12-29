// SPDX-License-Identifier: MPL-2.0
import ChatCore
import Charts
import SwiftUI

enum UsageFormat {
    static func shortNumber(_ value: Double, money: Bool = false) -> String {
        if value > 0 && value < 0.01 { return "<" + 0.01.formatted() }
        return value.formatted(.number.precision(.fractionLength((money ? 2 : 0)...2)))
    }
}

extension UsageBreakdown.Part {
    var label: String {
        switch self {
        case .input: tr("输入")
        case .output: tr("输出")
        case .cache: tr("缓存")
        case .other: tr("未分类")
        }
    }

    func color(_ palette: Palette) -> Color {
        let accent = palette.brand.accent
        switch self {
        case .input: return palette.accent
        case .output: return (accent == .ocean ? InkAccent.clay : .ocean).color(dark: palette.dark)
        case .cache: return (accent == .pine ? InkAccent.violet : .pine).color(dark: palette.dark)
        case .other: return palette.muted
        }
    }
}

func tokenPercent(_ value: Double) -> String {
    let format = FloatingPointFormatStyle<Double>.Percent.percent.precision(.fractionLength(0...1))
    if value > 0 && value < 0.001 { return "<" + 0.001.formatted(format) }
    if value < 1 && value > 0.999 { return ">" + 0.999.formatted(format) }
    return value.formatted(format)
}

struct UsageChart: View {
    let usage: UsageBreakdown
    var compact = false
    @Environment(\.inkPalette) private var palette
    @State private var selection: UsageBreakdown.Part?
    @State private var hover: UsageBreakdown.Part?

    typealias Part = UsageBreakdown.Part

    var body: some View {
        let parts = UsageBreakdown.Part.allCases.filter { $0 != .other || usage.counts[.other, default: 0] > 0 }
        let selected = (hover ?? selection).flatMap { parts.contains($0) ? $0 : nil }
            ?? parts.max { usage.counts[$0, default: 0] < usage.counts[$1, default: 0] } ?? .input
        HStack(spacing: 14) {
            ring(parts, selected: selected)
            VStack(spacing: 2) {
                ForEach(parts, id: \.self) { part in
                    legend(part, active: selected == part)
                }
            }
        }
        .monospacedDigit().padding(.vertical, compact ? 0 : 3)
    }

    private func ring(_ parts: [Part], selected: Part) -> some View {
        Chart(parts, id: \.self) { part in
            let count = usage.counts[part, default: 0]
            if count > 0 {
                SectorMark(angle: .value("Token", Double(count)), innerRadius: .ratio(0.74),
                           outerRadius: .ratio(part == selected ? 1 : 0.94),
                           angularInset: count == usage.total ? 0 : 1)
                    .cornerRadius(2)
                    .foregroundStyle(part.color(palette))
            }
        }
        .chartLegend(.hidden)
        .frame(width: compact ? 82 : 94, height: compact ? 82 : 94)
        .overlay {
            VStack(spacing: 1) {
                Text(tokenPercent(usage.share(usage.counts[selected, default: 0])))
                    .font(.inkTitle(15)).foregroundStyle(palette.ink)
                Text(selected.label).font(.caption)
            }.lineLimit(1).minimumScaleFactor(0.76).frame(width: compact ? 54 : 62)
        }
        .accessibilityHidden(true)
    }

    private func legend(_ part: Part, active: Bool) -> some View {
        let count = ModelUsage.millions(usage.counts[part, default: 0])
        let percent = tokenPercent(usage.share(usage.counts[part, default: 0]))
        let value = count + " MToken · " + percent
        let color = part.color(palette)
        return Button { selection = part } label: {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(part.label).fixedSize()
                Spacer(minLength: 0)
                Text(verbatim: count).lineLimit(1).minimumScaleFactor(0.8)
                if !compact {
                    Text(percent).foregroundStyle(palette.muted).frame(width: 66, alignment: .trailing)
                }
            }
            .font(.callout.weight(active ? .semibold : .regular))
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 6).frame(minHeight: compact ? 24 : 27)
            .background(color.opacity(active ? 0.11 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hover = part } else if hover == part { hover = nil }
        }
        .accessibilityLabel(part.label)
        .accessibilityValue(value)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(part.label + " · " + value)
    }
}
