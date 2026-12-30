// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

extension ProjectRun {
    var headline: String {
        if paused {
            let count = attempts.filter { $0.end == nil }.count
            if count > 0 { return "正在暂停 · \(count) 项在途" }
            return issue == nil ? "已暂停 · 在途 0" : "需要处理"
        }
        if phase == "diagnosing" { return "主理人定位失败原因" }
        switch phase {
        case "prepare": return "核对输入材料"
        case "planning": return (bot(speaker)?.name ?? "主理人") + " 正在梳理任务"
        case "approval": return "待确认分工"
        case "working": return "协作进行中"
        case "assemble": return "核对交付物"
        case "verify": return blockedChecks ? "验证受阻" : "待批准验证"
        case "testing": return "隔离验证中"
        case "failed": return reviewReturned ? "主理人退回" : "验证未通过"
        case "reviewing": return "主理人审查中"
        case "ready": return needsReview ? "需人工审查" : "待你验收"
        case "checking": return "复核交付版本"
        case "accepted": return "已验收"
        case "stopped": return "已停止"
        default: return "等待处理"
        }
    }

    var reviewReturned: Bool { phase == "failed" && candidate?.review?.verdict == "changes" }
    var needsReview: Bool { schema >= 8 && phase == "ready" && candidate?.review == nil }

    func isFrozen(_ task: Work) -> Bool {
        live?.frozen[task.spec.path] != nil
    }

    var lockedSizeFailure: Bool {
        guard phase == "failed", let live else { return false }
        return tasks.contains { live.frozen[$0.spec.path] != nil && sizeFailure($0) != nil }
    }

    var blockedChecks: Bool {
        schema >= 8 && live?.checks.contains { $0.plan == plan && $0.state == "blocked" } == true
    }

    var checkHeadline: String {
        if candidate?.passed == false { return "检查失败" }
        if blockedChecks { return "必测项尚未完成" }
        guard let passed = candidate?.passed else { return phase == "testing" ? "自动检查中" : "未自动验证" }
        guard passed else { return "检查失败" }
        if schema >= 8, live?.options.ios == true || test.hasSuffix("Checks.swift") { return "自动检查通过" }
        if schema >= 7 && test.hasSuffix(".swift") { return live?.options.ios == true ? "目标编译通过" : "语法预检通过" }
        return "隔离测试通过"
    }

    func status(_ id: UUID) -> BotStatus {
        if !open { return .idle }
        if let job = attempts.last(where: { $0.owner == id && $0.end == nil }) {
            switch job.kind {
            case "inspect": return .reviewing
            case "reply","mediate": return .responding
            case "route","forecast": return .planning
            default: return .busy
            }
        }
        if tasks.contains(where: { $0.owner == id && $0.state == "decision" }) { return .reviewing }
        if away.contains(id) { return .unavailable }
        if schema >= 7 && tasks.contains(where: { $0.owner == id && $0.state == "asking" }) { return .awaitingReply }
        if schema >= 7 && tasks.contains(where: { $0.owner == id && ["asking","held","active","screening"].contains($0.state) }) { return .queued }
        if phase == "diagnosing", id == lead { return .thinking }
        if paused { return .idle }
        if phase == "planning", id == speaker { return .thinking }
        if phase == "reviewing", id == lead { return .summarizing }
        if tasks.contains(where: { $0.owner == id && $0.state == "active" }) { return .busy }
        if tasks.contains(where: { $0.owner == id && $0.state == "failed" }) { return .failed }
        if id == lead, ["approval","ready"].contains(phase) { return .reviewing }
        if phase == "working", tasks.contains(where: { $0.owner == id && $0.state == "waiting" }) { return .queued }
        return .idle
    }

    var scope: String {
        if input.directory.isEmpty { return "独立交付空间" }
        if input.base.isEmpty { return "隔离目录 · 仅选定材料" }
        return "Git · " + String(input.base.prefix(9))
    }
}

struct ProjectTeamView: View {
    let store: ChatStore
    let chat: Conversation
    let group: AgentGroup
    let compact: Bool
    let initial: String
    let settings, close, legacy: () -> Void
    let editBot: (UUID) -> Void
    @Environment(\.inkPalette) private var p
    var draftSource: Binding<CollaborationDraft?> = .constant(nil)
    private var savedDraft: CollaborationDraft? {
        get { draftSource.wrappedValue }
        nonmutating set { draftSource.wrappedValue = newValue }
    }
    @State private var draftLoaded = false
    @State var tab = 0
    @Environment(\.historyDestination) private var destination
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var jump: String?
    @State private var goal = ""
    @State private var paths = ""
    @State private var supplement = ""
    @State private var editing = false
    @State private var selected: String?
    @State private var history: UUID?
    @State private var creating = false
    @State private var approve = false
    @State private var options = ProjectOptions()
    @State private var lineRanges = [String:String]()
    @State private var auto = false
    @State private var stop = false
    @State private var issue: String?
    @State private var accept = false
    @State private var showOverview = false
    @State private var integrating = false
    @State private var preview: ProjectRun.Candidate?

