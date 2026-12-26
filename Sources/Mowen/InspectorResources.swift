import ChatCore
import SwiftUI

@MainActor @Observable
final class RulesDraft {
    var category = "约定"
    var editing = ""
    private(set) var original: String?
    private(set) var loaded = false
    var modified: Bool { loaded && editing != (original ?? "") }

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
    let installer: PiRuntime
    let panelPresented: Bool
    let manage: (Bool) -> Void
    let attach: (Attachment) -> Void
    let insert: (String) -> Void
    @State private var servers: [String] = []
    @Environment(\.inkPalette) private var palette
    @State private var items: [PiResource] = []
    @State private var status = ""
    @State private var selected: PiResource?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(tr("资源"), selection: $draft.category) {
                ForEach(["约定", "技能", "插件", "模板", "MCP"], id: \.self) { Text(tr($0)).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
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
                ForEach(QuickPrompt.templates) { item in
                    Button { insert(item.body) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(item.title).font(.inkTitle(13))
                                Spacer()
                                Text("/" + item.id).foregroundStyle(palette.accent)
                            }
                            Text(item.body).font(.callout).foregroundStyle(palette.muted)
                        }.padding(12).inkSurface()
                    }.buttonStyle(.plain).help(tr("添加到输入框"))
                }
            } else if draft.category == "MCP" {
                HStack {
                    Text(tr("已配置的服务")).font(.inkTitle(13))
                    Spacer()
                    Button(tr("管理…")) { manage(true) }
                }
                if servers.isEmpty { Text(tr("暂无 MCP 服务")).foregroundStyle(palette.muted) }
                ForEach(servers, id: \.self) { server in Label(server, systemImage: "server.rack") }
            } else {
                HStack {
                    Text(tr("Pi 引擎") + " " + installer.activeVersion).font(.inkTitle(13))
                    Spacer()
                    Button(tr("安装与更新…")) { manage(false) }
                }
                let matches = items.filter { $0.kind.contains(draft.category) }
                ScrollView {
                    if matches.isEmpty {
                        Text(draft.category == "技能" ? tr("暂无技能") : tr("暂无插件")).foregroundStyle(palette.muted).padding(.top, 24)
                    } else {
                        PanelGroup {
                            ForEach(matches) { item in
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.name).fontWeight(.medium).lineLimit(2)
                                        Text(tr(item.version)).font(.caption).foregroundStyle(palette.muted)
                                    }
                                    Spacer()
                                    Toggle(item.name, isOn: Binding(get: { item.enabled }, set: { _ in
                                        if item.enabled { toggle(item) } else { selected = item }
                                    })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                                }.padding(.vertical, 12)
                                if matches.last?.id != item.id { InkRule() }
                            }
                        }
                    }
                }
                Text(tr("更改对所有会话生效，从下一次请求开始使用。"))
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
            ActionDialog(title: tr("启用资源"), symbol: "puzzlepiece.extension", confirm: tr("启用"), action: {
                selected = nil
                toggle(item)
            }) {
                DialogDetail(item.name)
                Text(tr("请确认你信任此资源。插件可执行本机代码，技能可影响模型行为。"))
            }
        }
    }

    private func reload() {
        do { items = try installer.resources(); servers = try installer.mcpNames() }
        catch { status = tr("无法读取资源清单。") }
    }

    private func toggle(_ item: PiResource) {
        do { try installer.toggle(item); reload() }
        catch { status = error.localizedDescription }
    }
}
