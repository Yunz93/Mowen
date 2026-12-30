// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

extension BotProfile {
    func duplicate(in roster: [BotProfile]) -> BotProfile {
        var copy = self
        copy.id = UUID()
        let prefix = String(name.unicodeScalars.prefix(14))
        var suffix = 1
        repeat {
            copy.name = prefix + "副本" + (suffix == 1 ? "" : String(suffix))
            suffix += 1
        } while roster.contains(where: { $0.name == copy.name })
        copy.read = false
        var policy = copy.capability ?? BotCapability()
        policy.files = false
        copy.capability = policy
        return copy
    }

    var modelLabel: String {
        let provider = service.customAPI == nil ? service.providerID : (service.url?.host ?? "")
        return provider + " · " + service.model + (service.oauth ? " · OAuth" : "")
    }
}

extension AgentGroup {
    func locksBot(_ id: UUID) -> Bool {
        config.members.contains(id) && (plan != nil || projects?.last?.open == true || teams?.last?.open == true)
    }
}

struct BotUsage {
    private(set) var groups = 0
    private(set) var examples: [String] = []
    private(set) var snapshots = 0

    init(_ id: UUID, chats: [Conversation]) {
        for chat in chats {
            if chat.assistant?.bot.id == id { snapshots += 1 }
            if chat.group?.config.members.contains(id) == true {
                groups += 1
                if examples.count < 3 { examples.append(chat.title) }
            }
        }
    }

    var canDelete: Bool { groups == 0 }
}

