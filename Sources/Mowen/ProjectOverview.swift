// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

/// Project context stays visible alongside the conversation when space permits.
/// The same controls live in a popover in Mini and in narrow chat columns.
struct ProjectOverview: View {
    let run: ProjectRun
    let busy: Bool
    let changeAvailability: (UUID) -> Void
    let editBot: ((UUID) -> Void)?
    let showTask: (String) -> Void
    @Environment(\.inkPalette) private var p

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !run.tasks.isEmpty {
                    progress
                    InkRule()
                }
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        Text("协作成员").fontWeight(.semibold)
                        Text("\(run.bots.count)").foregroundStyle(p.muted)
                    }
                    ForEach(run.bots) { bot in member(bot) }
                }
                InkRule()
                HStack {
                    Label("\(run.requests)/30", systemImage: "bubble.left.and.text.bubble.right")
                        .accessibilityLabel("模型请求 \(run.requests) 次，上限 30 次").help("模型请求")
                    Spacer()
                    Label("\(run.tools)/60", systemImage: "wrench.and.screwdriver")
                        .accessibilityLabel("工具调用 \(run.tools) 次，上限 60 次").help("工具调用")
                }.font(.callout.monospacedDigit()).foregroundStyle(p.muted)
            }.padding(.horizontal, 18).padding(.vertical, 18)
        }.scrollBounceBehavior(.basedOnSize)
    }

    private var progress: some View {
        let done = run.completedCount
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("任务进度").fontWeight(.semibold)
                Spacer()
                Text("\(done) / \(run.tasks.count)").monospacedDigit().foregroundStyle(p.muted)
            }
            HStack(spacing: 3) {
                ForEach(run.tasks.indices, id: \.self) { index in
                    Capsule().fill(index < done ? p.accent : p.rule).frame(height: 5)
                }
            }.accessibilityHidden(true)
            ForEach(run.tasks) { work in
                Button { showTask(work.id) } label: {
                    HStack(spacing: 8) {
                        ProjectTaskMark(lane: run.lane(work))
                        Text(work.spec.title).lineLimit(1)
                        Spacer(minLength: 0)
                    }.frame(minHeight: 20).contentShape(Rectangle()).navigationHighlight()
                }.buttonStyle(.plain).help(work.spec.title)
            }
        }
    }

    private func member(_ bot: BotProfile) -> some View {
        let status = run.status(bot.id)
        return HStack(spacing: 10) {
            BotAvatar(bot: bot, size: 34, status: status)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(bot.name).fontWeight(.medium)
                    if bot.id == run.lead { Image(systemName: "crown.fill").font(.caption).foregroundStyle(p.accent) }
                }
                Text(status == .idle ? bot.role : status.rawValue).font(.callout).foregroundStyle(p.muted)
            }.lineLimit(1)
            Spacer(minLength: 0)
            Menu {
                if let editBot {
                    Button { editBot(bot.id) } label: {
                        Label("编辑 Bot", systemImage: "pencil")
                    }
                    Divider()
                }
                Text(bot.role)
                Text(bot.modelLabel)
                if let c = bot.capability {
                    if !c.skills.isEmpty { Text(c.skills) }
                    if !c.outputs.isEmpty { Text(c.outputs) }
                    if let bindings = c.bindings, !bindings.isEmpty {
                        Text("技能 · " + bindings.map(\.name).joined(separator: "、"))
                    }
                }
                if run.open && (!busy || run.schema >= 7) && ["working","approval"].contains(run.phase) {
                    Divider()
                    Button(run.away.contains(bot.id) ? "恢复接单" : "暂停接单") { changeAvailability(bot.id) }
                }
            } label: {
                Image(systemName: "ellipsis")
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).tint(p.muted).fixedSize().accessibilityLabel(bot.name + " 的选项")
        }.frame(minHeight: 38)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(bot.name + "，" + bot.role + "，" + status.rawValue)
            .help(bot.name + " · " + status.rawValue + "\n" + bot.modelLabel)
    }
}

struct ProjectTaskMark: View {
    let lane: TeamRun.Lane
    @Environment(\.inkPalette) private var p
    var body: some View {
        switch lane {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(p.dark ? Color.mint : Color(red: 0.08, green: 0.52, blue: 0.38)).accessibilityLabel("已完成")
        case .active: Image(systemName: "circle.lefthalf.filled").foregroundStyle(p.accent).accessibilityLabel("进行中")
        case .pending: Image(systemName: "exclamationmark.circle").foregroundStyle(p.warning).accessibilityLabel("待处理")
        case .waiting: Image(systemName: "circle").foregroundStyle(p.muted).accessibilityLabel("待开始")
        }
    }
}

struct ProjectActivity: View {
    let run: ProjectRun
    let compact: Bool
    @Environment(\.inkPalette) private var p
    @State private var membersOnly = false

