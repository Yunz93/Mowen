// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

@MainActor @Observable
final class RulesDraft {
    var category = "约定"
    var editing = ""
    private(set) var original: String?
    private(set) var loaded = false
    var modified: Bool { loaded && !editing.utf8.elementsEqual((original ?? "").utf8) }

    func recover(_ value: RecoveryState.Rules) {
        original = value.original
        editing = value.text
        loaded = true
    }

    func reload(at root: URL, discard: Bool = false) throws {
        guard discard || !modified else { return }
        original = try WorkspaceFiles.rules(at: root)
        editing = original ?? ""
        loaded = true
    }

    func save(at root: URL) throws {
        guard modified else { return }
        try WorkspaceFiles.saveRules(editing, at: root, original: original)
        original = editing
    }
}

struct InspectorResources: View {
    let root: URL
    @Bindable var draft: RulesDraft
    @State private var discard = false
    let store: ChatStore
    private var installer: PiRuntime { store.installer }
    let prompts: PromptLibrary
    var project: UUID? = nil
    var projects: [LocalProject] = []
    let panelPresented: Bool
    let chatOnly: Bool
    let manage: (Bool) -> Void
    let attach: (Attachment) -> Void
    let insert: (String) -> Void
    @State private var permissions: MCPPermissions?
    private var servers: [String] { permissions?.names ?? [] }
    @Environment(\.inkPalette) private var palette
    @State private var items: [PiResource] = []
    @State private var status = ""
    @State private var selected: PiResource?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            InkChoice(title: tr("资源"), selection: $draft.category, options: ["约定", "技能", "插件", "模板", "MCP"],
                      segmented: true, compact: true) { tr($0) }
            if draft.category == "约定" {
                HStack {
                    Label("AGENTS.md", systemImage: "doc.text").font(.inkTitle(13))
                    Spacer()
                    if draft.modified {
                        Button(tr("还原…")) { discard = true }
                    }
                    Button(draft.original == nil ? tr("创建") : tr("保存")) {
                        do {
                            try draft.save(at: root)
                            status = tr("已保存到工作目录。")
                        } catch { status = error.localizedDescription }
                    }.disabled(!draft.modified)
                }
                LiteralTextEditor(text: $draft.editing).padding(8).disabled(!draft.loaded)
                    .inkSurface()
                Text(tr("保存只修改本地文件。添加到输入框后，发送时会将约定交给模型。"))
                    .font(.caption).foregroundStyle(palette.muted)
                Button(tr("添加到输入框")) {
                    do { attach(try Attachment(name: "AGENTS.md", text: draft.editing)) }
                    catch { status = error.localizedDescription }
                }.disabled(draft.editing.isEmpty)
            } else if draft.category == "模板" {
                PromptTemplates(library: prompts, compact: false, insert: insert)
            } else if draft.category == "MCP" {
                HStack {
                    Text(tr("已配置的服务")).font(.inkTitle(13))
                    Spacer()
                    Button(tr("管理…")) { manage(true) }
                }
                if servers.isEmpty { Text(tr("暂无 MCP 服务")).foregroundStyle(palette.muted) }
                ScrollView {
                    ForEach(servers, id: \.self) { server in
                        HStack {
                            Label(server, systemImage: "server.rack")
                            Spacer()
                            Text(permissions?.scope(for: server).label ?? "").foregroundStyle(palette.muted)
                        }
                    }
                }
            } else if draft.category == "技能" {
                AgentSkillsList(project: project, store: store, chatOnly: chatOnly, panelPresented: panelPresented,
                                attach: attach, changed: reload)
            } else {
                HStack {
                    Text(tr("Pi 引擎") + " " + installer.activeVersion).font(.inkTitle(13))
                    Spacer()
                    Button(tr("安装与更新…")) { manage(false) }
                }
                let matches = items.filter(\.hasPlugin)
                ScrollView {
                    if matches.isEmpty {
                        Text(tr("暂无插件")).foregroundStyle(palette.muted).padding(.top, 24)
                    } else {
                        PanelGroup {
                            ForEach(matches) { item in
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.name).fontWeight(.medium).lineLimit(2)
                                        Text([tr(item.kind), tr(item.version)].joined(separator: " · ")).font(.caption).foregroundStyle(palette.muted)
                                    }
                                    Spacer()
                                    Button(item.scope.label) { selected = item }
                                }.padding(.vertical, 12)
                                if matches.last?.id != item.id { InkRule() }
                            }
                        }
                    }
                }
                Text(tr("加载范围从下一轮生效。"))
                    .font(.caption).foregroundStyle(palette.muted)
            }
            if !status.isEmpty { Text(status).font(.callout) }
        }
        .padding(InkLayout.inset)
        .inkConfirmation(tr("放弃未保存的修改？"), isPresented: $discard, symbol: "arrow.uturn.backward",
                         confirm: tr("还原"), destructive: true,
                         message: tr("将重新读取工作目录中的 AGENTS.md。")) {
            do { try draft.reload(at: root, discard: true); status = "" }
            catch { status = error.localizedDescription }
        }
        .onAppear {
            do {
                try draft.reload(at: root)
            } catch { status = error.localizedDescription }
        }
        .onChange(of: panelPresented, initial: true) { if !panelPresented { reload() } }
        .onChange(of: draft.category) { status = "" }
        .inkSheet(item: $selected) { item in
            ExtensionScopeEditor(name: item.name, scope: item.scope, projects: projects, compact: false) { scope in
                selected = nil
                do { try installer.setScope(scope, for: item); reload() }
                catch { status = error.localizedDescription }
            }
        }
    }

    private func reload() {
        items = []
        permissions = nil
        do { items = try installer.resources(); permissions = try MCPPermissions(installer.mcpText()) }
        catch { status = tr("无法读取资源清单。") }
    }
}

