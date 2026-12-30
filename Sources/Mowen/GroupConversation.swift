// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

// A one-off confirmation (quote, summary, delegation or retry) must not
// become permission to include recent history on a later normal send.
struct GroupSendScope: Equatable {
    let bots: [BotProfile]
    let history: Bool

    init?(_ op: ChatStore.GroupOperation, bots: [BotProfile]) {
        guard case let .send(_, history, nil, false) = op, !bots.isEmpty else { return nil }
        self.bots = bots
        self.history = history
    }
}

extension Draft {
    mutating func followUp(on reply: GroupReply, members: [UUID]) {
        quote = reply.id
        recipients = members.contains(reply.bot.id) ? [reply.bot.id] : []
    }
}

struct GroupConversation: View {
    let store: ChatStore
    let chat: Conversation
    let group: AgentGroup
    let compact: Bool
    @Binding var draft: Draft
    let settings: () -> Void
    let connect: () -> Void
    let editBot: (UUID) -> Void
    @Environment(\.inkPalette) private var palette
    @State private var focused = true
    @State private var showTeam: Bool?
    @Environment(\.historyDestination) private var destination
    @State private var atBottom = true
    @State private var unseen = false
    @State private var marked: UUID?
    @State private var userSent = false
    @State var choosing = false
    @State private var cursor = 0
    @State private var paste: PasteEdit?
    @State private var issue: String?
    @State private var modelDetails: UUID?
    @State private var review: GroupRequest?
    @State private var accepted: GroupSendScope?

    private struct GroupRequest: Identifiable {
        let id = UUID()
        let op: ChatStore.GroupOperation
        let bots: [BotProfile]
        let scope: String
        var exchange: Bool {
            if case .exchange = op { return true }
            return false
        }
    }