struct GroupSettings: View {
    let store: ChatStore
    let page: Panel
    let compact: Bool
    let connect: () -> Void
    var initialBotID: UUID?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inkPalette) private var palette
    @State private var bots: [BotProfile] = []
    @State private var models: [Service] = []
    @State private var editing: BotProfile?
    @State private var section = 0
    @State private var name = ""
    @State private var project: UUID?
    @State private var config = GroupConfig(members: [])
    @State private var issue: String?
    @State private var loaded = false
    @State private var deleting = false

    private var lockedBy: String? {
        guard let id = editing?.id else { return nil }
        return store.library.chats.first { $0.group?.locksBot(id) == true }?.title
    }

    private var title: String {
        if let b = editing {
            return bots.contains { $0.id == b.id } ? "编辑 Bot · " + String(b.name.prefix(compact ? 6 : 14)) : "新建 Bot"
        }
        return page == .bots ? "Bot 管理" : "群设置"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: title, symbol: "person.2", compact: compact) {
                IconControl(symbol: "xmark", title: "关闭") { dismiss() }
            }
            let lock = lockedBy
            if editing != nil {
                Picker("编辑内容", selection: $section) {
                    Text("基本资料").tag(0)
                    Text("协作技能").tag(1)
                    Text("执行权限").tag(2)
                }.pickerStyle(.segmented).labelsHidden()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let bot = editing {
                        botEditor(Binding(get: { editing ?? bot }, set: { editing = $0 }))
                            .disabled(lock != nil)
                    } else {
                        if page != .bots { groupFields }
                        roster
                        if page != .bots { defaults }
                    }
                }.padding(3)
            }.scrollBounceBehavior(.basedOnSize).id(section)
            if let issue { PanelNote(text: issue, warning: true) }
            if editing != nil {
                if let lock {
                    PanelNote(text: "「\(lock.prefix(18))」有未结束的协作或分工草稿，当前仅可查看。", warning: true)
                }
                PanelActions(confirm: "保存 Bot", enabled: lock == nil,
                             back: initialBotID == nil ? { editing = nil; issue = nil } : nil, action: saveBot)
            } else if page != .bots {
                PanelActions(confirm: "保存",
                             enabled: !config.members.isEmpty && config.members.contains(config.lead),
                             action: saveGroup)
            } else {
                HStack { Spacer(); Button("完成") { dismiss() }.buttonStyle(DialogButtonStyle(kind: .primary)) }
            }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : 510, height: compact ? 398 : 570)
        .alert("从资料库删除「\(editing?.name ?? "")」？", isPresented: $deleting) {
            Button("取消", role: .cancel) {}
            Button("删除 Bot", role: .destructive) {
                guard let bot = editing, BotUsage(bot.id, chats: store.library.chats).canDelete,
                      persist(bots.filter { $0.id != bot.id }) else { return }
                membership(bot.id).wrappedValue = false
                editing = nil
            }
        } message: {
            Text("新对话将无法再选择此 Bot。已有对话和保存的 Bot 配置会保留。")
        }
        .onAppear(perform: load)
        .onChange(of: editing?.id) { _, _ in section = 0 }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        let chat = store.library.current
        models = VerifiedModels(store).groups(current: chat.service).flatMap(\.services)
        bots = store.library.bots ?? []
        project = chat.project
        if let initialBotID {
            editing = bots.first { $0.id == initialBotID }
            if editing == nil { issue = "此 Bot 已不在资料库中，请从列表选择其他成员。" }
            return
        }
        if page == .groupSettings, let group = chat.group {
            config = group.config
            name = chat.name
        }
    }

    @ViewBuilder private var groupFields: some View {
        TextField("群名称", text: $name).inkField()
        TextField("群目标（可选）", text: $config.goal, axis: .vertical).lineLimit(2...4).inkField()
    }

    private var roster: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(page == .bots ? "我的 Bot · \(bots.count)" : "群成员 · \(config.members.count)").fontWeight(.medium)
                Spacer()
                Button {
                    issue = nil
                    editing = BotProfile(symbol: BotPortrait.suggested(for: bots).rawValue,
                                         service: models.first ?? store.library.current.service)
                } label: {
                    Label("新建 Bot", systemImage: "plus").fontWeight(.medium)
                        .padding(.horizontal, 10).frame(height: 28)
                        .background(palette.accent.opacity(0.09), in: Capsule())
                }.buttonStyle(.plain).foregroundStyle(palette.accent)
            }
            if bots.isEmpty {
                Button("添加三位示例 Bot") {
                    _ = persist(BotProfile.examples(models.first ?? store.library.current.service))
                }
            }
            PanelGroup {
                ForEach(bots) { bot in
                    HStack(spacing: 10) {
                        if page != .bots {
                            Toggle("加入群聊", isOn: membership(bot.id)).toggleStyle(.checkbox).labelsHidden()
                        }
                        Button { editing = bot; issue = nil } label: {
                            HStack(spacing: 10) {
                                BotAvatar(bot: bot)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(bot.name).fontWeight(.medium)
                                        Text(bot.role).foregroundStyle(palette.muted)
                                        if bot.capability?.available == false { Text("暂停接单").font(.caption).foregroundStyle(palette.warning) }
                                    }.lineLimit(1)
                                    Text(models.contains(bot.service) ? bot.modelLabel : "待连接 · " + bot.service.model)
                                        .font(.caption).foregroundStyle(palette.muted).lineLimit(1)
                                }
                                Spacer()
                                if !compact, let pins = bot.capability?.bindings, !pins.isEmpty {
                                    Label("\(pins.count)", systemImage: "books.vertical").font(.callout)
                                        .foregroundStyle(palette.muted).help(pins.map(\.name).joined(separator: "、"))
                                }
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.muted)
                            }.contentShape(Rectangle()).navigationHighlight()
                        }.buttonStyle(.plain).help("编辑 Bot")
                        if page == .bots && !compact {
                            IconControl(symbol: "doc.on.doc", title: "复制 Bot", size: 26) {
                                editing = bot.duplicate(in: bots); issue = nil
                            }
                        }
                    }.padding(.vertical, compact ? 7 : 11)
                    if bot.id != bots.last?.id { InkRule() }
                }
            }
            if models.isEmpty {
                HStack {
                    Text("可先配置角色，发送前需验证模型。").font(.caption).foregroundStyle(palette.muted)
                    Spacer(minLength: 0)
                    Button("连接模型", action: connect).buttonStyle(.plain).foregroundStyle(palette.accent)
                }
            }
        }
    }

    private func membership(_ id: UUID) -> Binding<Bool> {
        Binding(get: { config.members.contains(id) }, set: { selected in
            if selected {
                config.members.append(id)
                if config.members.count == 1 { config.lead = id }
            } else {
                config.members.removeAll { $0 == id }
                if id == config.lead, let first = config.members.first { config.lead = first }
            }
        })
    }

    @ViewBuilder private var defaults: some View {
        Picker("主理人", selection: $config.lead) {
            if !config.members.contains(config.lead) { Text("请选择").tag(config.lead) }
            ForEach(bots.filter { config.members.contains($0.id) }) { Text($0.name).tag($0.id) }
        }
        Picker("默认发送给", selection: $config.all) {
            Text("仅主理人").tag(false)
            Text("全员并行").tag(true)
        }
        if project != nil {
            Toggle("允许已配置只读的成员请求读取项目", isOn: $config.read)
            Text("每次读取都需批准。结果会发给该成员的模型。").font(.caption).foregroundStyle(palette.muted)
        }
    }

    @ViewBuilder private func botEditor(_ b: Binding<BotProfile>) -> some View {
        let bot = b.wrappedValue
        let cap = Binding<BotCapability>(get: { b.wrappedValue.capability ?? BotCapability() },
                                         set: { b.wrappedValue.capability = $0 })
        if section == 1 {
            BotSkillPicker(capability: cap, skills: { try store.installer.agentSkills(project: project) },
                           instructions: { try store.installer.skillReference($0, project: project).text })
                .id(bot.id)
        } else if section == 2 {
            Text("自主协作").font(.headline)
            PanelGroup {
                Toggle("接受协作任务", isOn: cap.available).toggleStyle(.switch).frame(height: 42)
                InkRule()
                Toggle("允许交付项目文件", isOn: cap.files).toggleStyle(.switch).frame(height: 42)
                InkRule()
                Stepper("最多并行 \(cap.wrappedValue.capacity) 项", value: cap.capacity, in: 1...2).frame(height: 42)
            }
            Text("交付文件仍需逐版授权。").font(.callout).foregroundStyle(palette.muted)
            Text("普通群聊").font(.headline)
            Picker("工具权限", selection: b.read) {
                Text("纯聊天").tag(false)
                Text("项目只读").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
        } else {
            BotPortraitPicker(symbol: b.symbol, compact: compact)
            TextField("名称", text: b.name).inkField()
            TextField("职责，例如工程师", text: b.role).inkField()
            Picker("模型", selection: b.service) {
                if !models.contains(bot.service) { Text("待连接 · " + bot.service.model).tag(bot.service) }
                ForEach(models, id: \.self) { service in
                    Text(BotProfile(service: service).modelLabel).tag(service)
                }
            }
            Text("角色指令").font(.headline)
            TextEditor(text: b.prompt).font(.body).scrollContentBackground(.hidden)
                .frame(minHeight: 84).padding(8).inkSurface(10)
            Text("分工偏好").font(.headline)
            TextField("擅长领域，留空时参考职责", text: cap.skills).inkField()
            TextField("擅长交付，例如接口、测试、研究报告", text: cap.outputs).inkField()
            TextField("避免领域或不适合的任务", text: cap.avoid).inkField()
            usage(bot)
        }
    }

    @ViewBuilder private func usage(_ bot: BotProfile) -> some View {
        if bots.contains(where: { $0.id == bot.id }) {
            let usage = BotUsage(bot.id, chats: store.library.chats)
            if usage.snapshots > 0 {
                PanelNote(text: "\(usage.snapshots) 个单聊保留了此 Bot 的配置，编辑或删除资料不会改变这些对话。")
            }
            if usage.canDelete {
                Button("删除 Bot", role: .destructive) { deleting = true }
            } else {
                let names = usage.examples.joined(separator: "、")
                PanelNote(text: "已加入 \(usage.groups) 个群聊，移出全部群聊后才可删除。修改会在下一轮生效。\n" + names + (usage.groups > usage.examples.count ? " 等" : ""))
            }
        }
    }

    private func persist(_ updated: [BotProfile]) -> Bool {
        guard (store.library.bots ?? []) == bots else {
            issue = "Bot 资料已变化，请重新打开后再编辑。"
            return false
        }
        guard store.saveBots(updated) else {
            issue = store.commandError ?? store.storageError ?? "保存 Bot 失败。"
            store.dismissCommandError()
            return false
        }
        bots = updated
        issue = nil
        return true
    }

    private func saveBot() {
        guard var b = editing, lockedBy == nil else { return }
        b.name = b.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var next = bots
        let added = !next.contains { $0.id == b.id }
        if let i = next.firstIndex(where: { $0.id == b.id }) { next[i] = b } else { next.append(b) }
        guard persist(next) else { return }
        if initialBotID != nil { dismiss(); return }
        if added && page != .bots { membership(b.id).wrappedValue = true }
        editing = nil
    }

    private func saveGroup() {
        guard (store.library.bots ?? []) == bots else {
            issue = "成员资料已变化，请重新打开群设置。"
            return
        }
        let id = page == .groupSettings ? store.library.selected : nil
        if store.saveGroup(id: id, name: name, project: project, config: config) { dismiss() }
        else {
            issue = store.commandError ?? store.storageError ?? "保存群设置失败。"
            store.dismissCommandError()
        }
    }
}