struct AgentSkillsList: View {
    let project: UUID?
    let store: ChatStore
    private var installer: PiRuntime { store.installer }
    let chatOnly: Bool
    let panelPresented: Bool
    let attach: (Attachment) -> Void
    let changed: () -> Void
    @Environment(\.inkPalette) private var palette
    @State private var query = ""
    @State private var skills: [AgentSkill] = []
    @State private var loading = true
    @State private var refresh = UUID()
    @State private var error: String?
    @State private var pending: AgentSkill?
    @State private var syncing: AgentSkill?
    @State private var tool: SkillUpdateTool?
    @State private var sharedUpdates = false
    @State private var updating: String?
    @State private var status = ""

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
            TextField(tr("搜索本机技能"), text: $query).textFieldStyle(.plain)
            if !query.isEmpty {
                IconControl(symbol: "xmark.circle.fill", title: tr("清除"), size: 20) { query = "" }
            }
            IconControl(symbol: "arrow.clockwise", title: tr("刷新"), size: 24) { status = ""; refresh = UUID() }
                .disabled(updating != nil)
        }
        .padding(.horizontal, 10).padding(.vertical, 5).inkSurface()

        if let tool {
            Button { sharedUpdates = true } label: {
                Label(tr("本机技能更新"), systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.link).disabled(updating != nil)
            .inkSheet(isPresented: $sharedUpdates) {
                SharedSkillUpdates(tool: tool, changed: reloadSkills)
            }
        }
        if let error { Text(error).font(.callout).foregroundStyle(palette.warning) }
        if !status.isEmpty { Text(status).font(.callout).foregroundStyle(palette.muted) }
        let matches = skills.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) ||
                $0.summary.localizedCaseInsensitiveContains(query)
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if loading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding()
                } else if matches.isEmpty && error == nil {
                    Text(query.isEmpty ? tr("未发现技能。可将技能安装到 ~/.agents/skills 后刷新。") : tr("未找到匹配的技能。"))
                        .font(.callout).foregroundStyle(palette.muted).padding(.top, 12)
                } else {
                    ForEach(matches) { skill in
                        row(skill)
                        if skill.id != matches.last?.id { InkRule() }
                    }
                }
            }
        }
        Text(chatOnly ? tr("纯聊天不加载技能、插件或 MCP。") : tr("引用只会将 SKILL.md 添加到草稿。发送前可移除。"))
            .font(.caption).foregroundStyle(palette.muted)
            .onChange(of: panelPresented) { if !panelPresented { refresh = UUID() } }
            .onChange(of: project) { skills = []; pending = nil; syncing = nil; status = ""; refresh = UUID() }
            .task(id: refresh) { await load() }
            .inkSheet(item: $syncing, onDismiss: reloadSkills) { skill in
                if let source = skill.resource?.piSource {
                    LocalPiView(store: store, compact: false, close: { syncing = nil }, skillSource: source)
                }
            }
            .inkSheet(item: $pending) { skill in
                if let item = skill.resource {
                    ActionDialog(title: tr("更新技能"), symbol: "arrow.triangle.2.circlepath", confirm: tr("更新"),
                                 action: { pending = nil; update(skill, item) }) {
                        Text(verbatim: skill.name).font(.headline)
                        DialogDetail(item.source)
                        if item.git == true || item.npm {
                            Text(tr("将更新整个资源包「%@」，影响使用该包的所有会话。包中的插件会停用，需要重新启用。", item.name))
                        } else {
                            Text(tr("将从原路径重新读取 SKILL.md，不修改源文件。"))
                        }
                    }
                }
            }
    }

    private func reloadSkills() {
        refresh = UUID()
        changed()
    }

    private func update(_ skill: AgentSkill, _ item: PiResource) {
        guard updating == nil else { return }
        updating = skill.id
        error = nil
        status = tr("正在更新技能…")
        Task {
            defer { updating = nil }
            do {
                try await installer.refresh(item, requiredSkill: skill.name)
                status = tr("已更新技能「%@」。", skill.name)
                reloadSkills()
            } catch {
                status = ""
                self.error = (error as? SetupError)?.errorDescription ?? tr("操作失败，请检查来源、文件和网络。")
            }
        }
    }

    private func load() async {
        error = nil
        loading = true
        let lookup = Task.detached(priority: .userInitiated) { [project, installer] in
            (try installer.agentSkills(project: project), SkillUpdateTool())
        }
        do {
            let result = try await withTaskCancellationHandler { try await lookup.value } onCancel: { lookup.cancel() }
            guard !Task.isCancelled else { return }
            (skills, tool) = result
        } catch {
            guard !Task.isCancelled else { return }
            self.error = tr("无法读取资源清单。")
        }
        loading = false
    }

    private func row(_ skill: AgentSkill) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundStyle(palette.accent)
                Text(verbatim: skill.name).font(.inkTitle(13)).lineLimit(1).help(skill.name)
                Spacer(minLength: 0)
                if updating == skill.id {
                    ProgressView().controlSize(.small)
                } else if let resource = skill.resource {
                    Button(resource.piSource == nil ? tr("更新") : tr("同步")) {
                        if resource.piSource == nil { pending = skill } else { syncing = skill }
                    }.buttonStyle(.link).foregroundStyle(palette.accent).disabled(updating != nil)
                }
                IconControl(symbol: "folder", title: tr("在访达中显示"), size: 24) {
                    NSWorkspace.shared.activateFileViewerSelecting([skill.file])
                }
                IconControl(symbol: "plus", title: tr("添加到输入框"), size: 24) {
                    do {
                        attach(try installer.skillReference(skill, project: project))
                        error = nil
                    } catch { self.error = error.localizedDescription }
                }.disabled(chatOnly)
            }
            Text(verbatim: skill.summary).font(.callout).lineLimit(2).help(skill.summary)
            let source = skill.resource.map { item in
                item.piSource == nil ? "Pi · " + item.name + " · " + tr(item.version) : tr("从本地 Pi 同步")
            } ?? skill.source
            Text(verbatim: source).font(.caption).foregroundStyle(palette.muted).lineLimit(1).help(skill.file.path)
        }
        .padding(.vertical, 9)
    }
}