    private var members: [BotProfile] {
        let bots = Dictionary((store.library.bots ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return group.config.members.compactMap { bots[$0] }
    }
    private var leader: [BotProfile] { members.filter { $0.id == group.config.lead } }
    private var selected: [BotProfile] {
        let ids = Set(group.config.recipients(draft.recipients))
        return members.filter { ids.contains($0.id) }
    }
    private var running: Bool { store.running(chat.id) }
    private var quote: GroupReply? {
        guard let id = draft.quote else { return nil }
        for turn in group.turns.reversed() {
            if let r = turn.replies.first(where: { $0.id == id && $0.state == .done && !$0.stale }) { return r }
        }
        return nil
    }
    private var invalidQuote: Bool { draft.quote != nil && quote == nil }
    private var scope: String {
        if draft.quote != nil { return invalidQuote ? "引用已失效" : "仅引用此答" }
        return draft.noHistory == true || group.turns.isEmpty ? "仅本次问题" : "最近 6 轮以内"
    }
    private var empty: Bool { draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var inset: CGFloat { compact ? 12 : 24 }

    private func memberStrip(labels: Bool) -> some View {
        HStack(spacing: labels ? 18 : 9) {
            ForEach(members) { bot in
                memberButton(bot, labels: labels)
            }
        }
    }

    private func memberButton(_ bot: BotProfile, labels: Bool) -> some View {
        let status = group.status(of: bot.id)
        let lead = bot.id == group.config.lead
        let hint: String = "点名 \(bot.name) · \(status.rawValue) · \(bot.role) · \(bot.modelLabel)"
        let name = "点名 \(bot.name)" + (lead ? "，主理人" : "")
        return Button { address(bot) } label: {
            HStack(spacing: 7) {
                BotAvatar(bot: bot, size: 38, status: status)
                if labels {
                    memberLabel(bot.name, status: status, lead: lead)
                } else if lead { crown }
            }.contentShape(Rectangle())
        }
        .help(hint)
        .accessibilityLabel(name)
        .accessibilityValue(status.rawValue)
    }

    private func memberLabel(_ name: String, status: BotStatus, lead: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Text(name).fontWeight(.medium).foregroundStyle(palette.ink).lineLimit(1)
                if lead { crown }
            }
            Text(status.rawValue).font(.caption).foregroundStyle(palette.muted)
        }
    }

    private var crown: some View {
        Image(systemName: "crown.fill").font(.caption2).foregroundStyle(palette.accent)
    }

    private var inTeam: Bool { group.teams?.last?.open == true || group.projects?.last?.open == true }
    @State private var legacy = false
    var body: some View {
        content.onChange(of: destination, initial: true) { _, value in
            switch value {
            case .group: showTeam = false
            case .project, .event: legacy = false; showTeam = true
            default: break
            }
        }
    }

    @ViewBuilder private var content: some View {
        if (showTeam ?? inTeam) && (group.teams?.last?.open == true || legacy) {
            TeamView(store: store, chat: chat, group: group, compact: compact, initial: draft.text,
                     settings: settings, close: { showTeam = false; legacy = false })
        } else if showTeam ?? inTeam {
            ProjectTeamView(store: store, chat: chat, group: group, compact: compact, initial: draft.text,
                            settings: settings, close: { showTeam = false }, legacy: { legacy = true }, editBot: editBot, draftSource: $draft.collaboration)
        } else {
            conversation
        }
    }

    private var conversation: some View {
        VStack(spacing: compact ? 6 : 12) {
            if !compact {
                HStack(spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        memberStrip(labels: true)
                        ScrollView(.horizontal, showsIndicators: false) { memberStrip(labels: false) }
                    }
                    Spacer()
                    Button { showTeam = true } label: {
                        Label(inTeam ? "查看协作" : "自主协作", systemImage: "rectangle.3.group")
                            .fontWeight(.medium).foregroundStyle(palette.accent).fixedSize()
                            .padding(.horizontal, 10).frame(height: 29)
                            .background(palette.accent.opacity(0.09), in: Capsule())
                    }.disabled(group.plan != nil || (running && !inTeam))
                    IconControl(symbol: "slider.horizontal.3", title: "群设置", size: 28, action: settings)
                }.buttonStyle(.plain).foregroundStyle(palette.muted).padding(.horizontal, inset).padding(.top, 6)
                InkRule().padding(.horizontal, inset)
            }
            timeline
            if let request = store.approvals[chat.id] {
                ToolApproval(request: request, compact: compact) { allow, choice in
                    store.decide(chat: chat.id, request: request.id, allow: allow, choice: choice)
                }.id(request.id).padding(.horizontal, inset)
            } else if let plan = group.plan {
                GroupPlanView(plan: plan, members: members, compact: compact,
                              cancel: { discard(plan) }, confirm: { confirm(plan, $0) })
                    .id(plan.id).padding(.horizontal, inset)
            } else if inTeam {
                Button("协作期间请在任务看板中操作") { showTeam = true }
            } else {
                composer.padding(.horizontal, inset)
            }
            if let issue {
                HStack {
                    Text(issue).foregroundStyle(.red).textSelection(.enabled)
                    Button("连接模型", action: connect)
                    Button { self.issue = nil } label: { Image(systemName: "xmark") }
                }.font(.caption).padding(.horizontal, inset)
            }
        }
        .padding(.bottom, compact ? 10 : 18)
        .inkSheet(item: $paste, onDismiss: { focused = true }) { PasteEditor(edit: $0, compact: compact) }
        .inkSheet(item: $review) { req in
            VStack(alignment: .leading, spacing: 12) {
                DialogHeading(title: req.exchange ? "成员交流 · 每人一次" : "确认发送范围",
                              symbol: req.exchange ? "bubble.left.and.bubble.right" : "person.2", compact: compact)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("将启动 \(req.bots.count) 个任务，可能分别计费。")
                        if req.exchange {
                            Text("第一位回应最后一位的首答，之后按下面的顺序接话。每人一次，结束即停止。")
                                .font(.callout).foregroundStyle(palette.muted)
                        }
                        ForEach(req.bots) { bot in
                            HStack {
                                BotAvatar(bot: bot, size: compact ? 28 : 36)
                                VStack(alignment: .leading) {
                                    Text(bot.name).fontWeight(.medium)
                                    Text(bot.modelLabel).font(.caption).foregroundStyle(palette.muted)
                                }
                            }
                        }
                        PanelNote(text: req.scope + "。回答在群内可见，内容可能发送给不同服务商。")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: compact ? 240 : 368)
                PanelActions(confirm: req.exchange ? "开始交流" : "发送") { review = nil; execute(req) }
            }
            .padding(InkLayout.panelInset(compact))
            .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth)
        }
        .onChange(of: group.config) {
            review = nil
            if let ids = draft.recipients, !Set(ids).isSubset(of: group.config.members) {
                draft.recipients = []
            }
            accepted = nil
            choosing = false
        }
    }

    private var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: compact ? 14 : 22) {
                    if group.turns.isEmpty && group.plan == nil { welcome }
                    ForEach(group.turns) { turn in
                        Text(verbatim: turn.question).textSelection(.enabled).lineSpacing(3)
                            .padding(.horizontal, 15).padding(.vertical, 11).background(palette.accent.opacity(palette.dark ? 0.15 : 0.08), in: RoundedRectangle(cornerRadius: 16))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .background(marked == turn.id ? palette.accent.opacity(0.10) : .clear)
                            .id(turn.id)
                        ForEach(turn.replies) { reply in
                            if reply.replyTo != nil && reply.id == turn.exchange.first?.id {
                                exchangeHeader(turn).id(turn.id.uuidString + "-exchange")
                            }
                            message(reply, turn: turn, proxy: proxy)
                                .background(marked == reply.id ? palette.accent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 10))
                        }
                        if !compact && turn.id == group.turns.last?.id && turn.canSummarize && !running && group.plan == nil {
                            followUp(turn)
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .onGeometryChange(for: Bool.self) { bounds in
                    guard let view = bounds.bounds(of: .scrollView) else { return true }
                    return bounds.size.height - view.maxY < 26
                } action: { bottom in
                    atBottom = bottom
                    if bottom { unseen = false }
                }
                .padding(.vertical, 10).frame(maxWidth: ChatLayout.column)
                .padding(.horizontal, inset).frame(maxWidth: .infinity)
            }
            .overlay(alignment: .bottom) {
                if !atBottom {
                    Button { proxy.scrollTo("bottom", anchor: .bottom); marked = nil; unseen = false } label: {
                        Label(unseen ? "有新回复" : "回到最新消息", systemImage: "arrow.down")
                            .font(.callout).padding(8).floatingSurface(16)
                    }.buttonStyle(.plain).padding(5)
                }
            }
            .onAppear { if !group.turns.isEmpty { proxy.scrollTo("bottom", anchor: .bottom) } }
            .task(id: destination) {
                guard case let .group(id) = destination else { return }
                marked = id
                await Task.yield()
                if !Task.isCancelled { proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: group.turns.last?.id) { _, id in
                if let id, atBottom || userSent { marked = nil; proxy.scrollTo(id, anchor: .top) }
                else { unseen = true }
                userSent = false
            }
            .onChange(of: group.turns.last?.replies.last?.id) {
                guard let turn = group.turns.last, let last = turn.replies.last else { return }
                guard atBottom else { unseen = true; return }
                if last.summary { proxy.scrollTo(last.id, anchor: .top) }
                else if last.replyTo != nil { proxy.scrollTo(turn.id.uuidString + "-exchange", anchor: .top) }
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            let maxAvatars = compact ? 7 : 8
            HStack(spacing: -4) {
                ForEach(members.prefix(maxAvatars)) { bot in
                    BotAvatar(bot: bot, size: compact ? 32 : 48)
                        .overlay(Circle().stroke(palette.canvas, lineWidth: 2))
                }
                if members.count > maxAvatars {
                    Text("+\(members.count - maxAvatars)").font(.caption.weight(.medium))
                        .foregroundStyle(palette.muted).padding(.leading, 10)
                }
            }
            if !compact {
                Text(chat.title).font(.inkTitle(22))
            }
            if !group.config.goal.isEmpty {
                Text(group.config.goal).multilineTextAlignment(.center).foregroundStyle(palette.muted)
            }
            if !compact {
                ForEach(members) { bot in
                    Button { address(bot) } label: {
                        HStack {
                            Text("@" + bot.name).foregroundStyle(palette.accent)
                            Text(bot.role).lineLimit(1)
                            Spacer()
                            Text(bot.service.model).foregroundStyle(palette.muted).lineLimit(1)
                        }.padding(.horizontal, 12).frame(height: 36).navigationHighlight()
                    }.buttonStyle(.plain)
                }
            }
        }.frame(maxWidth: 420).frame(maxWidth: .infinity).padding(.top, compact ? 0 : 34)
    }

    private func followUp(_ turn: GroupTurn) -> some View {
        let eligible = turn.speakers
        let speakers = turn.exchangeSpeakers(draft.recipients)
        return HStack(spacing: 20) {
            if eligible.count >= 2 && speakers.isEmpty {
                Text(eligible.count == 2 ? "点名两位已回答成员交流" : "点名 2 至 \(min(5, eligible.count)) 位已回答成员交流")
                    .font(.caption).foregroundStyle(palette.muted)
            }
            if speakers.count >= 2 && speakers.allSatisfy(members.contains) {
                Button {
                    review = GroupRequest(op: .exchange(turn.id), bots: speakers,
                                          scope: "仅发送原问题、本轮成功的首答和已完成的回应。交流时不使用工具")
                } label: {
                    Label("成员交流 · \(speakers.count) 个任务", systemImage: "bubble.left.and.bubble.right")
                }.help("依次交流，每人一次，不会自动追加任务")
            }
            Button {
                request(.summary(turn.id), leader, "仅原问题和本轮已完成的回答与回应")
            } label: {
                Label("主理人汇总 · 1 个任务", systemImage: "arrow.triangle.merge")
            }
        }.buttonStyle(.plain).font(.callout).foregroundStyle(palette.accent)
            .padding(.leading, 46)
    }

    private func exchangeHeader(_ turn: GroupTurn) -> some View {
        let replies = turn.exchange
        let active = replies.contains(where: \.active)
        let done = replies.filter { $0.state == .done }.count
        return HStack(spacing: 8) {
            Label(active ? "成员交流" : "交流结束", systemImage: "bubble.left.and.bubble.right")
                .fontWeight(.medium)
            Text("\(done)/\(replies.count) 已回应").foregroundStyle(palette.muted)
            InkRule()
            if active {
                Button("停止交流") { store.stop(chat.id) }.buttonStyle(.plain).foregroundStyle(palette.accent)
            } else if !compact {
                Text("本轮不再自动发言").foregroundStyle(palette.muted)
            }
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    private func summarySources(_ turn: GroupTurn) -> String {
        let completed = turn.answers.filter { $0.state == .done }
        let absent = turn.answers.filter { $0.state != .done }
        let count = turn.exchange.filter { $0.state == .done }.count
        var text = "来自 " + completed.map(\.bot.name).joined(separator: "、")
        if !absent.isEmpty { text += " · 未含 " + absent.map(\.bot.name).joined(separator: "、") }
        if count > 0 { text += " · 含 \(count) 条回应" }
        return text
    }

    private func message(_ r: GroupReply, turn: GroupTurn, proxy: ScrollViewProxy) -> some View {
        let parent = r.replyTo.flatMap { id in turn.replies.first { $0.id == id } }
        return HStack(alignment: .top, spacing: 10) {
            BotAvatar(bot: r.bot, size: compact ? 28 : 36,
                      status: r.active ? group.status(of: r.bot.id) : nil).help(r.bot.modelLabel)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(r.bot.name).fontWeight(.semibold).lineLimit(1).help(r.bot.modelLabel)
                    if r.summary { Text(r.stale ? "汇总 · 已过期" : "汇总").foregroundStyle(palette.accent) }
                    else if let parent {
                        Text("回应 " + parent.bot.name).lineLimit(1).foregroundStyle(palette.accent)
                    }
                    else if !compact { Text(r.bot.role).font(.callout).foregroundStyle(palette.muted).lineLimit(1) }
                    Button { modelDetails = r.id } label: {
                        Image(systemName: "info.circle").foregroundStyle(palette.muted)
                    }.help(r.bot.modelLabel).accessibilityLabel("查看模型")
                    .popover(isPresented: Binding(get: { modelDetails == r.id }, set: { if !$0 { modelDetails = nil } })) {
                        Text(r.bot.modelLabel).textSelection(.enabled).padding(14)
                    }
                    Spacer(minLength: 2)
                    if r.active {
                        if !r.text.isEmpty {
                            Text(group.status(of: r.bot.id).rawValue).font(.caption).foregroundStyle(palette.muted)
                        }
                        Button("停止") { runLocal(.stop(r.id)) }
                    } else if r.state == .done && !r.stale && group.plan == nil {
                        Button("追问") {
                            draft.followUp(on: r, members: group.config.members)
                            choosing = draft.recipients?.isEmpty == true
                            cursor = 0
                            focused = true
                        }
                    } else if r.replyTo == nil && !r.stale && !running && turn.id == group.turns.last?.id && group.plan == nil {
                        Button("重试") { request(.retry(r.id), [r.bot], "重用原问题和当时的上下文") }
                    }
                }.buttonStyle(.plain).font(.callout)
                if r.summary {
                    if !r.stale {
                        Text(verbatim: summarySources(turn)).font(.caption).foregroundStyle(palette.muted)
                    }
                } else if let parent, r.state != .queued {
                    Button { proxy.scrollTo(parent.id, anchor: .top) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrowshape.turn.up.left.fill")
                            Text(verbatim: parent.text).lineLimit(1).truncationMode(.tail)
                        }.font(.callout).foregroundStyle(palette.muted)
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(palette.bubble, in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain).help("查看" + parent.bot.name + "的原文")
                } else if !r.task.isEmpty { Text(r.task).font(.callout).foregroundStyle(palette.muted) }
                if !r.text.isEmpty { MessageMarkdown(text: r.text, compact: compact, streaming: r.active) }
                if r.active && r.text.isEmpty {
                    Text(group.status(of: r.bot.id).rawValue + "…").foregroundStyle(palette.muted)
                } else if let error = r.error { Text(error).foregroundStyle(.red) }
                else if r.state == .stopped { Text("已停止").foregroundStyle(palette.muted) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).id(r.id)
    }

    private var composer: some View {
        let targets = selected
        return VStack(alignment: .leading, spacing: 8) {
            if choosing { memberChoices }
            if draft.quote != nil {
                HStack {
                    if let quote {
                        Text(verbatim: "引用 " + quote.bot.name + " · " + quote.text.prefix(120)).lineLimit(1)
                    } else {
                        Text("引用已失效，请移除或重新选择。").foregroundStyle(palette.warning)
                    }
                    Spacer()
                    Button {
                        draft.quote = nil
                        draft.noHistory = true
                    } label: { Image(systemName: "xmark.circle") }.help("移除引用，仅发送本次问题")
                }.buttonStyle(.plain).font(.caption).foregroundStyle(palette.muted)
            }
            ComposerEditor(draft: $draft, focused: $focused, compact: compact, condensed: false, palette: palette,
                           pasteboard: { .general }, addFiles: { _ in issue = "群聊暂只支持文字。" },
                           addImage: { _ in issue = "群聊暂只支持文字。" }, open: { paste = $0 },
                           navigate: navigate, submit: { _ in
                               if choosing {
                                   if members.indices.contains(cursor) { toggle(members[cursor]); choosing = false }
                               } else { send(false) }
                           }, mention: { choosing.toggle(); cursor = 0 })
                .frame(height: compact ? 40 : 58)
                .overlay(alignment: .topLeading) {
                    if draft.text.isEmpty {
                        Text("输入问题，按 @ 点名成员").foregroundStyle(palette.muted)
                            .padding(4).allowsHitTesting(false)
                    }
                }
            HStack(spacing: compact ? 6 : 12) {
                Button { choosing.toggle(); cursor = 0; focused = true } label: {
                    Text(targets.isEmpty ? "@ 选择成员" : targets.count == members.count && members.count > 1 ?
                         "@ 全员" : "@ " + targets.map(\.name).joined(separator: "、"))
                        .lineLimit(1).foregroundStyle(palette.accent)
                }.help("选择成员")
                if !compact && members.count > 1 {
                    Button { send(true) } label: {
                        Label("主理人分工", systemImage: "arrow.triangle.branch")
                    }.help("先请主理人拟定分工，增加一个任务").disabled(empty || running || invalidQuote)
                }
                Spacer(minLength: 0)
                Menu {
                    Button("最近 6 轮以内") { draft.noHistory = false; draft.quote = nil }
                    Button("仅本次问题") { draft.noHistory = true; draft.quote = nil }
                } label: {
                    if compact { Image(systemName: "clock") } else { Text(scope) }
                }.fixedSize().help(scope)
                if (!compact && !targets.isEmpty) || targets.count > 1 {
                    Text("\(targets.count) 个任务").font(.caption).foregroundStyle(palette.muted)
                }
                Button { if running { store.stop(chat.id) } else { send(false) } } label: {
                    Image(systemName: running ? "stop.fill" : "arrow.up").fontWeight(.bold)
                        .frame(width: 30, height: 30).background(palette.fill, in: Circle()).foregroundStyle(.white)
                }.disabled(!running && (empty || targets.isEmpty || invalidQuote)).help(running ? "停止整轮" : "发送")
            }.buttonStyle(.plain)
        }
        .padding(compact ? 9 : 14).inkSurface()
        .frame(maxWidth: ChatLayout.column)
    }

    private var memberChoices: some View {
        let choices = members
        let ids = Set(draft.recipients ?? [])
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(draft.recipients == nil ? (group.config.all ? "默认发给全员" : "默认发给主理人") : "已选 \(ids.count) 人")
                    .font(.callout.weight(.medium)).lineLimit(1)
                Spacer()
                Button("默认") { draft.recipients = nil; choosing = false }
                Button("全员") { draft.recipients = choices.map(\.id); choosing = false }
                Button("完成") { choosing = false }.foregroundStyle(palette.accent)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(choices.enumerated()), id: \.element.id) { i, b in
                            let status = group.status(of: b.id)
                            Button { toggle(b) } label: {
                                HStack {
                                    BotAvatar(bot: b, size: 26, status: status)
                                    Text(b.name).lineLimit(1).layoutPriority(1)
                                    if !compact { Text(b.role).foregroundStyle(palette.muted).lineLimit(1) }
                                    Spacer(minLength: 3)
                                    Text(status.rawValue).font(.caption).foregroundStyle(palette.muted).fixedSize()
                                    Image(systemName: ids.contains(b.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(ids.contains(b.id) ? palette.accent : palette.muted)
                                }.padding(.horizontal, 5).frame(height: 34).contentShape(Rectangle())
                                    .background(cursor == i ? palette.bubble : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            }.id(i).accessibilityAddTraits(ids.contains(b.id) ? .isSelected : [])
                        }
                    }
                }.frame(height: min(CGFloat(choices.count) * 37, compact ? 111 : 222))
                    .onChange(of: cursor) { proxy.scrollTo(cursor) }
            }
        }.buttonStyle(.plain)
    }

    private func navigate(_ key: KeyEquivalent) -> Bool {
        guard choosing, !members.isEmpty else { return false }
        if key == .escape { choosing = false }
        else { cursor = (cursor + (key == .upArrow ? -1 : 1) + members.count) % members.count }
        return true
    }

    private func toggle(_ b: BotProfile) {
        var ids = draft.recipients ?? []
        if ids.contains(b.id) { ids.removeAll { $0 == b.id } } else { ids.append(b.id) }
        draft.recipients = ids
    }

    private func address(_ b: BotProfile) {
        draft.recipients = [b.id]
        choosing = false
        focused = true
    }

    private func send(_ plan: Bool) {
        guard !empty, !running, !invalidQuote, plan ? members.count > 1 : !selected.isEmpty else { return }
        let history = draft.quote == nil && draft.noHistory != true && !group.turns.isEmpty
        request(.send(draft.text, history: history, quote: draft.quote, plan: plan),
                plan ? leader : selected, plan ? "拟定分工，" + scope : scope)
    }

    private func confirm(_ plan: GroupTurn, _ tasks: [GroupAssignment]) {
        request(.confirm(plan.id, tasks), members.filter { b in tasks.contains { $0.botID == b.id } }, "按确认分工和原上下文发送")
    }

    private func discard(_ plan: GroupTurn) {
        if running { store.stop(chat.id) }
        if draft.text != plan.question {
            draft.text = plan.question
            draft.foldedPastes = nil
        }
        runLocal(.discard(plan.id))
    }

    private func runLocal(_ op: ChatStore.GroupOperation) {
        do { try store.performGroup(op, chat: chat.id) } catch { issue = error.localizedDescription }
    }

    private func request(_ op: ChatStore.GroupOperation, _ bots: [BotProfile], _ scope: String) {
        let req = GroupRequest(op: op, bots: bots, scope: scope)
        if let accepted, accepted == GroupSendScope(op, bots: bots) { execute(req) }
        else { review = req }
    }

    private func execute(_ req: GroupRequest) {
        do {
            let access = VerifiedModels(store)
            guard try store.performGroup(req.op, chat: chat.id, recipients: req.bots,
                                         credential: { try access.credential(for: $0) }) else { return }
            accepted = GroupSendScope(req.op, bots: req.bots)
            choosing = false
            issue = nil
            switch req.op {
            case .send(_, _, _, false), .confirm:
                userSent = true
                draft = Draft(collaboration: draft.collaboration)
            default: break
            }
        } catch { issue = error.localizedDescription }
    }
}

