// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import WebKit
import XCTest
@testable import ChatCore
@testable import Mowen

final class AgentGroupTests: XCTestCase {
    @MainActor
    func testDynamicRosterAndStop() throws {
        for size in [1, 6] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = ChatStore(directory: dir)
            let bots = (0..<size).map { i in
                var b = BotProfile(name: "成员\(i)", symbol: "ladybug", role: "调研", prompt: "核实", service: Service.presets[0])
                b.capability = BotCapability()
                return b
            }
            XCTAssertTrue(store.saveBots(bots))
            XCTAssertTrue(store.saveGroup(id: nil, name: "调研群", project: nil, config: GroupConfig(members: bots.map(\.id))))
            let id = store.library.selected
            var reads = 0
            func key(_ service: Service) -> String { reads += 1; return "fake" }
            XCTAssertFalse(try store.projectRun("propose", chat: id, run: nil, text: "调研", paths: ["../file"], credential: key))
            XCTAssertEqual(reads, 1)
            XCTAssertTrue(try store.projectRun("propose", chat: id, run: nil, text: "调研", credential: key))
            XCTAssertEqual(reads, 2)
            let run = try XCTUnwrap(store.library.current.group?.projects?.last)
            XCTAssertEqual(run.schema, 8)
            var snapshot = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(run)) as? [String: Any])
            snapshot["phase"] = "failed"
            var returned = store.library.current
            returned.group?.projects = [try JSONDecoder().decode(ProjectRun.self, from: JSONSerialization.data(withJSONObject: snapshot))]
            XCTAssertEqual(ActivityState.resolve(returned, approval: false, running: false, failed: false), .failed)
            XCTAssertEqual(run.live?.coordination?.risks.count, 0)
            XCTAssertEqual(run.live?.threads.count, 0)
            XCTAssertEqual(run.bots.count, size)
            XCTAssertEqual(run.lead, bots[0].id)
            XCTAssertTrue(store.library.current.group?.locksBot(bots[0].id) == true)
            XCTAssertFalse(store.library.current.group?.locksBot(UUID()) == true)
            var changed = bots
            changed[0].role = "测试工程师"
            XCTAssertFalse(store.saveBots(changed))
            XCTAssertTrue(try store.projectRun("stop", chat: id, run: run))
            XCTAssertFalse(store.library.current.group?.locksBot(bots[0].id) == true)
            XCTAssertTrue(store.saveBots(changed))
            XCTAssertEqual(store.library.current.group?.projects?.last?.bots[0].role, "调研")
            store.shutdown()
            let reopened = ChatStore(directory: dir)
            defer { reopened.shutdown() }
            XCTAssertEqual(reopened.library.current.group?.projects?.last?.phase, "stopped")
        }
    }

    @MainActor
    func testTeamBridgePreflightAndRestart() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ChatStore(directory: dir)
        let bots = BotProfile.examples(Service.presets[0]) + [BotProfile(name: "明镜", symbol: "ladybug", role: "测试", prompt: "验收", service: Service.presets[0])]
        XCTAssertTrue(store.saveBots(bots))
        let config = GroupConfig(members: bots.map(\.id))
        XCTAssertTrue(store.saveGroup(id: nil, name: "独立群", project: nil, config: config))
        XCTAssertFalse(try store.team("propose", chat: store.library.selected, run: nil, members: bots, text: "计时器", credential: { _ in "fake" }))
        XCTAssertTrue(store.addProject(dir, trusted: true))
        XCTAssertTrue(store.saveGroup(id: nil, name: "项目群", project: store.library.current.project, config: config))
        let id = store.library.selected
        XCTAssertTrue(try store.team("propose", chat: id, run: nil, members: bots, text: "计时器", credential: { _ in "fake" }))
        for _ in 0..<80 where store.busy { try await Task.sleep(for: .milliseconds(50)) }
        let t = try XCTUnwrap(store.library.current.group?.teams?.last)
        XCTAssertTrue(t.paused)
        XCTAssertEqual(t.requests, 0)
        XCTAssertEqual(t.lanes, [.pending,.waiting,.waiting,.waiting,.waiting])
        XCTAssertTrue(try store.team("stop", chat: id, run: t))
        store.shutdown()
        let next = ChatStore(directory: dir)
        defer { next.shutdown() }
        XCTAssertEqual(next.library.current.group?.teams?.last?.phase, .stopped)
        XCTAssertFalse(try next.team("accept", chat: id, run: t))
    }

    @MainActor
    func testIsolatedCandidatePreview() async throws {
        let sample = ProcessInfo.processInfo.environment["MOWEN_TEAM_SAMPLE"]
        var files = ["<button id='toggle'>开始</button><script src='app.js'></script>",
                     "document.querySelector('#toggle').onclick = e => e.target.textContent='暂停'"]
        if let sample {
            let run = try JSONDecoder().decode(TeamRun.self, from: Data(contentsOf: URL(fileURLWithPath: sample)))
            XCTAssertEqual(run.lanes, [.done,.done,.done,.done,.pending])
            files = try XCTUnwrap(run.candidates.last).artifacts.compactMap { id in run.artifacts.first { $0.id == id }?.text }
        }
        let preview = SnapshotPreview(files: files)
        let delegate = preview.makeCoordinator()
        let view = preview.webView(delegate: delegate)
        defer { withExtendedLifetime(delegate) {} }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 640), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        for _ in 0..<120 where view.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        let text = try await view.evaluateJavaScript("document.querySelector('#toggle').click();document.querySelector('#toggle').textContent")
        XCTAssertEqual(text as? String, "暂停")
        if sample != nil {
            let controls = try await view.evaluateJavaScript("""
                (() => {
                  const click = id => document.getElementById(id).click();
                  const read = id => document.getElementById(id).textContent;
                  click("toggle"); const a=read("toggle");
                  click("toggle"); const b=read("toggle");
                  click("reset"); const c=read("time");
                  click("rest"); const d=read("time");
                  click("focus");
                  return [a,b,c,d,read("time"),String(document.documentElement.scrollWidth<=innerWidth)]
                })()
                """)
            XCTAssertEqual(controls as? [String], ["继续","暂停","25:00","05:00","25:00","true"])
            if let path = ProcessInfo.processInfo.environment["MOWEN_GROUP_PREVIEW"] {
                let image = try await view.takeSnapshot(configuration: nil)
                try NSBitmapImageRep(data: XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path).appendingPathComponent("timer.png"))
            }
        }
    }
    @MainActor
    func testGroupBridgeAndRestart() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ChatStore(directory: dir)
        let original = store.library.selected
        var bots = BotProfile.examples(Service.presets[0])
        bots[0].symbol = BotPortrait.scarf.rawValue
        XCTAssertTrue(store.saveBots(bots))
        XCTAssertFalse(store.saveBots(bots + [bots[0]]))
        var config = GroupConfig(members: bots.map(\.id))
        XCTAssertEqual(config.recipients(nil), [bots[0].id])
        config.all = true
        XCTAssertEqual(config.recipients(nil), config.members)
        XCTAssertTrue(config.recipients([]).isEmpty)
        XCTAssertTrue(config.recipients([bots[0].id, UUID()]).isEmpty)
        XCTAssertEqual(config.recipients([bots[2].id]), [bots[2].id])
        XCTAssertTrue(store.saveGroup(id: nil, name: "评审", project: nil, config: config))
        let id = store.library.selected
        XCTAssertFalse(store.library.current.isEmptyComposer)
        XCTAssertFalse(store.saveBots([bots[0]]))
        XCTAssertThrowsError(try store.performGroup(.send("私密", history: true, quote: nil, plan: false),
                                                    chat: id, recipients: bots, credential: { _ in "" }))
        XCTAssertEqual(store.library.current.group?.turns.count, 0)
        XCTAssertFalse(store.send(text: "普通发送", images: [], key: "fake"))
        store.select(original)
        XCTAssertNil(store.library.current.group)
        store.shutdown()
        let reopened = ChatStore(directory: dir)
        defer { reopened.shutdown() }
        reopened.select(id)
        XCTAssertEqual(reopened.library.current.group?.config, config)
        XCTAssertEqual(reopened.library.bots, bots)
        reopened.delete(id)
        XCTAssertEqual(reopened.library.chats.count, 1)
        XCTAssertEqual(reopened.library.bots, bots)
    }

    func testBotPortraitsAndStatusSymbols() throws {
        XCTAssertEqual(BotPortrait.allCases.count, 9)
        for portrait in BotPortrait.allCases {
            let tile = try XCTUnwrap(portrait.image)
            XCTAssertEqual(tile.width, tile.height)
            XCTAssertGreaterThan(tile.width, 128)
        }
        let bots = BotProfile.examples(Service.presets[0])
        XCTAssertEqual(bots.map { BotPortrait(rawValue: $0.symbol) }, [.glasses, .headphones, .beret])
        XCTAssertEqual(BotPortrait.suggested(for: bots), .star)
        for status in BotStatus.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: status.icon, accessibilityDescription: nil), status.rawValue)
        }
        XCTAssertEqual(Set(BotStatus.allCases.map(\.icon)).count, BotStatus.allCases.count)
    }

    func testMemberStatusFollowsCurrentTurn() {
        let bots = BotProfile.examples(Service.presets[0])
        let lead = bots[0]
        func reply(_ state: GroupReply.State, text: String = "", summary: Bool = false) -> GroupReply {
            GroupReply(id: UUID(), bot: lead, task: "", text: text, summary: summary, stale: false, error: nil, state: state)
        }
        var group = AgentGroup(config: GroupConfig(members: bots.map(\.id)), turns: [], plan: nil)
        XCTAssertEqual(group.status(of: lead.id), .idle)
        for (r, expected) in [(reply(.queued), BotStatus.queued), (reply(.running), .thinking),
                              (reply(.running, text: "在写"), .busy), (reply(.done), .idle),
                              (reply(.failed), .failed), (reply(.stopped), .idle)] {
            group.turns = [GroupTurn(id: UUID(), question: "任务", replies: [r], tasks: [])]
            XCTAssertEqual(group.status(of: lead.id), expected)
            XCTAssertEqual(group.status(of: bots[1].id), .idle)
        }
        group.turns[0].replies = [reply(.done), reply(.running, summary: true)]
        XCTAssertEqual(group.status(of: lead.id), .summarizing)
        group.plan = GroupTurn(id: UUID(), question: "分工", replies: [reply(.running)], tasks: [])
        XCTAssertEqual(group.status(of: lead.id), .planning)
        group.plan = GroupTurn(id: UUID(), question: "分工", replies: [reply(.done)],
                               tasks: [GroupAssignment(botID: bots[1].id, instruction: "开发")])
        XCTAssertEqual(group.status(of: lead.id), .reviewing)
        XCTAssertEqual(group.status(of: bots[1].id), .idle)
    }

    func testFollowUpDoesNotDefaultToEveryoneOrAuthorizeMoreHistory() throws {
        let bots = BotProfile.examples(Service.presets[0])
        let reply = GroupReply(id: UUID(), bot: bots[1], task: "", text: "引用",
                               summary: false, stale: false, error: nil, state: .done)
        var config = GroupConfig(members: [bots[0].id])
        config.all = true
        var draft = Draft(text: "再说说")
        draft.followUp(on: reply, members: config.members)
        XCTAssertEqual(draft.quote, reply.id)
        XCTAssertTrue(config.recipients(draft.recipients).isEmpty)
        draft.followUp(on: reply, members: bots.map(\.id))
        XCTAssertEqual(draft.recipients, [bots[1].id])
        let once = try XCTUnwrap(GroupSendScope(.send("问", history: false, quote: nil, plan: false), bots: bots))
        XCTAssertEqual(once, GroupSendScope(.send("再问", history: false, quote: nil, plan: false), bots: bots))
        XCTAssertNotEqual(once, GroupSendScope(.send("问", history: true, quote: nil, plan: false), bots: bots))
        XCTAssertNil(GroupSendScope(.send("问", history: false, quote: reply.id, plan: false), bots: bots))
        XCTAssertNil(GroupSendScope(.summary(UUID()), bots: bots))
        XCTAssertNil(GroupSendScope(.send("问", history: false, quote: nil, plan: true), bots: bots))
    }

    func testLargeGroupExchangeDoesNotTruncateSelection() {
        let replies = (0..<6).map { number in
            GroupReply(id: UUID(), bot: BotProfile(name: "成员\(number)", service: Service.presets[0]),
                       task: "", text: "答复", summary: false, stale: false, error: nil, state: .done)
        }
        let turn = GroupTurn(id: UUID(), question: "交流", replies: replies, tasks: [])
        let ids = replies.map(\.bot.id)
        let small = GroupTurn(id: UUID(), question: "交流", replies: Array(replies.prefix(3)), tasks: [])
        XCTAssertEqual(small.exchangeSpeakers(nil).count, 3)
        XCTAssertEqual(small.exchangeSpeakers([ids[0], ids[2]]).map(\.id), [ids[0], ids[2]])
        XCTAssertTrue(small.exchangeSpeakers([]).isEmpty)
        XCTAssertTrue(small.exchangeSpeakers([ids[0]]).isEmpty)
        XCTAssertTrue(turn.exchangeSpeakers(nil).isEmpty)
        XCTAssertTrue(turn.exchangeSpeakers(ids).isEmpty)
        XCTAssertTrue(turn.exchangeSpeakers([ids[0], UUID()]).isEmpty)
        XCTAssertEqual(turn.exchangeSpeakers([ids[5], ids[1]]).map(\.id), [ids[1], ids[5]])
    }

    func testSingleExchangeUsesOnlyCompletedAnswers() throws {
        let bots = BotProfile.examples(Service.presets[0])
        func answer(_ i: Int, _ state: GroupReply.State, to: UUID? = nil) -> GroupReply {
            GroupReply(id: UUID(), bot: bots[i], task: "", text: "答复", summary: false, stale: false,
                       error: nil, state: state, replyTo: to)
        }
        var turn = GroupTurn(id: UUID(), question: "讨论", replies: [answer(0, .done)], tasks: [])
        XCTAssertTrue(turn.speakers.isEmpty)
        turn.replies += [answer(1, .running), answer(2, .done)]
        XCTAssertTrue(turn.speakers.isEmpty)
        turn.replies[1] = answer(1, .failed)
        XCTAssertEqual(turn.speakers, [bots[0], bots[2]])
        let original = turn.replies[2].id
        turn.replies.append(answer(0, .running, to: original))
        let group = AgentGroup(config: GroupConfig(members: bots.map(\.id)), turns: [turn], plan: nil)
        XCTAssertEqual(group.status(of: bots[0].id), .responding)
        XCTAssertFalse(turn.canSummarize)
        turn.replies[3] = answer(0, .done, to: original)
        turn.replies.append(answer(2, .stopped, to: turn.replies[3].id))
        let saved = try JSONDecoder().decode(GroupTurn.self, from: JSONEncoder().encode(turn))
        XCTAssertTrue(saved.speakers.isEmpty)
        XCTAssertTrue(saved.canSummarize)
        XCTAssertEqual(saved.answers.count, 3)
        XCTAssertEqual(saved.exchange.map(\.replyTo), [original, saved.replies[3].id])
    }

    func testInterleavedMemberUpdates() {
        let bots = BotProfile.examples(Service.presets[0])
        var turn = GroupTurn(id: UUID(), question: "检查", replies: bots.map {
            GroupReply(id: UUID(), bot: $0, task: "", text: "", summary: false, stale: false, error: nil, state: .running)
        }, tasks: [])
        let reply = turn.replies[1].id
        let first = GroupUpdate(chat: UUID(), turn: turn.id, attempt: reply, offset: 0, text: "好")
        turn.append(first)
        turn.append(first)
        turn.append(GroupUpdate(chat: first.chat, turn: turn.id, attempt: UUID(), offset: 3, text: "迟到"))
        turn.append(GroupUpdate(chat: first.chat, turn: turn.id, attempt: reply, offset: 3, text: "的"))
        XCTAssertEqual(turn.replies.map(\.text), ["", "好的", ""])
    }

    @MainActor
    func testMemberEditorOnlyRoutesStandardWindow() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ChatStore(directory: dir)
        defer { store.shutdown() }
        let bots = BotProfile.examples(Service.presets[0])
        let group = AgentGroup(config: GroupConfig(members: bots.map(\.id)), turns: [], plan: nil)
        var destination: Panel?
        func makeTeam(compact: Bool) -> ProjectTeamView {
            ProjectTeamView(store: store, chat: store.library.current, group: group, compact: compact,
                            initial: "", settings: {}, close: {}, legacy: {},
                            editBot: { destination = .editBot($0) })
        }
        XCTAssertNil(makeTeam(compact: true).memberEditor)
        let editor = try XCTUnwrap(makeTeam(compact: false).memberEditor)
        editor(bots[1].id)
        XCTAssertEqual(destination, .editBot(bots[1].id))
        XCTAssertNotEqual(destination?.id, Panel.bots.id)
        XCTAssertNotEqual(destination?.id, Panel.editBot(bots[0].id).id)
    }

    @MainActor
    func testGroupWindows() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ChatStore(directory: dir)
        defer { store.shutdown() }
        let bots = BotProfile.examples(Service.presets[0])
        XCTAssertTrue(store.saveBots(bots))
        let config = GroupConfig(members: bots.map(\.id))
        XCTAssertTrue(store.saveGroup(id: nil, name: "产品评审组", project: nil, config: config))
        var chat = store.library.current
        var group = try XCTUnwrap(chat.group)
        let replies = ["先保留侧栏的未读标记。用户回到原对话并看到完整回复后再清除。",
                       "按对话存储最后读到的回复 ID，避免切换窗口时误标已读。",
                       "用实心点和「有新回复」的辅助功能标签。不要自动跳转或打断输入。"]
        group.turns = [GroupTurn(id: UUID(), question: "我不在当前对话时，怎样提醒才不打扰？",
                                 replies: zip(bots, replies).map {
            GroupReply(id: UUID(), bot: $0, task: "", text: $1, summary: false, stale: false, error: nil, state: .done)
        }, tasks: [])]
        chat.group = group
        let folder = dir.appendingPathComponent(".agents/skills/ledger")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("---\nname: ledger-checks\ndescription: 核对金额、空值和跨月边界\n---\n检查业务规则".utf8)
            .write(to: folder.appendingPathComponent("SKILL.md"))
        let other = dir.appendingPathComponent(".agents/skills/swift-ui")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("---\nname: swift-ui\ndescription: 检查界面布局与无障碍支持\n---\n检查界面".utf8)
            .write(to: other.appendingPathComponent("SKILL.md"))
        let catalog = try store.installer.agentSkills(home: dir)
        XCTAssertEqual(Set(catalog.map(\.name)), ["ledger-checks", "swift-ui"])
        let skill = try XCTUnwrap(catalog.first { $0.name == "ledger-checks" })
        var capability = BotCapability()
        capability.bindings = [try SkillBinding(skill: skill, text: store.installer.skillReference(skill).text)]
        for compact in [true, false] {
            let palette = Palette(compact ? .dark : .light, accent: .clay, glass: false)
            func check<V: View>(_ name: String, _ content: V, width: CGFloat, height: CGFloat) async throws {
                let view = content.environment(\.inkPalette, palette).environment(\.colorScheme, compact ? .dark : .light)
                    .foregroundStyle(palette.ink).background(palette.canvas)
                let host = NSHostingView(rootView: view)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = host
                defer { window.contentView = nil }
                try await Task.sleep(for: .milliseconds(220))
                host.layoutSubtreeIfNeeded()
                XCTAssertLessThanOrEqual(host.fittingSize.width, width + 1)
                XCTAssertLessThanOrEqual(host.fittingSize.height, height + 1)
                if let path = ProcessInfo.processInfo.environment["MOWEN_GROUP_PREVIEW"],
                   let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])?.write(
                        to: URL(fileURLWithPath: path).appendingPathComponent("\(name)-\(compact).png"))
                }
            }
            for page in [Panel.groupSettings, .bots] {
                try await check(page == .bots ? "bots" : "groupSettings", GroupSettings(store: store, page: page, compact: compact, connect: {}),
                                width: compact ? 326 : 510, height: compact ? 398 : 570)
            }
            if !compact {
                try await check("editBot", GroupSettings(store: store, page: .bots, compact: false,
                                                         connect: {}, initialBotID: bots[1].id),
                                width: 510, height: 570)
                try await check("sidebar", HistorySidebar(store: store, groups: [], fold: {}, search: {}, activity: {},
                                                          settings: {}, navigate: { _ in }, manageBots: {},
                                                          rename: { _ in }, delete: { _ in }), width: 224, height: 530)
            }
            let skillWidth: CGFloat = compact ? 290 : 460
            try await check("skills", BotSkillPicker(capability: .constant(capability), skills: { catalog },
                                                     instructions: { try store.installer.skillReference($0).text })
                .padding(10).frame(width: skillWidth, height: 340, alignment: .topLeading),
                width: skillWidth, height: 340)
            let w: CGFloat = compact ? 340 : 760
            let h: CGFloat = compact ? 430 : 620
            try await check("missingQuote", GroupConversation(store: store, chat: chat, group: group, compact: compact,
                draft: .constant(Draft(recipients: [], quote: UUID(), text: "这条回复还有效吗？")),
                settings: {}, connect: {}, editBot: { _ in })
                .frame(width: w, height: h), width: w, height: h)
            if let path = ProcessInfo.processInfo.environment["MOWEN_DYNAMIC_SAMPLE"] {
                let t = try JSONDecoder().decode(ProjectRun.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
                if t.schema == 8 && t.phase == "ready" && t.candidate?.review == nil {
                    XCTAssertTrue(t.needsReview)
                }
                if t.schema == 8 && t.phase == "failed", let c = t.candidate {
                    let oversizedTest = t.tasks.contains { task in
                        guard let limit = task.spec.max_bytes, let data = c.files[task.spec.path],
                              t.live?.frozen[task.spec.path] != nil else { return false }
                        return data.utf8.count > limit
                    }
                    XCTAssertEqual(t.lockedSizeFailure, oversizedTest)
                    for task in t.tasks {
                        if let limit = task.spec.max_bytes, let data = c.files[task.spec.path], data.utf8.count > limit {
                            XCTAssertEqual(t.isFrozen(task), t.live?.frozen[task.spec.path] != nil)
                            XCTAssertEqual(t.lane(task), .pending)
                            XCTAssertLessThan(t.completedCount, t.tasks.count)
                        }
                    }
                    XCTAssertFalse(t.needsReview)
                }
                if t.schema == 8 && t.goal == "橘子账本 · v0.8 本地演示" {
                    let decision = try XCTUnwrap(t.live?.threads.first)
                    XCTAssertEqual(decision.locations.map(\.task), ["T1", "T4"])
                    XCTAssertEqual(decision.progress(in: t), "已验证")
                    XCTAssertEqual(decision.verified, t.candidate?.digest)
                }
                if !compact, t.candidate != nil {
                    let patch = try Delivery(run: t)
                    if let item = patch.items.first, let result = item.changes.first(where: { $0.result != nil }) {
                        let destination = dir.appendingPathComponent("export")
                        try patch.export([item.id], to: destination)
                        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent(result.path)), result.result)
                        XCTAssertThrowsError(try patch.export([item.id], to: destination))
                    }
                    try await check("delivery", DeliverySheet(store: store, chat: chat, run: t, project: nil), width: 590, height: 455)
                }
                var sample = group
                sample.projects = [t]
                var searchable = chat
                searchable.group = sample
                XCTAssertTrue(searchable.matches(t.goal))
                if let path = t.tasks.first?.spec.path, !path.isEmpty {
                    XCTAssertNotNil(searchable.searchPreview(path))
                }
                try await check("project", GroupConversation(store: store, chat: chat, group: sample, compact: compact,
                                                            draft: .constant(Draft()), settings: {}, connect: {}, editBot: { _ in })
                    .frame(width: w, height: h), width: w, height: h)
                for tab in [2,3] {
                    try await check(tab == 2 ? "board" : "review",
                                    ProjectTeamView(store: store, chat: chat, group: sample, compact: compact,
                                                    initial: "", settings: {}, close: {}, legacy: {}, editBot: { _ in }, tab: tab)
                        .frame(width: w, height: h), width: w, height: h)
                }
            }
            if let path = ProcessInfo.processInfo.environment["MOWEN_TEAM_SAMPLE"] {
                let t = try JSONDecoder().decode(TeamRun.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
                var team = group
                team.teams = [t]
                try await check("delivery", GroupConversation(store: store, chat: chat, group: team, compact: compact,
                                                               draft: .constant(Draft()), settings: {}, connect: {}, editBot: { _ in })
                    .frame(width: w, height: h), width: w, height: h)
            }
            try await check("group", GroupConversation(store: store, chat: chat, group: group, compact: compact,
                                                       draft: .constant(Draft()), settings: {}, connect: {}, editBot: { _ in })
                .frame(width: w, height: h), width: w, height: h)
            let roster = bots + (1...12).map { BotProfile(name: "测试成员\($0)", role: "设计", prompt: "测试", service: Service.presets[0]) }
            XCTAssertTrue(store.saveBots(roster))
            let many = AgentGroup(config: GroupConfig(members: roster.map(\.id)), turns: [])
            try await check("recipients", GroupConversation(store: store, chat: chat, group: many, compact: compact,
                    draft: .constant(Draft(recipients: [bots[1].id], text: "请评审这次交付")), settings: {}, connect: {},
                    editBot: { _ in }, choosing: true).frame(width: w, height: h), width: w, height: h)
            XCTAssertTrue(store.saveBots(bots))
            try await check("portraits", BotPortraitPicker(symbol: .constant("paintbrush"), compact: compact)
                .padding(14), width: compact ? 326 : 510, height: compact ? 165 : 108)
            group.turns[0].replies[1] = GroupReply(id: UUID(), bot: bots[1], task: "", text: replies[1],
                                                  summary: false, stale: false, error: nil, state: .running)
            group.turns[0].replies[2] = GroupReply(id: UUID(), bot: bots[2], task: "", text: "",
                                                  summary: false, stale: false, error: nil, state: .running)
            try await check("working", GroupConversation(store: store, chat: chat, group: group, compact: compact,
                                                         draft: .constant(Draft()), settings: {}, connect: {}, editBot: { _ in })
                .frame(width: w, height: h), width: w, height: h)
            group = try XCTUnwrap(chat.group)
            var parent = group.turns[0].replies[2].id
            for (i, text) in ["青禾，未读点可以保留。建议只有读到最后一条才消失。",
                              "小砚，我会记录最后可见的消息 ID，窗口激活时先不清除。",
                              "阿栈，这样键盘阅读也能保留进度。读屏提示一起更新。"].enumerated() {
                let reply = GroupReply(id: UUID(), bot: bots[i], task: "", text: text, summary: false,
                                       stale: false, error: nil, state: .done, replyTo: parent)
                group.turns[0].replies.append(reply)
                parent = reply.id
            }
            try await check("exchange", GroupConversation(store: store, chat: chat, group: group, compact: compact,
                                                          draft: .constant(Draft()), settings: {}, connect: {}, editBot: { _ in })
                .frame(width: w, height: h), width: w, height: h)
            group = try XCTUnwrap(chat.group)
        }
    }
}
