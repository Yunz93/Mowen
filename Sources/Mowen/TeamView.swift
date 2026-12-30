// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI
import WebKit

extension TeamRun {
    var headline: String {
        if paused { return reason == nil ? "暂停协作" : "协作已中断" }
        return switch phase {
        case .prepare: "检查项目基线"
        case .discuss: bots[next].name + " 正在思考"
        case .approval: "等待确认分工"
        case .build: "界面与逻辑并行开发中"
        case .qa: "编写测试中"
        case .assemble: "核对文件并组装候选"
        case .authorize: "等待批准测试"
        case .test: "隔离测试中"
        case .failed: "测试未通过"
        case .repair: "逻辑返工中"
        case .review: "主理人审查中"
        case .accept: "待你验收"
        case .check: "复核候选内容"
        case .accepted: "已验收 · 未合入"
        case .stopped: "已停止 · 保留工作树"
        }
    }

    func status(_ i: Int) -> BotStatus {
        if paused || !open { return .idle }
        if phase == .discuss { return i == next ? .thinking : .idle }
        if phase == .failed && i == 3 { return .failed }
        if phase == .review && i == 0 { return .summarizing }
        let lane = lanes[i == 0 && lanes[0] == .done ? 4 : i]
        if lane == .active { return .busy }
        if lane == .pending { return .reviewing }
        return .idle
    }
}

