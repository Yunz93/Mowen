// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

enum UsageScope: Hashable {
    case all, current, project(UUID)

    func report(in library: Library) -> [ModelUsage] {
        switch self {
        case .all: ModelUsage.report(library.chats)
        case .current: ModelUsage.report([library.current])
        case .project(let id): ModelUsage.report(library.chats.filter { $0.project == id })
        }
    }
}

struct ActivityCenter: View {
    let library: Library
    let compact: Bool
    let close: () -> Void
    @State private var scope: UsageScope

    init(library: Library, compact: Bool, initialScope: UsageScope = .all, close: @escaping () -> Void) {
        self.library = library
        self.compact = compact
        self.close = close
        _scope = State(initialValue: initialScope)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            PanelHeader(title: tr("任务用量"), symbol: "chart.bar", compact: compact) {
                InkChoice(title: tr("范围"), selection: $scope,
                          options: [.all, .current] + library.projects.map { .project($0.id) }, compact: compact) { option in
                    switch option {
                    case .all: tr("全部会话")
                    case .current: tr("当前对话")
                    case .project(let id): library.projects.first { $0.id == id }?.name ?? tr("范围")
                    }
                }
                .frame(maxWidth: compact ? 116 : 210, alignment: .trailing)
                IconControl(symbol: "xmark", title: tr("关闭"), action: close).keyboardShortcut(.cancelAction)
            }
            UsageReport(rows: scope.report(in: library), compact: compact).id(scope)
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth, height: compact ? 350 : 480)
    }
}

struct UsageReport: View {
    let rows: [ModelUsage]
    var compact = false
    @Environment(\.inkPalette) private var palette

    var body: some View {
        let usage = UsageBreakdown(rows)
        VStack(alignment: .leading, spacing: compact ? 5 : 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("累计用量")).font(.caption).foregroundStyle(palette.muted)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(ModelUsage.millions(usage.total)).font(.inkTitle(compact ? 16 : 19))
                        Text("MToken").font(.callout).foregroundStyle(palette.muted)
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(tr("API 等值估算")).font(.caption).foregroundStyle(palette.muted)
                    UsagePrices(rows: rows).font(.inkTitle(compact ? 16 : 19))
                }
            }
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            .padding(.vertical, compact ? 2 : 4)
            InkRule()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: compact ? 6 : 9) {
                        if usage.total > 0 {
                            UsageChart(usage: usage, compact: compact)
                            if usage.counts[.other, default: 0] > 0 {
                                Text(tr("服务商返回的用量明细不完整，无法归类的部分已单列。"))
                            }
                            InkRule()
                            Text(tr("模型用量占比")).font(.callout.weight(.semibold)).foregroundStyle(palette.ink)
                            ForEach(usage.models) { model in
                                UsageLine(model: model, share: usage.share(model.tokens), compact: compact) {
                                    proxy.scrollTo(model.id)
                                }
                                .id(model.id)
                                InkRule()
                            }
                        } else {
                            Label(tr("当前范围暂无用量记录"), systemImage: "chart.donut")
                                .font(.callout).foregroundStyle(palette.ink).padding(.vertical, 12)
                        }
                        Text(tr("按已知 API 单价估算，订阅也按同款模型折算。实际费用以账单为准。"))
                        Text(tr("1 MToken = 100 万 Token。仅统计保留对话的新主模型回复，不含导入历史、验证、压缩和独立审核。"))
                    }
                    .font(.caption).foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

private struct UsagePrices: View {
    let rows: [ModelUsage]

    var body: some View {
        let costs = ModelUsage.estimatedCosts(rows)
        if costs.isEmpty {
            Text(tr("暂无价格"))
        } else {
            VStack(alignment: .trailing, spacing: 3) {
                ForEach(costs, id: \.currency) { cost in
                    let exact = ModelUsage.amount(cost.amount, currency: cost.currency)
                    Text(verbatim: cost.currency + " " + UsageFormat.shortNumber(cost.amount, money: true))
                        .help(exact).accessibilityLabel(exact)
                }
            }
        }
    }
}