    var body: some View {
        let threads = run.live?.threads ?? []
        VStack(alignment: .leading, spacing: compact ? 12 : 18) {
            ForEach(threads.reversed()) { thread in
                ProjectDiscussion(run: run, thread: thread, compact: compact, expanded: thread.id == threads.last?.id)
            }
            HStack(spacing: 8) {
                Text("最近动态").fontWeight(.semibold)
                if !compact && (run.moves > 0 || run.repair) {
                    Text([run.moves > 0 ? "\(run.moves) 次改派" : nil, run.repair ? "1 次返工" : nil]
                        .compactMap { $0 }.joined(separator: " · ")).font(.callout).foregroundStyle(p.muted)
                }
                Spacer()
                Menu {
                    Picker("动态范围", selection: $membersOnly) {
                        Text("全部动态").tag(false)
                        Text("只看成员").tag(true)
                    }
                } label: {
                    Label(membersOnly ? "只看成员" : "全部动态", systemImage: "line.3.horizontal.decrease")
                        .font(.callout).foregroundStyle(membersOnly ? p.accent : p.muted)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).tint(membersOnly ? p.accent : p.muted).fixedSize()
            }
            let entries = run.events.filter { !membersOnly || $0.author != nil }
            if entries.isEmpty { Text("暂无成员发言").foregroundStyle(p.muted) }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(entries.reversed()) { event in
                    eventRow(event, last: event.id == entries.first?.id).id(event.id)
                }
            }
        }
    }

    private func eventRow(_ event: ProjectRun.Log, last: Bool) -> some View {
        let author = run.bot(event.author)
        let size: CGFloat = compact ? 26 : 32
        return HStack(alignment: .top, spacing: 11) {
            Group {
                if let author { BotAvatar(bot: author, size: size) }
                else {
                    Circle().fill(p.muted.opacity(0.65)).frame(width: 6, height: 6)
                        .frame(width: size, height: 19).accessibilityLabel("协作记录")
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                if let author {
                    HStack(spacing: 7) {
                        Text(author.name).fontWeight(.semibold).lineLimit(1)
                        if !compact { Text(author.id == run.lead ? "主理人" : author.role).font(.callout).foregroundStyle(p.muted).lineLimit(1) }
                        Spacer()
                        time(event)
                    }
                    Text(event.text).textSelection(.enabled).lineSpacing(3)
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text(event.text).font(.callout).foregroundStyle(p.muted).textSelection(.enabled).lineSpacing(2)
                        Spacer(minLength: 3)
                        time(event)
                    }.frame(minHeight: 19)
                }
            }
        }.padding(.bottom, compact ? 13 : 17)
            .background(alignment: .leading) {
                if !last {
                    Rectangle().fill(p.rule).frame(width: 1).padding(.leading, size / 2 - 0.5)
                        .padding(.top, author == nil ? 15 : size + 3)
                }
            }
    }

    private func time(_ event: ProjectRun.Log) -> some View {
        HStack(spacing: 8) {
            if event.plan > 0 && !compact { Text("v\(event.plan)") }
            Text(event.at, style: .time)
        }.font(.caption.monospacedDigit()).foregroundStyle(p.muted).fixedSize()
    }
}

private struct ProjectDiscussion: View {
    let run: ProjectRun
    let thread: ProjectRun.Live.Thread
    let compact: Bool
    @State var expanded: Bool
    @Environment(\.inkPalette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 7) {
                    Image(systemName: thread.review ? "eye" : "bubble.left.and.bubble.right").foregroundStyle(p.accent)
                    Text(thread.review ? "任务复核" : "任务咨询").fontWeight(.semibold)
                    Text(thread.task).font(.callout.monospacedDigit()).foregroundStyle(p.muted)
                    Spacer(minLength: 0)
                    Text(thread.progress(in: run))
                        .font(.callout).foregroundStyle(p.muted)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption).foregroundStyle(p.muted)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(expanded ? "已展开" : "已收起")
            if expanded {
                statement(thread.from, text: thread.question)
                let responder = thread.escalated ? run.lead : thread.to
                if let answer = thread.answer { statement(responder, text: answer) }
                else { Text("等待 " + (run.bot(responder)?.name ?? "成员") + " 回复").foregroundStyle(p.muted) }
                if run.schema == 8 { ProjectDecisionProgress(thread: thread, run: run) }
                if let proof = thread.evidence {
                    DisclosureGroup("触发依据") { Text(proof).font(.callout.monospaced()).textSelection(.enabled) }
                }
                ForEach(thread.locations, id: \.task) { receipt in
                    DisclosureGroup("落实位置 · " + receipt.task + " · 第 \(receipt.version) 版") {
                        Text(receipt.excerpt).font(.callout.monospaced()).textSelection(.enabled)
                        if let test = receipt.test { Label(test, systemImage: "checklist") }
                    }
                }
                if !thread.shared.isEmpty {
                    Label("决议可见范围 · " + thread.shared.joined(separator: "、"), systemImage: "arrow.turn.down.right")
                        .font(.callout).foregroundStyle(p.muted)
                }
            } else {
                Text(thread.question).foregroundStyle(p.muted).lineLimit(1)
            }
        }.padding(compact ? 12 : 16).frame(maxWidth: .infinity, alignment: .leading)
            .background(p.paper, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(p.rule))
    }

    private func statement(_ id: UUID, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if let bot = run.bot(id) { BotAvatar(bot: bot, size: compact ? 26 : 31) }
            VStack(alignment: .leading, spacing: 4) {
                Text(run.bot(id)?.name ?? "成员").fontWeight(.medium).lineLimit(1)
                Text(text).lineSpacing(3).textSelection(.enabled)
            }
        }
    }
}