struct TeamView: View {
    let store: ChatStore
    let chat: Conversation
    let group: AgentGroup
    let compact: Bool
    let initial: String
    let settings, close: () -> Void
    @Environment(\.inkPalette) private var p
    @State private var section = 1
    @State private var roles = [UUID]()
    @State private var goal = ""
    @State private var amendment = ""
    @State private var issue: String?
    @State private var auto = false
    @State private var creating = false
    @State private var history: UUID?
    @State private var preview: TeamRun.Candidate?
    @State private var selected: Int?
    @State private var stop = false
    @State private var confirmScope = false
    private let labels = ["主理人","界面","逻辑","测试"]
    private let files = ["接口约定","index.html","app.js","timer.test.mjs","交付审查"]
    private let titles = ["确定接口与验收条件","设计计时界面","实现计时逻辑","组合测试","审查交付"]
    private let checks = ["明确进度、计时和跨日口径","离线打开，桌面与手机可用","倒计时归零，同日累计，跨日归一","覆盖计时边界和跨午夜，退出码为 0","复核候选与证据，等待人工验收"]
    private let deps = ["无","T1","T1","T2 · T3","T4"]
    private let columns = ["待开始","进行中","待处理","已完成"]
    private let test = "node --test --test-isolation=none --test-reporter=tap timer.test.mjs"
    private var latest: TeamRun? { group.teams?.last }
    private var run: TeamRun? {
        if creating { return nil }
        return group.teams?.first { $0.id == history } ?? latest
    }
    private var members: [BotProfile] {
        group.config.members.compactMap { id in store.library.bots?.first { $0.id == id } }
    }
    private var roster: [BotProfile] { roles.compactMap { id in members.first { $0.id == id } } }
    private var pad: CGFloat { compact ? 10 : 20 }
    private var project: LocalProject? { store.library.projects.first { $0.id == chat.project } }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Button(action: close) { Label("群聊", systemImage: "chevron.left") }.buttonStyle(.plain)
                if let t = run {
                    if !compact {
                        Text(" /  一刻松间").fontWeight(.semibold)
                        Menu("#" + t.id.uuidString.prefix(6)) {
                            ForEach((group.teams ?? []).reversed()) { item in
                                Button(String(item.id.uuidString.prefix(6)) + " · " + item.headline) {
                                    history = item.id
                                    selected = nil
                                }
                            }
                        }.fixedSize().menuStyle(.borderlessButton)
                    }
                    Spacer()
                    Picker("", selection: $section) {
                        Text("讨论").tag(0)
                        Text(compact ? "看板" : "任务看板").tag(1)
                        Text(compact ? "验证" : "变更与验证").tag(2)
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 310)
                } else {
                    Text("自主协作").font(.headline)
                    Spacer()
                    Button("群设置", action: settings)
                }
            }
            Divider()
            if let t = run {
                summary(t)
                GeometryReader { geo in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if section == 0 { discussion(t) }
                            if section == 1 { board(t, wide: geo.size.width >= 690) }
                            if section == 2 { evidence(t) }
                            if t.phase == .approval && section != 2 { scope(t) }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                    }.id(section)
                }
                controls(t)
            } else {
                setup
            }
            if let issue { Text(issue).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
        }
        .foregroundStyle(p.ink)
        .padding(.horizontal, pad).padding(.vertical, 12)
        .onAppear {
            if goal.isEmpty { goal = initial.isEmpty ? "设计开发「一刻松间」离线专注计时器。25 分钟专注、5 分钟休息，支持暂停、继续、重置和今日计数。自然完成才计数，跨午夜按完成日统计。用原创松林山景，适配手机与桌面。" : initial }
            resetRoles()
        }
        .onChange(of: group.config.members) { resetRoles() }
        .onChange(of: group.config.lead) { resetRoles() }
        .sheet(isPresented: $confirmScope) {
            if let t = run, t.phase == .approval {
                VStack(alignment: .leading, spacing: 14) {
                    Text("确认分工并授权写入").font(.title3.bold())
                    ScrollView {
                        Text(t.goal).frame(maxWidth: .infinity, alignment: .leading)
                        scope(t)
                    }
                    HStack {
                        Button("取消") { confirmScope = false }
                        Spacer()
                        primary("确认分工并开发", "approve")
                    }
                }.padding(18).frame(width: compact ? 340 : 560, height: compact ? 410 : 470)
            }
        }
        .alert("停止本次协作？", isPresented: $stop) {
            Button("继续协作", role: .cancel) {}
            Button("停止", role: .destructive) { send("stop") }
        } message: { Text("取消运行中和排队的任务。保留已创建的工作树，不撤销已写入的文件。") }
        .sheet(item: $preview) { c in
            if let t = run {
                VStack {
                    HStack {
                        Text("离线预览 · " + c.digest.prefix(10)).font(.headline)
                        Spacer()
                        Button("关闭") { preview = nil }
                    }.padding()
                    SnapshotPreview(files: c.artifacts.compactMap { id in t.artifacts.first { $0.id == id }?.text })
                }.frame(width: compact ? 360 : 760, height: compact ? 460 : 680)
            }
        }
    }

    private func resetRoles() {
        roles = [group.config.lead] + members.filter { $0.id != group.config.lead }.prefix(3).map(\.id)
    }

    private var setup: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("一刻松间").font(.title.bold())
                Text("离线专注计时器  /  四人项目模板").foregroundStyle(p.muted)
                TextField("补充项目目标", text: $goal, axis: .vertical).lineLimit(3...8).textFieldStyle(.roundedBorder)
                ForEach(roster.indices, id: \.self) { i in
                    HStack {
                        BotAvatar(bot: roster[i], size: 36, status: .idle)
                        VStack(alignment: .leading) {
                            Text(labels[i] + " · " + roster[i].name).fontWeight(.medium)
                            Text(roster[i].modelLabel).font(.caption).foregroundStyle(p.muted)
                        }
                        Spacer()
                        if i > 0 {
                            Picker(labels[i], selection: $roles[i]) {
                                ForEach(members.filter { $0.id != group.config.lead }) { b in Text(b.name).tag(b.id) }
                            }.labelsHidden().frame(width: 105)
                        }
                    }
                }
                if Set(roles).count != 4 { Text("请在群设置加入四名成员，每项职责选择不同的成员。").foregroundStyle(p.warning) }
                if project?.trusted != true { Text("请在已信任的 Git 主项目中新建群聊。独立群仍可用普通群聊和成员交流。").foregroundStyle(p.warning) }
                else { Text(project?.directory ?? "").textSelection(.enabled) }
                Divider()
                Text("先讨论，确认分工后才写入").font(.headline)
                Text("向上述模型共享目标与讨论。批准执行后，主理人可审阅三个产物和测试摘要，返工时逻辑负责人可查看原逻辑、测试和失败摘要。不会发送主目录文件。")
                Text("最多 12 次发言 · 每人 3 次 · 追问 3 跳\n30 次模型请求 · 60 次工具调用 · 最多并行 2 项 · 每步 10 分钟")
                    .font(.callout).foregroundStyle(p.muted)
                HStack {
                    if latest != nil { Button("返回记录") { creating = false } }
                    Spacer()
                    Button("开始讨论") { send("propose") }.buttonStyle(.borderedProminent).tint(p.accent)
                        .disabled(project?.trusted != true || Set(roles).count != 4 || goal.isEmpty)
                }
            }.padding(4).frame(maxWidth: 630)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func summary(_ t: TeamRun) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                if store.running(chat.id) && t.open { ProgressView().controlSize(.small) }
                Text(t.headline).font(.title3.bold())
                Spacer()
                Text("\(t.lanes.filter { $0 == .done }.count) / 5").monospacedDigit()
                ProgressView(value: Double(t.lanes.filter { $0 == .done }.count), total: 5)
                    .frame(width: 80).tint(p.accent)
            }
            if !compact {
                HStack(spacing: 15) {
                    ForEach(t.bots.indices, id: \.self) { i in
                        let b = t.bots[i]
                        HStack(spacing: 7) {
                            BotAvatar(bot: b, size: 36, status: t.status(i))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(b.name).fontWeight(.medium)
                                Text(t.status(i).rawValue).font(.caption).foregroundStyle(p.muted)
                            }
                        }.help(b.modelLabel)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        Text("发言 \(t.speeches.reduce(0,+))/12")
                        Text("请求 \(t.requests)/30 · 工具 \(t.tools)/60")
                    }.font(.caption).monospacedDigit().foregroundStyle(p.muted)
                }
            }
            if let reason = t.reason { Text(reason).foregroundStyle(p.warning).textSelection(.enabled) }
        }
    }

    private func discussion(_ t: TeamRun) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(t.goal).padding(12).background(p.bubble, in: RoundedRectangle(cornerRadius: 12))
            ForEach(t.entries) { e in
                if let i = e.speaker {
                    HStack(alignment: .top, spacing: 10) {
                        BotAvatar(bot: t.bots[i], size: 34)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(t.bots[i].name + (e.to.map { "  →  " + t.bots[$0].name } ?? "  ·  " + labels[i]))
                                .font(.callout.bold()).foregroundStyle(p.accent)
                            Text(e.text.replacingOccurrences(of: "**", with: "")).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    Label(e.text, systemImage: "smallcircle.filled.circle").font(.caption).foregroundStyle(p.muted)
                }
            }
        }
    }

    private func board(_ t: TeamRun, wide: Bool) -> some View {
        let settled = t.lanes.prefix(4).allSatisfy { $0 == .done }
        let lanes = TeamRun.Lane.allCases.filter { lane in
            t.lanes.contains(lane) && (!compact || lane == .active || lane == .pending || !t.open && lane == .done)
        }
        return VStack(alignment: .leading, spacing: 14) {
            if let c = t.candidates.last, let ev = c.evidence, ![.repair, .assemble].contains(t.phase) {
                HStack(spacing: 12) {
                    Image(systemName: ev.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.title2).foregroundStyle(ev.passed ? Color.green : p.warning)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(ev.passed ? "组合测试通过" : "组合测试未通过").font(.headline)
                        Text("候选 \(t.candidates.count == 1 ? "A" : "B") · \(c.digest.prefix(10)) · 退出码 \(ev.exit)")
                            .font(.caption).foregroundStyle(p.muted)
                    }
                    Spacer()
                    Button("查看证据") { section = 2 }
                }.padding(12).background((ev.passed ? Color.green : p.warning).opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
            } else if !compact {
                Text(t.goal).lineLimit(2).foregroundStyle(p.muted).help(t.goal)
            }
            if settled { latestMessage(t) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top),
                                    count: max(1, min(lanes.count, wide ? 4 : (compact ? 1 : 2)))), alignment: .leading, spacing: 10) {
                ForEach(lanes, id: \.rawValue) { lane in
                    let items = t.lanes.indices.filter { t.lanes[$0] == lane }
                        VStack(alignment: .leading, spacing: 9) {
                            HStack {
                                Circle().fill(color(lane)).frame(width: 8, height: 8)
                                Text(columns[lane.rawValue]).fontWeight(.semibold)
                                Spacer()
                                Text("\(items.count)").foregroundStyle(p.muted)
                            }.padding(.horizontal, 4)
                            ForEach(items, id: \.self) { i in
                                if items.count > 2 {
                                    Button { selected = selected == i ? nil : i } label: {
                                        HStack(spacing: 7) {
                                            BotAvatar(bot: t.bots[i%4], size: 25)
                                            Text("T\(i+1)").font(.caption.bold()).foregroundStyle(color(lane))
                                            Text(titles[i]).font(.callout)
                                            Spacer()
                                            Image(systemName: lane == .done ? "checkmark.circle.fill" : "clock")
                                                .foregroundStyle(color(lane))
                                        }.padding(8).background(p.paper, in: RoundedRectangle(cornerRadius: 9))
                                    }.buttonStyle(.plain)
                                } else { card(t, i, lane) }
                            }
                        }.padding(8).frame(maxWidth: .infinity, alignment: .topLeading)
                            .background(p.bubble, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            if let i = selected {
                VStack(alignment: .leading, spacing: 8) {
                    Text("T\(i+1)   \(titles[i])").font(.headline)
                    Text("依赖  \(deps[i])   ·   \(checks[i])")
                    Text(t.bots[i%4].modelLabel).font(.caption)
                    HStack {
                        Button("查看讨论") { section = 0 }
                        Button("工作树与证据") { section = 2 }
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(p.bubble, in: RoundedRectangle(cornerRadius: 12))
            }
            if !settled { latestMessage(t) }
        }
    }

    @ViewBuilder private func latestMessage(_ t: TeamRun) -> some View {
        if let e = t.entries.last(where: { $0.speaker != nil }), let i = e.speaker {
                HStack(alignment: .top, spacing: 10) {
                    BotAvatar(bot: t.bots[i], size: 32)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(t.bots[i].name + (e.to.map { "  →  " + t.bots[$0].name } ?? "  ·  " + labels[i]))
                            .fontWeight(.semibold).foregroundStyle(p.accent)
                        Text(e.text.replacingOccurrences(of: "**", with: "")).textSelection(.enabled).lineSpacing(3)
                    }
                }
        }
    }

    private func color(_ lane: TeamRun.Lane) -> Color {
        switch lane {
        case .pending: p.accent
        case .active: .blue
        case .waiting: p.muted
        case .done: .green
        }
    }

    private func card(_ t: TeamRun, _ i: Int, _ lane: TeamRun.Lane) -> some View {
        let b = t.bots[i%4]
        return Button { selected = selected == i ? nil : i } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("T\(i+1)").font(.caption.bold()).foregroundStyle(color(lane))
                    Spacer()
                    if i == 2 && t.repaired { Text("返工 1").font(.caption).foregroundStyle(p.accent) }
                    if lane == .done { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                }
                Text(titles[i]).font(.callout.bold()).fixedSize(horizontal: false, vertical: true)
                Text(files[i]).font(.caption).foregroundStyle(p.muted).lineLimit(1)
                HStack {
                    BotAvatar(bot: b, size: 24)
                    Text(b.name).font(.caption)
                }
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(p.paper, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected == i ? p.accent : p.rule))
        }.buttonStyle(.plain)
    }

    private func scope(_ t: TeamRun) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("授权范围").font(.headline)
            Text(t.directory + "  ·  " + t.base.prefix(10)).textSelection(.enabled)
            Text("最多并行 2 项。每人在独立工作树新增指定文件。主目录未提交内容不带入，不合入、不推送。")
            Text("\(t.bots[0].name)  →  协调与审查  ·  \(t.bots[0].modelLabel)").font(.callout)
            ForEach(1..<4, id: \.self) { i in
                Text("\(t.bots[i].name)  →  \(files[i])  ·  \(t.bots[i].modelLabel)").font(.callout)
            }
            Text(test).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            if t.phase == .approval {
                Toggle("同时允许运行候选测试（含获准返工后的重测）", isOn: $auto)
                HStack {
                    TextField("补充要求，重新拟定分工", text: $amendment)
                    Button("补充") { send("amend") }.disabled(amendment.isEmpty)
                }
            }
        }.padding(12).background(p.bubble, in: RoundedRectangle(cornerRadius: 10))
    }

    private func evidence(_ t: TeamRun) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(t.candidates.reversed()) { c in
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text(c.id == t.candidates.first?.id ? "候选 A" : "候选 B").font(.headline)
                        Text(c.digest.prefix(12)).font(.system(.caption, design: .monospaced))
                        Spacer()
                        Button("本地预览") { preview = c }
                    }
                    tree(c.tree)
                    if let ev = c.evidence {
                        Label((ev.passed ? "通过" : "失败") + "  ·  退出码 \(ev.exit)  ·  Node \(ev.version)",
                              systemImage: ev.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(ev.passed ? Color.green : p.warning)
                        code(ev.command)
                        DisclosureGroup("测试输出") { code(ev.log) }
                    } else { Text("尚无验证结果").foregroundStyle(p.muted) }
                }.padding(12).background(p.bubble, in: RoundedRectangle(cornerRadius: 12))
            }
            ForEach(t.artifacts.reversed()) { a in
                DisclosureGroup("+  \(files[a.owner])   ·   \(t.bots[a.owner].name)   ·   \(a.text.split(separator: "\n").count) 行") {
                    tree(a.tree)
                    code(a.text)
                }
            }
            scope(t)
        }
    }

    private func code(_ text: String) -> some View {
        Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }

    private func tree(_ tree: TeamRun.Tree) -> some View {
        HStack {
            Text(tree.branch).font(.caption).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Spacer()
            Button("定位") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: tree.directory)]) }
        }.help(tree.directory)
    }

    private func controls(_ t: TeamRun) -> some View {
        VStack(alignment: .leading) {
            Divider()
            if t.phase == .authorize { code(test) }
            if t.phase == .failed { Text(t.repaired ? "已用完返工机会，请查看输出。" : "允许返工仅修改 app.js，保留现有测试。").font(.caption) }
            HStack {
                if t.open {
                    Button("停止") { stop = true }
                    Spacer()
                    if store.running(chat.id) {
                        Button(t.paused ? "正在暂停" : "暂停") { send("pause") }.disabled(t.paused)
                    } else if t.paused {
                        primary("继续", "resume")
                    } else if t.phase == .approval {
                        Button("核对分工") { confirmScope = true }.buttonStyle(.borderedProminent).tint(p.accent)
                    } else if t.phase == .authorize {
                        primary("允许运行测试", "authorize")
                    } else if t.phase == .failed && !t.repaired {
                        primary("允许返工一次", "repair")
                    } else if t.phase == .accept {
                        if let c = t.candidates.last { Button("预览") { preview = c } }
                        Button("退回") { send("reject") }
                        primary("验收当前候选", "accept")
                    }
                } else {
                    Text(t.headline).foregroundStyle(p.muted)
                    Spacer()
                    if latest?.open == true { Button("当前协作") { history = nil } }
                    else { Button("新协作") { creating = true; history = nil; auto = false; selected = nil } }
                }
            }
        }
    }

    private func primary(_ title: String, _ kind: String) -> some View {
        Button(title) { send(kind) }.buttonStyle(.borderedProminent).tint(p.accent)
    }

    private func send(_ kind: String) {
        confirmScope = false
        do {
            let access = VerifiedModels(store)
            guard try store.team(kind, chat: chat.id, run: run, members: roster,
                                 text: kind == "amend" ? amendment : goal, auto: auto,
                                 credential: { try access.credential(for: $0) }) else {
                issue = store.commandError ?? store.storageError ?? "协作已更新，请重试。"
                return
            }
            issue = nil
            if kind == "propose" { creating = false; section = 0 }
            if kind == "amend" { amendment = "" }
            if kind == "approve" { section = 1 }
        } catch { issue = error.localizedDescription }
    }
}

