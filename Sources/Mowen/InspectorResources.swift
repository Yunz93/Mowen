import ChatCore
import SwiftUI

struct InspectorResources: View {
    let root: URL
    let installer: PiRuntime
    let panelPresented: Bool
    let manage: (Bool) -> Void
    let attach: (Attachment) -> Void
    let insert: (String) -> Void
    @State private var servers: [String] = []
    @Environment(\.inkPalette) private var palette
    @State private var category = "约定"
    @State private var items: [PiResource] = []
    @State private var editing = ""
    @State private var original: String?
    @State private var loaded = false
    @State private var status = ""
    @State private var selected: PiResource?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("资源", selection: $category) {
                ForEach(["约定", "技能", "插件", "模板", "MCP"], id: \.self) { Text($0) }
            }.labelsHidden().pickerStyle(.segmented)
            if category == "约定" {
                HStack {
                    Label("AGENTS.md", systemImage: "doc.text").font(.inkTitle(13))
                    Spacer()
                    Button(original == nil ? "创建" : "保存") {
                        do {
                            try WorkspaceFiles.saveRules(editing, at: root, original: original)
                            original = editing
                            status = "已保存到工作目录。"
                        } catch { status = error.localizedDescription }
                    }.disabled(!loaded || editing == original || (original == nil && editing.isEmpty))
                }
                LiteralTextEditor(text: $editing).padding(8).disabled(!loaded)
                    .inkSurface()
                Text("保存只修改本地文件。添加到输入框后，发送时会将约定交给模型。")
                    .font(.caption).foregroundStyle(palette.muted)
                Button("添加到输入框") {
                    do { attach(try Attachment(name: "AGENTS.md", text: editing)) }
                    catch { status = error.localizedDescription }
                }.disabled(editing.isEmpty)
            } else if category == "模板" {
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
                    }.buttonStyle(.plain).help("添加到输入框")
                }
            } else if category == "MCP" {
                HStack {
                    Text("已配置的服务").font(.inkTitle(13))
                    Spacer()
                    Button("管理…") { manage(true) }
                }
                if servers.isEmpty { Text("暂无 MCP 服务").foregroundStyle(palette.muted) }
                ForEach(servers, id: \.self) { server in Label(server, systemImage: "server.rack") }
            } else {
                HStack {
                    Text("内置 Pi " + PiRuntime.version).font(.inkTitle(13))
                    Spacer()
                    Button("安装与更新…") { manage(false) }
                }
                let matches = items.filter { $0.kind.contains(category) }
                ScrollView {
                    if matches.isEmpty {
                        Text("暂无" + category).foregroundStyle(palette.muted).padding(.top, 24)
                    } else {
                        PanelGroup {
                            ForEach(matches) { item in
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.name).fontWeight(.medium).lineLimit(2)
                                        Text(item.version).font(.caption).foregroundStyle(palette.muted)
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
                Text("更改对所有会话生效，从下一次请求开始使用。")
                    .font(.caption).foregroundStyle(palette.muted)
            }
            if !status.isEmpty { Text(status).font(.callout) }
        }
        .padding(InkLayout.inset)
        .onAppear {
            do {
                original = try WorkspaceFiles.rules(at: root)
                editing = original ?? ""
                loaded = true
            } catch { status = error.localizedDescription }
        }
        .onChange(of: panelPresented, initial: true) { if !panelPresented { reload() } }
        .onChange(of: category) { status = "" }
        .alert("启用资源？", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
               presenting: selected) { item in
            Button("取消", role: .cancel) {}
            Button("启用") { toggle(item) }
        } message: { item in
            Text("请确认信任“\(item.name)”。插件可执行本机代码，技能可影响模型行为。")
        }
    }

    private func reload() {
        do { items = try installer.resources(); servers = try installer.mcpNames() }
        catch { status = "无法读取资源清单。" }
    }

    private func toggle(_ item: PiResource) {
        do { try installer.toggle(item); reload() }
        catch { status = error.localizedDescription }
    }
}