private struct UsageLine: View {
    let model: UsageBreakdown.Model
    let share: Double
    let compact: Bool
    let reveal: () -> Void
    @State private var expanded = false
    @Environment(\.inkPalette) private var palette

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(spacing: 8) {
                ForEach(model.rows, id: \.key) { row in
                    UsageMetrics(row: row, showCurrency: model.rows.count > 1, compact: compact)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: compact ? 5 : 7) {
                HStack(spacing: 6) {
                    Text(verbatim: model.id.model).lineLimit(1).truncationMode(.middle).help(model.id.model)
                    Spacer(minLength: 0)
                    Text(tokenPercent(share)).fixedSize()
                }.font(.callout.weight(.semibold)).foregroundStyle(palette.ink)
                GeometryReader { proxy in
                    Capsule().fill(palette.rule)
                        .overlay(alignment: .leading) {
                            Capsule().fill(palette.accent).frame(width: proxy.size.width * share)
                        }
                }.frame(height: 4).accessibilityHidden(true)
                let provider = ModelProviders.names[model.id.provider] ?? model.id.provider
                HStack(alignment: .firstTextBaseline, spacing: compact ? 8 : 14) {
                    Text(verbatim: provider).lineLimit(1).truncationMode(.middle).help(provider)
                    Spacer(minLength: 0)
                    Text(ModelUsage.millions(model.tokens) + " MToken").layoutPriority(1)
                    UsagePrices(rows: model.rows)
                        .frame(minWidth: compact ? 61 : 76, alignment: .trailing)
                        .layoutPriority(1)
                }.lineLimit(1).minimumScaleFactor(0.8)
                ForEach(model.rows, id: \.key) { row in
                    if row.currency == nil && row.requests > row.unpriced {
                        Text(tr("旧版估算（未计入合计）· %@", ModelUsage.amount(row.cost, currency: "USD")))
                    }
                }
                let missing = model.rows.reduce(UInt64(0)) { $0 + $1.unpriced }
                if missing > 0 { Text(tr("其中 %@ 次缺少价格", missing.formatted())) }
            }
        }
        .disclosureGroupStyle(InkDisclosureStyle())
        .monospacedDigit()
        .onChange(of: expanded) { _, open in
            if open { reveal() }
        }
    }
}

struct UsageMetrics: View {
    let row: ModelUsage
    let showCurrency: Bool
    let compact: Bool
    @Environment(\.inkPalette) private var palette

    var body: some View {
        VStack(spacing: 8) {
            if showCurrency {
                HStack {
                    Text(row.currency ?? tr("旧版估算")).fontWeight(.semibold)
                    Spacer()
                    Text(ModelUsage.millions(row.tokens) + " MToken")
                }
                InkRule()
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    requests
                    metric(.input, row.input)
                    metric(.output, row.output)
                    metric(.cache, row.cache)
                }
                VStack(spacing: 10) {
                    HStack { requests; metric(.input, row.input) }
                    HStack { metric(.output, row.output); metric(.cache, row.cache) }
                }
            }
        }
        .font(.caption).monospacedDigit().foregroundStyle(palette.muted)
        .padding(compact ? 8 : 10)
        .background(palette.bubble, in: RoundedRectangle(cornerRadius: InkLayout.rowRadius))
    }

    private var requests: some View {
        cell(tr("回复次数"), value: row.requests.formatted())
    }

    private func metric(_ part: UsageBreakdown.Part, _ tokens: UInt64) -> some View {
        cell(part.label, value: ModelUsage.millions(tokens), marker: part.color(palette))
    }

    private func cell(_ title: String, value: String, marker: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if let marker { Circle().fill(marker).frame(width: 6, height: 6) }
                Text(title)
            }
            Text(verbatim: value).font(.inkTitle(compact ? 11 : 12)).foregroundStyle(palette.ink)
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