// Render only the saved snapshot, never load the worktree or the user's cookies.
struct SnapshotPreview: NSViewRepresentable {
    let html: String
    let assets: [String: String]

    init(files: [String]) {
        html = files.first ?? ""
        assets = files.count > 1 ? ["app.js": files[1]] : [:]
    }

    init(snapshot: [String: String]) {
        html = snapshot["index.html"] ?? ""
        assets = snapshot
    }

    final class Delegate: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
        }
    }
    func makeCoordinator() -> Delegate { Delegate() }
    func makeNSView(context: Context) -> WKWebView {
        webView(delegate: context.coordinator)
    }
    @MainActor func webView(delegate: Delegate) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = delegate
        let policy = #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src data: 'unsafe-inline'; img-src data:; script-src data:; base-uri 'none'; form-action 'none'">"#
        var content = html
        for (path, value) in assets {
            let attribute: String
            let mime: String
            switch (path as NSString).pathExtension.lowercased() {
            case "js", "mjs": attribute = "src"; mime = "text/javascript"
            case "css": attribute = "href"; mime = "text/css"
            default: continue
            }
            let url = "data:" + mime + ";base64," + Data(value.utf8).base64EncodedString()
            for ref in [path, "./" + path] {
                for quote in ["'", "\""] {
                    content = content.replacingOccurrences(of: attribute + "=" + quote + ref + quote,
                                                            with: attribute + "=" + quote + url + quote)
                }
            }
        }
        view.loadHTMLString("<!doctype html>" + policy + content, baseURL: nil)
        return view
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
