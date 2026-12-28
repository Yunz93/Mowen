// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

struct ActivityCenter: View {
    let store: ChatStore
    let compact: Bool
    let close: () -> Void
    @Environment(\.inkPalette) private var palette
    @State private var page = 0
    @State private var scope = "all"
    @State private var activeOnly = false

    private struct Row: Identifiable {
        let chat: Conversation
        let state: ActivityState
        var id: UUID { chat.id }
        var pending: Bool { state != .finished && state != .interrupted }
    }

    private var chats: [Conversation] {
        store.library.chats.filter {
            scope == "all" || (scope == "current" ? $0.id == store.library.selected : $0.project?.uuidString == scope)
        }
    }

    private var tasks: [Row] {
        let approvals = store.approvals
        let failures = store.failures
        let compactFailures = store.compactionFailures
        return chats.compactMap { chat -> Row? in
            let id = chat.id
            let state = ActivityState.resolve(chat, approval: approvals[id] != nil, running: store.running(id),
                                              failed: failures[id] != nil || compactFailures[id] != nil)
            return state.map { Row(chat: chat, state: $0) }
        }.sorted {
            $0.state == $1.state ? $0.chat.updated > $1.chat.updated : $0.state.rawValue < $1.state.rawValue
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact && page == 1 ? 8 : 12) {
            PanelHeader(title: tr("任务与用量"), symbol: "chart.bar", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭"), action: close).keyboardShortcut(.cancelAction)
            }
            InkChoice(title: tr("视图"), selection: $page, options: [0, 1], segmented: true, compact: compact) {
                $0 == 0 ? tr("任务") : tr("用量与费用")
            }
            HStack {
                InkChoice(title: tr("范围"), selection: $scope,
                          options: ["all", "current"] + store.library.projects.map { $0.id.uuidString }, compact: compact) { id in
                    if id == "all" { return tr("全部会话") }
                    if id == "current" { return tr("当前对话") }
                    return store.library.projects.first { $0.id.uuidString == id }?.name ?? id
                }
                Spacer(minLength: 4)
                if page == 0 {
                    Toggle(tr("仅待处理"), isOn: $activeOnly).toggleStyle(.checkbox)
                }
            }
            if page == 0 { taskList } else { report }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth, height: compact ? 350 : 480)
    }

    private var taskList: some View {
        let visible = activeOnly ? tasks.filter(\.pending) : tasks
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if visible.isEmpty { Text(tr("暂无任务")).foregroundStyle(palette.muted) }
                ForEach(visible) { row in
                    InkRule()
                    HStack {
                        Button {
                            store.select(row.id)
                            close()
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(verbatim: row.chat.title).lineLimit(1).fontWeight(.medium)
                                    Spacer()
                                    Text(row.state.title).font(.caption).foregroundStyle(row.pending ? palette.accent : palette.muted)
                                }
                                let project = store.library.projects.first { $0.id == row.chat.project }?.name
                                let count = row.chat.queued?.count ?? 0
                                HStack {
                                    Text(verbatim: [project, row.chat.service.model].compactMap { $0 }.joined(separator: " · "))
                                        .lineLimit(1).truncationMode(.middle)
                                    if count > 0 { Text(tr("排队 %@", String(count))).fixedSize() }
                                }.font(.caption).foregroundStyle(palette.muted)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if store.running(row.id) {
                            IconControl(symbol: "stop.circle", title: tr("停止")) { store.stop(row.id) }
                        }
                    }
                }
            }
        }
    }

    private var report: some View {
        UsageReport(rows: ModelUsage.report(chats), compact: compact).id(scope)
    }
}

struct UsageReport: View {
    let rows: [ModelUsage]
    var compact = false
    @Environment(\.inkPalette) private var palette

    var body: some View {
        let amounts = ModelUsage.estimates(rows)
        let usage = UsageBreakdown(rows)
        VStack(alignment: .leading, spacing: compact ? 5 : 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    total(usage.total).fixedSize()
                    Spacer(minLength: 0)
                    estimates(amounts).fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    total(usage.total)
                    estimates(amounts)
                }
            }
            .monospacedDigit()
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
                                UsageLine(model: model, share: usage.share(model.tokens)) {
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

    private func total(_ tokens: UInt64) -> some View {
        Text(ModelUsage.millions(tokens) + " MToken")
            .font(.inkTitle(18))
    }

    private func estimates(_ amounts: [String]) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(amounts.isEmpty ? tr("暂无价格") : tr("API 等值估算"))
                .font(.caption).foregroundStyle(palette.muted)
            if !compact && !amounts.isEmpty {
                Text(verbatim: amounts.joined(separator: " · ")).font(.inkTitle(13)).fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(amounts, id: \.self) { amount in
                    Text(verbatim: amount).font(.inkTitle(13))
                }
            }
        }
    }
}

private struct UsageLine: View {
    let model: UsageBreakdown.Model
    let share: Double
    let reveal: () -> Void
    @State private var expanded = false
    @Environment(\.inkPalette) private var palette

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.rows, id: \.key) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        if model.rows.count > 1 {
                            Text((row.currency ?? tr("旧版估算")) + " · " + ModelUsage.millions(row.tokens) + " MToken")
                                .fontWeight(.medium)
                        }
                        Text(tr("%@ 次回复", row.requests.formatted()))
                        Text(tr("输入 %@ · 输出 %@ · 缓存 %@", ModelUsage.millions(row.input),
                                ModelUsage.millions(row.output), ModelUsage.millions(row.cache)))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(verbatim: model.id.model).lineLimit(1).truncationMode(.middle).help(model.id.model)
                    Spacer(minLength: 0)
                    Text(tokenPercent(share)).fixedSize()
                }.font(.callout.weight(.medium)).foregroundStyle(palette.ink)
                GeometryReader { proxy in
                    Capsule().fill(palette.rule)
                        .overlay(alignment: .leading) {
                            Capsule().fill(palette.accent).frame(width: proxy.size.width * share)
                        }
                }.frame(height: 5).accessibilityHidden(true)
                let provider = ModelProviders.names[model.id.provider] ?? model.id.provider
                let amounts = ModelUsage.estimates(model.rows)
                Text(verbatim: ([provider, ModelUsage.millions(model.tokens) + " MToken"] + amounts)
                    .joined(separator: " · "))
                ForEach(model.rows, id: \.key) { row in
                    if row.currency == nil && row.requests > row.unpriced {
                        Text(tr("旧版估算（未计入合计）· %@", ModelUsage.amount(row.cost, currency: "USD")))
                    }
                }
                let missing = model.rows.reduce(UInt64(0)) { $0 + $1.unpriced }
                if missing > 0 { Text(tr("其中 %@ 次缺少价格", missing.formatted())) }
            }
            .contentShape(Rectangle()).onTapGesture { expanded.toggle() }
        }
        .monospacedDigit()
        .onChange(of: expanded) { _, open in
            if open { reveal() }
        }
    }
}