    private var latest: ProjectRun? { group.projects?.last }
    private var run: ProjectRun? {
        if creating { return nil }
        guard let history else { return latest }
        return group.projects?.first { $0.id == history } ?? latest
    }
    private var busy: Bool { store.running(chat.id) }
    private var members: [BotProfile] {
        let byID = Dictionary(uniqueKeysWithValues: (store.library.bots ?? []).map { ($0.id,$0) })
        return group.config.members.compactMap { byID[$0] }
    }
    private var project: LocalProject? { store.library.projects.first { $0.id == chat.project } }
    private let columns = ["待开始","进行中","待处理","已完成"]
    private var pendingDraft: CollaborationDraft {
        if let run {
            return CollaborationDraft(supplement: supplement, run: run.id)
        }
        return CollaborationDraft(goal: goal, paths: paths)
    }
    private var inputs: [String] { paths.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 9) {
            navigation
            if let r = run {
                if compact { MiniProjectStatus(run: r) } else { workspace(r) }
                if editing && r.open {
                    HStack {
                        TextField(r.lockedSizeFailure ? "说明如何调整测试文件" : "补充目标、澄清问题或调整任务", text: $supplement, axis: .vertical).lineLimit(1...4)
                        Button("取消") { editing = false }
                        Button("提交") { send("amend") }.disabled(supplement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || supplement.unicodeScalars.count > 2000)
                    }
                }
                if compact {
                    HStack {
                        if r.open && r.amendment == nil && !["prepare","testing","checking"].contains(r.phase) && !(busy && r.phase == "planning") {
                            Button("补充要求") { editing.toggle() }
                        }
                        Spacer()
                        if busy && r.open { Button(r.paused ? "正在暂停" : "暂停") { send("pause") }.disabled(r.paused) }
                        else if r.recovery == .resume { primary("继续", "resume") }
                    }
                } else { actions(r) }
            } else { setup }
            if let issue { Text(issue).foregroundStyle(p.warning).textSelection(.enabled) }
        }
        .padding(.horizontal,compact ? 10 : 22).padding(.vertical,10).foregroundStyle(p.ink)
        .disclosureGroupStyle(InkDisclosureStyle())
        .onAppear {
            if !draftLoaded {
                if let savedDraft, savedDraft.matches(nil) {
                    goal = savedDraft.goal
                    paths = savedDraft.paths
                    creating = latest != nil && latest?.open == false
                } else if let savedDraft, savedDraft.matches(run?.id), run?.open == true {
                    supplement = savedDraft.supplement
                    editing = true
                } else if goal.isEmpty { goal = initial }
                draftLoaded = true
            }
            if tab == 0, let run, run.schema >= 7 && ["ready", "verify", "failed"].contains(run.phase) {
                tab = 3
            }
        }
        .onChange(of: pendingDraft) { old, value in
            guard draftLoaded, old.run == value.run, run == nil || run?.open == true else { return }
            savedDraft = value.empty ? nil : value
        }
        .onChange(of: destination, initial: true) { _, target in
            switch target {
            case .project(let id, let task):
                creating = false; history = id; tab = 0; selected = task; jump = task
            case .event(let id, _):
                creating = false; history = id; tab = 1
            default: break
            }
        }
        .sheet(isPresented: $approve) { if let run { permissions(run) } }
        .sheet(isPresented: $integrating) {
            if let run {
                DeliverySheet(store: store, chat: chat, run: run, project: project)
            }
        }
        .sheet(item: $preview) { candidate in
            VStack(spacing: 10) {
                HStack {
                    Text("离线预览 · v" + String(candidate.plan)).font(.headline)
                    Spacer()
                    Button("关闭") { preview = nil }.keyboardShortcut(.cancelAction)
                }
                SnapshotPreview(snapshot: candidate.files)
            }.padding(14).frame(width: compact ? 360 : 840, height: compact ? 480 : 620)
        }
        .alert("停止协作？", isPresented: $stop) {
            Button("取消", role: .cancel) {}
            Button("停止", role: .destructive) { send("stop") }
        } message: { Text("取消正在执行和排队的工作。已生成的文件及记录会保留。") }
        .alert("验收计划 v\(run?.plan ?? 0) 的交付物？", isPresented: $accept) {
            Button("取消", role: .cancel) {}
            Button("确认验收") { send("accept") }
        } message: {
            if run?.needsReview == true { Text("请确认已人工核对主理人意见和所有交付项。") }
            Text((run?.candidate?.passed == true ? "已执行所列检查。" : "尚无自动验证通过的证据，请先人工核对。") + "验收不会写回主目录或对外发布。")
        }
    }

    private var setup: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                Label(project?.name ?? "独立群聊", systemImage: project == nil ? "person.3" : "folder")
                    .font(.callout).foregroundStyle(p.muted)
                Text("这次要交付什么？").font(.inkTitle(compact ? 18 : 24))
                TextField("描述你的需求、期望结果和限制", text: $goal, axis: .vertical)
                    .lineLimit(3...9).textFieldStyle(.plain).padding(16).inkSurface(14)
                if let project {
                    TextField("可选材料，每行一个相对路径，例如 Sources/App.swift", text: $paths, axis: .vertical)
                        .lineLimit(2...5).inkField()
                    Text(project.trusted ? "规划时主理人读取全部选定文本，合计最多 44 KB。执行前可逐项选择材料，负责人和获准接手者还会收到直接依赖的成果。Git 项目只读已提交版本。请勿选择敏感文件。" : "请先在项目设置中信任此目录。")
                        .font(.caption).foregroundStyle(project.trusted ? p.muted : p.warning)
                }
                Divider()
                HStack {
                    Text("成员池 · \(members.count)").font(.headline)
                    Spacer()
                    Button("调整成员", action: settings)
                }
                ForEach(members) { b in
                    HStack(spacing: 10) {
                        BotAvatar(bot: b, size: 36, status: .idle)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(b.name).fontWeight(.medium)
                                if b.id == group.config.lead { Label("主理人", systemImage: "crown.fill").foregroundStyle(p.accent).font(.caption) }
                                if b.capability?.available == false { Text("暂停接单").font(.caption) }
                            }
                            Text(b.capability?.skills.isEmpty == false ? b.capability!.skills : b.role).font(.callout)
                            if let pins = b.capability?.bindings, !pins.isEmpty {
                                Label(pins.map(\.name).joined(separator: " · "), systemImage: "books.vertical").font(.caption)
                            }
                            Text(b.modelLabel).font(.caption).foregroundStyle(p.muted)
                        }
                    }
                }
                Text("主理人可向本群成员定向提问，共享目标、能力和技能简介。确认分工后才加载选中技能、生成文件。").font(.callout)
                Text("并行 2 项 · 讨论 12 次 · 每人 3 次 · 追问 3 跳\n模型请求 30 次 · 工具 60 次 · 每步最多 10 分钟").font(.caption).foregroundStyle(p.muted)
                HStack {
                    if latest != nil { Button("返回记录") { creating = false } }
                    Spacer()
                    Button("交给主理人", systemImage: "arrow.up.circle.fill") { send("propose") }
                        .buttonStyle(DialogButtonStyle(kind: .primary))
                        .disabled(goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || project?.trusted == false || busy)
                }
            }.padding(5).frame(maxWidth: 630)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var navigation: some View {
        HStack(spacing: compact ? 6 : 10) {
            IconControl(symbol: "chevron.left", title: "返回群聊", size: 27, action: close)
            if let r = run {
                Text(compact ? "自主协作" : chat.title).font(.inkTitle(compact ? 15 : 18)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader).help(r.goal)
            } else { Text("自主协作").font(.inkTitle(17)) }
            Spacer(minLength: 0)
            if !compact, let candidate = run?.candidate, candidate.files["index.html"] != nil {
                IconControl(symbol: "safari", title: "本地预览") { preview = candidate }
            }
            if let run {
                Menu {
                    ForEach((group.projects ?? []).reversed()) { item in
                        Button(String(item.goal.prefix(22)) + " · " + item.headline) {
                            history = item.id; selected = nil; tab = 0; editing = false; issue = nil
                        }
                    }
                    if group.teams?.isEmpty == false { Button("查看旧版协作", action: legacy) }
                } label: {
                    HStack(spacing: 5) {
                        Text((compact ? "v" : "计划 v") + String(run.plan))
                        Image(systemName: "chevron.down").font(.caption2)
                    }.foregroundStyle(p.muted).padding(.horizontal, 6).frame(height: 27).navigationHighlight()
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).tint(p.muted).fixedSize().help("切换协作记录")
            } else if group.teams?.isEmpty == false { Button("旧版记录", action: legacy) }
            IconControl(symbol: "slider.horizontal.3", title: "群设置", size: 27, action: settings)
        }
    }

    private func workspace(_ r: ProjectRun) -> some View {
        GeometryReader { geo in
            let split = !compact && geo.size.width >= 690 && tab != 2
            let side: CGFloat = min(236, max(200, geo.size.width * 0.275))
            let width = geo.size.width - (split ? side + 21 : 0)
            VStack(spacing: 0) {
                sections(r, split: split, width: geo.size.width)
                InkRule()
                HStack(alignment: .top, spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: compact ? 10 : 16) {
                                if let issue = r.issue ?? (r.needsReview ? "此版本没有结构化审查结论，请人工核对主理人意见和检查结果。" : nil) {
                                    Label(issue, systemImage: "exclamationmark.circle")
                                        .foregroundStyle(p.warning).textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(p.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                                }
                                if r.schema >= 7 && r.phase == "working" {
                                    if r.schema >= 8 { ProjectRisks(run: r) }
                                    proposals(r)
                                }
                                if tab == 0 { plan(r) }
                                if tab == 1 { ProjectActivity(run: r, compact: compact) }
                                if tab == 2 { board(r, width: width) }
                                if tab == 3 { delivery(r) }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, compact ? 12 : 20)
                        }.id("\(r.id)-\(tab)")
                        .task(id: destination) {
                            if tab == 1, case let .event(id, event) = destination, id == r.id {
                                await Task.yield()
                                if !Task.isCancelled { proxy.scrollTo(event, anchor: .center) }
                            }
                        }
                        .task(id: jump) {
                            guard let jump, tab == 0 else { return }
                            await Task.yield()
                            guard self.jump == jump, !Task.isCancelled else { return }
                            proxy.scrollTo(jump, anchor: .top)
                            self.jump = nil
                        }
                    }.frame(width: max(0, width))
                    if split {
                        Spacer().frame(width: 20)
                        Rectangle().fill(p.rule).frame(width: 1)
                        overview(r).frame(width: side)
                    }
                }
            }
        }
    }

    var memberEditor: ((UUID) -> Void)? {
        guard !compact else { return nil }
        return { id in
            showOverview = false
            editBot(id)
        }
    }

    private func overview(_ r: ProjectRun) -> some View {
        ProjectOverview(run: r, busy: busy, changeAvailability: { send("away", owner: $0) },
                        editBot: memberEditor) {
            showOverview = false
            selected = $0
            jump = $0
            tab = 0
        }
    }

    private func sections(_ r: ProjectRun, split: Bool, width: CGFloat) -> some View {
        let small = compact || width < 530
        let names = small ? ["分工","动态","看板","交付"] : ["任务分工","群聊动态","任务看板","交付验收"]
        let icons = ["list.bullet","bubble.left.and.bubble.right","rectangle.split.3x1","shippingbox"]
        return HStack(spacing: small ? 0 : 22) {
            ForEach(names.indices, id: \.self) { index in
                Button { tab = index } label: {
                    HStack(spacing: 6) {
                        if !small { Image(systemName: icons[index]).accessibilityHidden(true) }
                        Text(names[index]).fontWeight(tab == index ? .semibold : .regular)
                        if tab != index && ((index == 3 && ["ready","verify","failed"].contains(r.phase)) || (index == 0 && r.phase == "approval")) {
                            Image(systemName: r.phase == "failed" ? "exclamationmark.circle.fill" : "circle.fill")
                                .font(.system(size: r.phase == "failed" ? 11 : 7))
                                .foregroundStyle(r.phase == "failed" ? p.warning : p.accent)
                                .accessibilityLabel(r.headline)
                        }
                    }.foregroundStyle(tab == index ? p.accent : p.muted)
                        .frame(minWidth: small ? 42 : 0, minHeight: compact ? 31 : 38)
                        .overlay(alignment: .bottom) {
                            if tab == index { Capsule().fill(p.accent).frame(height: 2) }
                        }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(tab == index ? .isSelected : [])
            }
            Spacer(minLength: 0)
            if !split {
                Button { showOverview.toggle() } label: {
                    HStack(spacing: 6) {
                        HStack(spacing: -7) {
                            ForEach(r.bots.prefix(3)) { bot in
                                BotAvatar(bot: bot, size: 23).overlay(Circle().stroke(p.canvas, lineWidth: 1.5))
                            }
                        }
                        Text("\(r.completedCount)/\(r.tasks.count)").monospacedDigit()
                    }.font(.callout).foregroundStyle(p.muted)
                }.buttonStyle(.plain).help("任务进度与协作成员").accessibilityLabel("任务进度与协作成员")
                    .popover(isPresented: $showOverview) { overview(r).frame(width: 238,height: 335).foregroundStyle(p.ink) }
            }
        }
    }

    @ViewBuilder private func plan(_ r: ProjectRun) -> some View {
        Text(r.goal).font(.body).textSelection(.enabled).lineSpacing(3)
        if !r.summary.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                if let bot = r.bot(r.lead) { BotAvatar(bot: bot, size: 33) }
                VStack(alignment: .leading, spacing: 3) {
                    Text((r.bot(r.lead)?.name ?? "") + " · 主理人").fontWeight(.medium).foregroundStyle(p.accent)
                    Text(r.summary).font(.callout).textSelection(.enabled)
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(p.bubble, in: RoundedRectangle(cornerRadius: 12))
        }
        if let old = r.history.last, old.plan > 0 {
            planChanges(r, old: old)
        }
        ForEach(r.tasks) { t in
            row(r,t).id(t.id)
            if selected == t.id { detail(r,t) }
            InkRule()
        }
    }

    private func planChanges(_ r: ProjectRun, old: ProjectRun.Revision) -> some View {
        let previous = Set(old.tasks.map(\.id))
        let added = r.tasks.filter { !previous.contains($0.id) }
        return DisclosureGroup("查看 v\(old.plan) → v\(r.plan) 的变更") {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(old.tasks) { task in
                    taskChange(task, in: r)
                }
                ForEach(added) { t in
                    Text(verbatim: "\(t.id)  新增 · \(t.spec.title)")
                }
            }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func taskChange(_ t: ProjectRun.Work, in r: ProjectRun) -> some View {
        let next = r.tasks.first { $0.id == t.id }
        let unchanged = next?.version == t.version
        let change: String = next == nil ? "已移除" : (unchanged ? "沿用" : "已调整")
        Text(verbatim: "\(t.id)  \(change) · \(t.spec.title)")
        if !unchanged {
            let owner = r.bot(t.owner)?.name ?? "待定"
            Text(verbatim: "\(owner) · \(t.spec.instruction)").foregroundStyle(p.muted)
        }
    }

    private func row(_ r: ProjectRun, _ t: ProjectRun.Work) -> some View {
        HStack(spacing: 10) {
            Button { select(t) } label: {
                HStack {
                    ProjectTaskMark(lane: r.lane(t))
                    Text(t.id).font(.callout.monospacedDigit()).foregroundStyle(p.muted)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(t.spec.title).fontWeight(.medium).multilineTextAlignment(.leading)
                        Text(t.reason).font(.caption).foregroundStyle(p.muted).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    Image(systemName: selected == t.id ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(p.muted)
                }
            }.buttonStyle(.plain)
            Spacer()
            if !compact && !t.spec.deps.isEmpty { Text(dependency(t)).font(.caption).foregroundStyle(p.muted).lineLimit(2) }
            owner(r,t)
        }
    }

    private func owner(_ r: ProjectRun, _ t: ProjectRun.Work) -> some View {
        HStack(spacing: 5) {
            if let b = r.bot(t.owner) { BotAvatar(bot: b, size: 24) }
            if r.isFrozen(t) {
                Label(r.bot(t.owner)?.name ?? "测试", systemImage: "lock.fill")
                    .font(.callout).foregroundStyle(p.muted).lineLimit(1)
                    .help("验收测试已锁定，不能直接改派或返工")
            } else {
                assigneeMenu(r, t)
            }
        }
    }

    private func assigneeMenu(_ r: ProjectRun, _ t: ProjectRun.Work) -> some View {
        HStack(spacing: 5) {
            if t.locked { Image(systemName: "lock.fill").font(.caption) }
            Menu {
                if let who = t.owner {
                    Button(t.locked ? "解除锁定" : "锁定负责人") { send(t.locked ? "unlock" : "assign", task:t.id,owner:who) }
                }
                ForEach(r.bots) { b in
                    Button("改派给 " + b.name + " · " + b.role) { send("assign",task:t.id,owner:b.id) }
                        .disabled(r.away.contains(b.id) || b.capability?.available == false || (b.capability?.files == false && t.spec.op != "content"))
                }
            } label: {
                Text(r.bot(t.owner)?.name ?? "待指派")
            }.menuStyle(.borderlessButton).frame(maxWidth: 76,alignment: .leading).disabled(!r.open || busy)
        }
    }

    private func dependency(_ t: ProjectRun.Work) -> String {
        t.spec.deps.isEmpty ? "无前置任务" : "依赖 " + t.spec.deps.joined(separator: "、")
    }

    private func select(_ t: ProjectRun.Work) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.17)) { selected = selected == t.id ? nil : t.id }
    }

    private func detail(_ r: ProjectRun, _ t: ProjectRun.Work) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t.id + "  " + t.spec.title).font(.headline)
            skillLabel(t)
            if r.phase == "approval" && r.schema >= 7 && t.state == "waiting",
               let bindings = r.bot(t.owner)?.capability?.bindings, !bindings.isEmpty {
                Menu("调整本任务技能") {
                    ForEach(bindings) { item in
                        let chosen = t.spec.use_skills?.contains(item.name) == true
                        Button {
                            send("toggleSkill", task: t.id, skill: item.name)
                        } label: {
                            Label(item.name, systemImage: chosen ? "checkmark.circle.fill" : "circle")
                        }.disabled(!chosen && (t.spec.use_skills?.count ?? 0) >= 3)
                    }
                }.fixedSize()
            }
            if r.schema >= 7 && r.phase == "working" {
                if r.attempts.contains(where: { $0.id == t.attempt && $0.kind == "work" }), !t.locked && !t.moved && r.moves < 2 {
                    Button("撤销本次执行，交主理人重新分工") { send("handoff", task:t.id) }
                }
                if t.state == "held" && !busy && t.requested_file == nil { Button("重新检查接单情况") { send("reconsider",task:t.id) } }
            }
            Text(t.spec.instruction).textSelection(.enabled)
            Text("验收 · " + t.spec.check)
            Text("能力 · " + t.spec.skill + "  /  " + dependency(t))
            if let backup = r.bot(t.backup) { Text("候补 · " + backup.name + " · " + backup.modelLabel) }
            if let error = t.error { Text(error).foregroundStyle(p.warning) }
            if let b = r.bot(t.owner) { Text(b.modelLabel).font(.caption).foregroundStyle(p.muted) }
            if let folder = t.folder { reveal(folder) }
            if let text = t.result { DisclosureGroup("查看交付物") { code(text) } }
            if let draft = r.live?.coordination?.drafts[t.id], draft.version == t.version {
                DisclosureGroup("交接草稿 · " + (r.bot(draft.author)?.name ?? "")) {
                    Text(draft.reason)
                    code(draft.draft)
                }
            }
            if r.open && !busy && !r.repair && !r.isFrozen(t) && ["failed","done"].contains(t.state) {
                Button("退回此项并重做依赖任务") { send("retry", task:t.id) }
            }
        }.font(.callout).padding(12).frame(maxWidth: .infinity,alignment:.leading).background(p.bubble,in:RoundedRectangle(cornerRadius:10))
    }

    @ViewBuilder private func skillLabel(_ work: ProjectRun.Work) -> some View {
        if let names = work.spec.use_skills, !names.isEmpty {
            Label(names.joined(separator: " · "), systemImage: "books.vertical").font(.callout).foregroundStyle(p.accent)
        }
    }

    @ViewBuilder private func liveOptions(_ r: ProjectRun) -> some View {
        Text("咨询和接手范围").fontWeight(.medium)
        if r.schema == 8 {
            if r.tasks.contains(where: { $0.spec.max_bytes != nil }) {
                Toggle("超限时在提交前交原作者精简一次", isOn: Binding(get: { options.preflight == true }, set: { options.preflight = $0 }))
            }
            if r.tasks.contains(where: { $0.spec.independent && !$0.spec.deps.isEmpty }) {
                Toggle("邀请独立下游负责人提前复核接口草稿", isOn: Binding(get: { options.peer_review == true }, set: { options.peer_review = $0 }))
            }
            Text("自检、复核与满载时的调度都计入请求额度。").font(.caption).foregroundStyle(p.muted)
        }
        Text("主理人和任务负责人可交流必要接口。勾选其他成员允许定向咨询。技能正文仅提供给获批任务的执行者。").font(.callout)
        Toggle("允许勾选成员自动接手同服务、同范围的任务", isOn: $auto)
        ForEach(r.bots.filter { $0.capability?.available != false }) { b in
            Toggle(b.name + " · " + b.modelLabel, isOn: Binding(get: { options.contacts.contains(b.id) }, set: { on in
                if on { options.contacts.append(b.id) } else { options.contacts.removeAll { $0 == b.id } }
            }))
        }
        Divider()
        if r.test.isEmpty && !r.tasks.contains(where: { $0.spec.max_bytes != nil }) { Text("无自动测试入口，交付后人工核对。") }
        else {
            Toggle(r.test.isEmpty ? "允许根据文件大小检查自动处理" : "自动运行隔离检查 · " + r.test, isOn: $options.verify)
                .onChange(of: options.verify) { _, on in if !on { options.repair = false; options.ios = false; options.device = false } }
            if options.verify {
                if r.schema >= 8 && r.test.hasSuffix(".swift") {
                    Toggle("构建并链接 iOS 应用，隔离执行业务断言", isOn: $options.ios)
                        .onChange(of: options.ios) { _, on in if !on { options.device = false } }
                    if options.ios {
                        Toggle("允许在隔离设备安装应用并执行交互测试", isOn: Binding(get: { options.device == true }, set: { options.device = $0 }))
                        Text("仅使用离线专用虚拟机中的新模拟器。缺少条件时标记阻塞，不消耗返工次数。").font(.caption)
                    }
                    if options.ios || r.test.hasSuffix("Checks.swift") { ProjectCheckPlan(run: r, ios: options.ios) }
                    else { Text("当前仅做语法预检。").font(.caption) }
                } else if r.test.hasSuffix(".swift") {
                    Toggle("编译 iOS 模拟器目标 · 全部 Swift 文件，排除 Checks.swift", isOn: $options.ios)
                    Text("默认只检查单文件语法。目标编译不启动设备，不执行交互测试。").font(.caption)
                }
                if !r.repair { Toggle("失败后允许一次局部返工并复验", isOn: $options.repair) }
            }
        }
    }

    @ViewBuilder private func proposals(_ r: ProjectRun) -> some View {
        ForEach(r.live?.proposals ?? []) { item in
            if let b = r.bot(item.to) {
                VStack(alignment: .leading, spacing: 7) {
                    Label(item.task + " · " + (r.bot(item.owner)?.name ?? "") + " → " + b.name, systemImage: "arrow.triangle.swap").fontWeight(.medium)
                    Text(item.reason)
                    Text(b.modelLabel + " · 接收原任务输入、依赖及选定技能").font(.caption)
                    HStack {
                        Button("同意改派") { send("allowMove",task:item.task,owner:item.to) }.buttonStyle(.borderedProminent)
                        Button("保持原分工") { send("holdMove",task:item.task) }
                    }
                }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(p.bubble,in:RoundedRectangle(cornerRadius:10))
            }
        }
    }

    @ViewBuilder private func checks(_ r: ProjectRun, _ c: ProjectRun.Candidate) -> some View {
        let list = (r.live?.checks ?? []).filter { $0.digest == c.digest && $0.plan == c.plan }
        if let diagnosis = r.live?.diagnosis, c.passed == false, c.plan == r.plan {
            VStack(alignment: .leading, spacing: 5) {
                Label([r.live?.repair_task, r.lockedSizeFailure ? "测试文件超限" : "失败原因"]
                    .compactMap { $0 }.joined(separator: " · "), systemImage: r.lockedSizeFailure ? "lock.fill" : "exclamationmark.circle")
                    .font(.callout.weight(.medium))
                Text(diagnosis).font(.callout).foregroundStyle(p.ink).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(12).foregroundStyle(p.warning)
            .background(p.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
        let manual = list.filter { $0.state == "manual" }
        let automatic = list.filter { $0.state != "manual" }
        if !automatic.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(automatic) { item in
                    let title = ["passed":"通过","pending":"待检查","failed":"失败","blocked":"环境阻塞","skipped":"未执行"][item.state] ?? "待核对"
                    DisclosureGroup {
                        checkDetail(item)
                    } label: {
                        HStack {
                            Text(item.title)
                            if item.state == "passed", let names = item.names, !names.isEmpty {
                                Text("\(names.count) 个用例").font(.caption).foregroundStyle(p.muted)
                            }
                            Spacer()
                            Text(title).font(.callout.weight(.medium))
                                .foregroundStyle(item.state == "passed" ? success : p.warning)
                        }
                    }
                }
            }
        }
        if !manual.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(c.plan == r.plan && r.phase == "accepted" ? "人工验收项" : "需人工核对", systemImage: "person.crop.circle")
                        .fontWeight(.semibold)
                    Spacer()
                    Text("\(manual.count) 项").font(.callout).foregroundStyle(p.muted)
                }
                ForEach(manual) { item in
                    InkRule()
                    DisclosureGroup(item.title) { checkDetail(item) }
                }
            }.padding(14).inkSurface(12)
        }
    }

    private var success: Color {
        p.dark ? .mint : Color(red: 0.04, green: 0.43, blue: 0.31)
    }

    private func checkDetail(_ item: ProjectRun.Live.Check) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let start = item.started, let end = item.finished {
                Text("耗时 " + String(format: "%.1f", end.timeIntervalSince(start)) + " 秒").font(.caption).foregroundStyle(p.muted)
            }
            if let names = item.names, item.state == "passed" {
                ForEach(names.indices, id: \.self) { index in
                    Label(names[index], systemImage: "checkmark").textSelection(.enabled)
                }
            }
            Text(item.detail).textSelection(.enabled)
            Text("验收合同 " + item.contract.prefix(10)).font(.caption.monospaced()).foregroundStyle(p.muted)
        }
    }

    @ViewBuilder private func board(_ r: ProjectRun, width: CGFloat) -> some View {
        let stable = !compact && width >= 780 && !r.tasks.isEmpty
        let lanes = TeamRun.Lane.allCases.filter { lane in stable || r.tasks.contains { r.lane($0) == lane } }
        let count = max(1, min(lanes.count, Int(width / 195)))
        if lanes.isEmpty { Text(r.headline).foregroundStyle(p.muted) }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: count), spacing: 16) {
            ForEach(lanes, id: \.rawValue) { lane in
                let items = r.tasks.filter { r.lane($0) == lane }
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        ProjectTaskMark(lane: lane)
                        Text(columns[lane.rawValue]).fontWeight(.semibold)
                        Text("\(items.count)").monospacedDigit().foregroundStyle(p.muted)
                    }.padding(.bottom, 4)
                    ForEach(items) { work in
                        taskCard(r, work, wide: count == 1 && width > 430)
                        if work.id == selected { detail(r,work) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func taskCard(_ r: ProjectRun, _ work: ProjectRun.Work, wide: Bool) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return layout {
            Button { select(work) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(work.id).font(.callout.monospacedDigit()).foregroundStyle(p.muted)
                        Text(work.spec.title).fontWeight(.semibold)
                        Spacer(minLength: 0)
                        Image(systemName: selected == work.id ? "chevron.up" : "chevron.down")
                            .font(.caption).foregroundStyle(p.muted)
                    }
                    if work.state == "screening" {
                        Label("已保留草稿，等待独立复核", systemImage: "eye").font(.callout).foregroundStyle(p.accent)
                    } else if let failure = r.sizeFailure(work) {
                        Text(failure.detail).font(.callout).foregroundStyle(p.warning)
                    } else if let error = work.error {
                        Text(error).font(.callout).foregroundStyle(p.warning).lineLimit(3)
                    } else if selected == work.id && !work.spec.path.isEmpty {
                        Text(work.spec.path).font(.callout.monospaced()).foregroundStyle(p.muted).lineLimit(1).truncationMode(.middle)
                    } else if selected == work.id {
                        Text(work.spec.check).font(.callout).foregroundStyle(p.muted).lineLimit(2)
                    }
                    if selected == work.id && !work.spec.deps.isEmpty { Text(dependency(work)).font(.caption).foregroundStyle(p.muted) }
                }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            owner(r,work)
                .id(work.owner)
                .transition(.opacity)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: work.owner)
        }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
            .background(p.paper, in: shape)
            .overlay(shape.strokeBorder(selected == work.id ? p.accent : p.rule))
    }

    private func code(_ text:String) -> some View {
        Text(text).font(.system(.callout,design:.monospaced)).textSelection(.enabled)
            .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
    }

    private func reveal(_ path:String) -> some View {
        Button("在访达中定位",systemImage:"folder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)]) }
            .help(path)
    }

    @ViewBuilder private func delivery(_ r: ProjectRun) -> some View {
        if let c = r.candidate {
            HStack {
                Label(r.checkHeadline,
                      systemImage:c.passed == true ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .font(.headline).foregroundStyle(c.passed == true ? success : p.warning)
                Spacer()
                Text(c.digest.prefix(10)).font(.caption.monospaced()).foregroundStyle(p.muted).textSelection(.enabled).help("候选版本摘要")
            }
            if r.schema == 8 {
                ProjectRunSummary(run: r, candidate: c)
                ProjectComparison(run: r, current: c)
            }
            checks(r, c)
            if let exit = c.exit {
                DisclosureGroup("验证输出 · 退出码 \(exit)") {
                    code(c.command)
                    code(c.log)
                }
            } else if !c.command.isEmpty && c.passed != false { code(c.command) }
            if let e = r.events.last(where: { $0.author == r.lead && $0.plan == r.plan }), r.phase == "ready" || r.phase == "accepted" {
                HStack(alignment: .top, spacing: 10) {
                    if let lead = r.bot(r.lead) { BotAvatar(bot: lead, size: 30) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("主理人审查").font(.callout).foregroundStyle(p.muted)
                        MessageMarkdown(text: e.text, compact: compact, streaming: false)
                    }
                }
            }
        }
        if !r.tasks.isEmpty {
            InkRule()
            HStack {
                Label("交付物", systemImage: "shippingbox").font(.headline)
                Spacer()
                if let c = r.candidate {
                    if !compact && r.tasks.contains(where: { $0.spec.op != "content" }) {
                        Button("对比与应用…") { integrating = true }
                    }
                    if compact && c.files["index.html"] != nil {
                        IconControl(symbol: "safari", title: "本地预览", size: 26) { preview = c }
                    }
                    if !c.folder.isEmpty { reveal(c.folder).buttonStyle(.plain).foregroundStyle(p.accent).font(.callout) }
                }
            }
        }
        ForEach(r.tasks) { t in
            DisclosureGroup(t.id + " · " + (t.spec.path.isEmpty ? t.spec.title : t.spec.path)) {
                detail(r,t)
                if let original = r.input.files[t.spec.path] { DisclosureGroup("原文") { code(original) } }
            }
        }
        ForEach(r.candidates.filter { $0.plan != r.plan }.reversed()) { c in
            DisclosureGroup("历史候选 v\(c.plan) · " + c.digest.prefix(9)) {
                if !c.folder.isEmpty { reveal(c.folder) }
                checks(r,c)
                code(c.log)
            }
        }
        if r.candidate == nil { Text("待任务完成后汇集候选。").foregroundStyle(p.muted) }
    }

    @ViewBuilder private func editControls(_ r: ProjectRun, _ t: ProjectRun.Work) -> some View {
        if t.state != "done", let previous = r.previousFile(t, options: options) {
            Label("附上上一版 · \(t.spec.path) · \(previous.utf8.count) 字节", systemImage: "clock.arrow.circlepath")
                .font(.caption).foregroundStyle(p.muted)
        }
        if let base = r.editableFile(t, options: options) {
            ProjectEditScope(source: base, ranges: Binding(get: { lineRanges[t.id] ?? "" }, set: { lineRanges[t.id] = $0 }))
        }
    }

    private func permissions(_ r: ProjectRun) -> some View {
        VStack(alignment:.leading,spacing:14) {
            Text("核对计划 v\(r.plan) · \(r.scope)").font(.headline)
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    Text(r.goal).textSelection(.enabled)
                    if let changes = r.live?.changes, !changes.isEmpty {
                        Label("验收条件有变化", systemImage: "exclamationmark.triangle").foregroundStyle(p.warning)
                        ForEach(changes.indices, id: \.self) { i in Text(changes[i]).font(.callout).textSelection(.enabled) }
                        Toggle("我已核对并同意以上变更", isOn: Binding(get: { options.confirm_changes == true }, set: { options.confirm_changes = $0 }))
                    }
                    if r.schema == 8, !r.test.isEmpty {
                        Label("隔离验收", systemImage: "lock.shield").fontWeight(.medium)
                        if let tools = r.live?.environment {
                            Text(tools).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                        Text("只使用候选文件，禁用联网、依赖安装和子进程。Swift 默认仅检查语法，编译和设备测试需另行勾选。")
                            .font(.callout).foregroundStyle(p.muted)
                    }
                    Text("负责人和获准接手者可见勾选材料与直接依赖。主理人审查产物摘录与日志。文件只写入隔离空间。")
                    if !r.input.paths.isEmpty { code(r.input.paths.joined(separator:"\n")) }
                    ForEach(r.tasks) { t in
                        Divider()
                        Text(t.id + "  " + t.spec.title).fontWeight(.medium)
                        Text((r.bot(t.owner)?.name ?? "待指派") + " · " + (r.bot(t.owner)?.modelLabel ?? ""))
                        skillLabel(t)
                        Text(actionLabel(t)).textSelection(.enabled)
                        if r.schema == 8 && !r.input.paths.isEmpty && t.state != "done" {
                            DisclosureGroup("直接共享的材料 · \(options.materials?[t.id]?.count ?? 0) 份") {
                                ForEach(r.input.paths, id: \.self) { path in
                                    Toggle(path, isOn: Binding(get: { options.materials?[t.id]?.contains(path) == true }, set: { on in
                                        var selected = options.materials?[t.id] ?? []
                                        selected.removeAll { $0 == path }
                                        if on { selected.append(path) }
                                        options.materials?[t.id] = selected
                                        if r.editableFile(t, options: options) == nil { lineRanges.removeValue(forKey: t.id) }
                                    }))
                                }
                            }
                        }
                        editControls(r, t)
                        if r.plan > 1 {
                            Label(t.state == "done" ? "保留已有成果" : "确认后执行",
                                  systemImage: t.state == "done" ? "checkmark.circle" : "play.circle")
                                .font(.callout).foregroundStyle(t.state == "done" ? success : p.accent)
                        }
                        Text(t.spec.check).font(.callout).foregroundStyle(p.muted)
                        if let b = r.bot(t.backup), !t.locked { Text("候补 · " + b.name + " · " + b.modelLabel).font(.caption) }
                    }
                    Divider()
                    if r.schema >= 7 { liveOptions(r) }
                    else {
                    Text(r.test.isEmpty ? "仅人工验证" : "验证入口 · \(r.test)，运行前单独审批。")
                    Toggle("允许同服务、同范围候补接手未锁定任务",isOn:$auto)
                    }
                    Text("并行 2 项 · 剩余 \(30-r.requests) 次请求、\(60-r.tools) 次工具操作").font(.caption)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(4)
            }
            HStack {
                Button("取消") { approve = false }
                Spacer()
                Button("确认并执行") {
                    guard let edits = r.editRules(lineRanges, options: options) else { return }
                    options.edits = edits.isEmpty ? nil : edits
                    approve = false
                    send("approve")
                }.buttonStyle(DialogButtonStyle(kind: .primary))
                    .disabled((r.live?.changes?.isEmpty == false && options.confirm_changes != true) ||
                              r.editRules(lineRanges, options: options) == nil)
            }
        }.padding(18).frame(width:compact ? 340 : 540,height:compact ? 410 : 530)
    }

    private func actionLabel(_ t: ProjectRun.Work) -> String {
        switch t.spec.op {
        case "delete": "删除 · " + t.spec.path
        case "rename": "移动 · " + t.spec.source + " → " + t.spec.path
        case "write": "写入 · " + t.spec.path + (t.spec.max_bytes.map { " · 最多 \($0) 字节" } ?? "")
        default: "仅交付内容"
        }
    }

    private func actions(_ r: ProjectRun) -> some View {
        VStack(alignment:.leading,spacing:8) {
            InkRule()
            if r.phase == "verify", let c = r.candidate { code(c.command) }
            if r.recovery == .approveChange {
                Text("测试已锁定。请补充要求并核对新计划，原验收记录将保留。")
                    .font(.caption).foregroundStyle(p.warning)
            }
            HStack {
                if r.open {
                    IconControl(symbol: "stop.circle", title: "停止协作", size: 28) { stop = true }
                        .foregroundStyle(p.muted)
                    if !compact {
                        if busy { ProgressView().controlSize(.small) }
                        Text(r.headline).lineLimit(1).foregroundStyle(r.phase == "failed" ? p.warning : p.muted)
                    }
                    Spacer(minLength: 0)
                    if r.recovery != .amend && r.recovery != .approveChange && !["prepare","checking","testing"].contains(r.phase) && !(busy && r.phase == "planning") && r.amendment == nil {
                        Button { editing.toggle() } label: {
                            Label("补充要求", systemImage: "plus.bubble")
                                .padding(.horizontal, compact ? 4 : 9).frame(height: 31).navigationHighlight()
                        }.buttonStyle(.plain)
                    }
                    if busy {
                        Button(r.paused ? "正在暂停" : "暂停") { send("pause") }.disabled(r.paused)
                    } else if let recovery = r.recovery {
                        switch recovery {
                        case .task(let id):
                            Button(r.paused ? "查看阻塞任务" : "查看返工项") {
                                tab = 0; selected = id; jump = id
                            }.buttonStyle(DialogButtonStyle(kind: .primary))
                        case .materials(let id):
                            Button("核对共享材料") { send("materials", task: id) }.buttonStyle(DialogButtonStyle(kind: .primary))
                        case .approveChange, .amend:
                            Button(recovery == .approveChange ? "复核测试变更" : "调整计划") {
                                editing = true
                            }.buttonStyle(DialogButtonStyle(kind: .primary))
                        case .resumeReview: primary("继续复核","resume")
                        case .resume: primary("继续","resume")
                        }
                    } else if r.phase == "approval" {
                        Button("确认执行计划") {
                            options = ProjectOptions()
                            lineRanges.removeAll()
                            if r.schema == 8 {
                                options.preflight = r.tasks.contains { $0.spec.max_bytes != nil }
                                options.materials = Dictionary(uniqueKeysWithValues: r.tasks.map { t in
                                    (t.id, r.live?.options.materials?[t.id] ?? r.input.paths)
                                })
                            }
                            auto = false; approve = true
                        }.buttonStyle(DialogButtonStyle(kind: .primary))
                            .disabled(r.tasks.contains { $0.owner == nil })
                    } else if r.phase == "verify" {
                        if !r.blockedChecks && (r.schema < 8 || r.live?.options.verify != true) { Button("转人工") { send("manual") } }
                        primary(r.blockedChecks ? "从阻塞处重试" : "运行检查","test")
                    } else if r.phase == "ready" {
                        Button("确认验收") { accept = true }.buttonStyle(DialogButtonStyle(kind: .primary))
                    }
                } else {
                    Text(r.scope).font(.caption).foregroundStyle(p.muted)
                    Spacer()
                    if latest?.open == true { Button("返回当前协作") { history = nil } }
                    else if !compact { Button("新协作") { creating = true; history = nil; selected = nil; goal = savedDraft?.run == nil ? savedDraft?.goal ?? initial : initial; paths = savedDraft?.run == nil ? savedDraft?.paths ?? "" : ""; supplement = ""; issue = nil } }
                }
            }
        }
    }
    private func primary(_ title:String,_ kind:String) -> some View {
        Button(title) { send(kind) }.buttonStyle(DialogButtonStyle(kind: .primary))
    }
    private func send(_ kind:String,task:String? = nil,owner:UUID? = nil,skill:String? = nil) {
        do {
            let access = VerifiedModels(store)
            guard try store.projectRun(kind,chat:chat.id,run:run,text:skill ?? (kind == "amend" ? supplement : goal),
                                       paths:inputs,task:task,owner:owner,auto:auto,options:options,credential:{ try access.credential(for:$0) }) else {
                issue = store.commandError ?? store.storageError ?? "协作未启动，请核对当前版本。"
                store.dismissCommandError()
                return
            }
            issue = nil
            if kind == "propose" { savedDraft = nil; creating = false; paths = ""; supplement = ""; tab = 1 }
            if kind == "amend" { savedDraft = nil; editing = false; supplement = ""; tab = 1 }
            if kind == "approve" { tab = 2 }
        } catch { issue = error.localizedDescription }
    }
}