private struct GroupPlanView: View {
    let plan: GroupTurn
    let members: [BotProfile]
    let compact: Bool
    let cancel: () -> Void
    let confirm: ([GroupAssignment]) -> Void
    @State private var tasks: [GroupAssignment] = []
    @State private var omitted = Set<UUID>()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let remaining = tasks.filter { !omitted.contains($0.id) }
            HStack {
                Text("主理人分工").fontWeight(.semibold)
                Spacer()
                Button("返回编辑", action: cancel)
                if !tasks.isEmpty {
                    Button("启动 \(remaining.count) 个任务") { confirm(remaining) }
                        .disabled(remaining.isEmpty || remaining.contains { $0.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                }
            }
            Text(plan.question).lineLimit(2)
            if let reply = plan.replies.first, tasks.isEmpty {
                Text(reply.error ?? (reply.active ? "正在拟定分工…" : "已中断，请返回编辑。"))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach($tasks) { $task in
                            Toggle(members.first { $0.id == task.botID }?.name ?? "成员", isOn: Binding(
                                get: { !omitted.contains(task.botID) },
                                set: { if $0 { omitted.remove(task.botID) } else { omitted.insert(task.botID) } }))
                            TextField("任务", text: $task.instruction, axis: .vertical)
                                .lineLimit(2...5).disabled(omitted.contains(task.botID))
                        }
                    }
                }.frame(maxHeight: compact ? 120 : 228)
            }
        }.padding(12).inkSurface()
        .onChange(of: plan.tasks, initial: true) { tasks = plan.tasks }
    }
}