struct BotSkillPicker: View {
    @Environment(\.inkPalette) private var p
    @Binding var capability: BotCapability
    let skills: () throws -> [AgentSkill]
    let instructions: (AgentSkill) throws -> String
    @State private var catalog = [AgentSkill]()
    @State private var query = ""
    @State private var issue: String?
    private var pins: [SkillBinding] { capability.bindings ?? [] }
    private var available: [AgentSkill] {
        let bound = Set(pins.map(\.id))
        return catalog.filter { !bound.contains($0.name) &&
            (query.isEmpty || ($0.name + $0.summary).localizedCaseInsensitiveContains(query)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("已绑定").font(.headline)
                Spacer()
                Text("\(pins.count) / 12").monospacedDigit().foregroundStyle(p.muted)
            }
            if !pins.isEmpty {
                PanelGroup {
                    ForEach(pins) { pin in
                        HStack {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(p.accent)
                            Text(pin.name).fontWeight(.medium).lineLimit(1).help(pin.summary)
                            if !catalog.contains(where: { $0.name == pin.name }) { Text("不可用").foregroundStyle(p.warning) }
                            Spacer()
                            IconControl(symbol: "minus.circle", title: "移除 " + pin.name, size: 26) {
                                let rest = pins.filter { $0.id != pin.id }
                                capability.bindings = rest.isEmpty ? nil : rest
                                issue = nil
                            }.foregroundStyle(p.muted)
                        }.padding(.vertical, 5)
                        if pin.id != pins.last?.id { InkRule() }
                    }
                }
            }
            Text("主理人按简介分工，每项任务最多读取 3 份技能正文。不会执行附带脚本。")
                .font(.callout).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(p.muted)
                TextField("搜索技能名称或简介", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(p.muted).accessibilityLabel("清空搜索")
                }
            }.padding(9).inkSurface(9)
            if let issue { Text(issue).foregroundStyle(p.warning) }
            let entries = available
            if entries.isEmpty {
                Text(catalog.isEmpty ? "当前项目暂无可用技能" : query.isEmpty ? "已绑定全部可用技能" : "没有匹配的技能")
                    .foregroundStyle(p.muted)
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(entries) { item in
                    Button { add(item) } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name).fontWeight(.medium).lineLimit(1)
                                Text(item.summary).font(.callout).foregroundStyle(p.muted).lineLimit(2)
                            }.multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            Image(systemName: "plus.circle").font(.title3).foregroundStyle(p.accent)
                        }.padding(.vertical, 10).padding(.horizontal, 4).contentShape(Rectangle()).navigationHighlight()
                    }.buttonStyle(.plain).disabled(pins.count >= 12).help(item.summary)
                    if item.id != entries.last?.id { InkRule() }
                }
            }
        }.onAppear {
            do { catalog = try skills() }
            catch { issue = error.localizedDescription }
        }
    }

    private func add(_ item: AgentSkill) {
        do {
            let body = try instructions(item)
            capability.bindings = pins + [try SkillBinding(skill: item, text: body)]
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}
