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
        VStack(alignment: .leading, spacing: 12) {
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
        let rows = ModelUsage.report(chats)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(rows.reduce(0) { $0 + $1.tokens }.formatted() + " tokens").font(.inkTitle(16))
                    Spacer()
                    Text(estimate(rows)).foregroundStyle(palette.accent)
                }
                Text(tr("仅统计现存对话中新增的主模型回复。导入历史和独立审核不计入。费用按已知单价估算，以服务商账单为准。"))
                    .font(.caption).foregroundStyle(palette.muted)
                ForEach(rows.indices, id: \.self) { i in
                    let row = rows[i]
                    InkRule()
                    HStack {
                        Text(verbatim: row.model).fontWeight(.medium).lineLimit(1).help(row.model)
                        Spacer()
                        Text(estimate([row])).font(.callout)
                    }
                    Text(verbatim: row.provider + " · " + tr("%@ 次回复", row.requests.formatted()) + " · " + row.tokens.formatted() + " tokens")
                    Text(tr("输入 %@ · 输出 %@ · 缓存 %@", row.input.formatted(), row.output.formatted(), row.cache.formatted()))
                        .foregroundStyle(palette.muted)
                    if row.unpriced > 0 {
                        Text(tr("其中 %@ 次缺少价格", row.unpriced.formatted())).foregroundStyle(palette.muted)
                    }
                }
            }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func estimate(_ rows: [ModelUsage]) -> String {
        guard rows.contains(where: { $0.requests > $0.unpriced }) else { return tr("暂无价格") }
        return "≈ " + rows.reduce(0) { $0 + $1.cost }.formatted(.currency(code: "USD").precision(.fractionLength(2...6)))
    }
}
