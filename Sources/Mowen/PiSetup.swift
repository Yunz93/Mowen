import SwiftUI
import ChatCore
import UniformTypeIdentifiers

@MainActor
struct PiSetup: View {
    @Environment(\.inkPalette) private var palette
    let store: ChatStore
    let compact: Bool
    let done: () -> Void
    var openMCP = false
    private var installer: PiRuntime { store.installer }
    @State private var page = 0
    @State private var task: Task<Void, Never>?
    @State private var status = ""
    @State private var mcp = ""
    @State private var git = ""
    @State private var version: String?
    @State private var resources: [PiResource] = []
    @State private var query = ""
    @State private var results: [PackageInfo] = []
    @State private var importing = false
    @State private var pending: Action?
    private enum Action {
        case mcp, git(String), local(URL), npm(PackageInfo), update(PiResource), remove(PiResource)
        var button: String {
            switch self {
            case .mcp: return "保存并启用"
            case .update: return "更新"
            case .remove: return "移除"
            default: return "安装"
            }
        }
        var subject: String? {
            switch self {
            case .mcp: return nil
            case .git(let url): return url
            case .local(let url): return url.path
            case .npm(let item): return item.name + " " + item.version
            case .update(let item), .remove(let item): return item.name
            }
        }
        var symbol: String {
            switch self {
            case .mcp: return "server.rack"
            case .remove: return "trash"
            default: return "puzzlepiece.extension"
            }
        }
        var isRemoval: Bool {
            if case .remove = self { return true }
            return false
        }
        var dialogTitle: String { subject == nil ? "保存 MCP 配置" : button + "资源" }
        var title: String { subject.map { button + " " + $0 } ?? dialogTitle }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Pi 引擎与扩展", symbol: "puzzlepiece.extension", compact: compact) {
                Button("返回", action: done).disabled(task != nil)
            }
            Picker("功能", selection: Binding(get: { page }, set: { page = $0; status = "" })) {
                Text("引擎").tag(0)
                Text("已安装").tag(1)
                Text("发现").tag(2)
                Text("MCP").tag(3)
            }.labelsHidden().pickerStyle(.segmented).disabled(task != nil)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch page {
                    case 0: engine
                    case 1: installed
                    case 2: discover
                    default: mcpEditor
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
            }.disabled(task != nil)
            if task != nil || !status.isEmpty {
                HStack {
                    if task != nil { ProgressView().controlSize(.small) }
                    Text(status).font(.callout).lineLimit(3)
                    Spacer()
                    if task != nil { Button("取消") { task?.cancel() } }
                }
            }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth, height: compact ? 345 : 438)
        .interactiveDismissDisabled(task != nil)
        .onAppear { if openMCP { page = 3 }; reload(); mcp = (try? installer.mcpText()) ?? "" }
        .onDisappear { task?.cancel() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            if case let .success(url) = result { pending = .local(url) }
        }
        .inkSheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            if let action = pending {
                ActionDialog(title: action.dialogTitle, symbol: action.symbol, confirm: action.button,
                             destructive: action.isRemoval, compact: compact, action: {
                    pending = nil
                    apply(action)
                }) {
                    if let name = action.subject { DialogDetail(name) }
                    if case .mcp = action {
                        Text("MCP 服务可在下次使用默认或完整工具时启动本机命令或连接网络。请核对来源。")
                    } else if action.isRemoval {
                        Text("从墨问移除，保留原始文件。")
                    } else {
                        Text("插件可直接执行本机代码、读取对话和凭据。工具审批不能隔离插件代码。技能可影响模型行为。请仅使用可信来源。")
                    }
                }
            }
        }
    }

    @ViewBuilder private var engine: some View {
        PanelGroup {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("Pi 引擎", systemImage: "cpu").font(.headline)
                    Spacer()
                    Text(version.map { "内置 " + $0 } ?? "引擎资源缺失")
                        .foregroundStyle(palette.muted).monospacedDigit()
                }
                Text("随墨问更新，无需单独安装。对话保留工具记录，空闲 10 分钟后释放运行资源。")
                    .foregroundStyle(palette.muted).lineSpacing(3)
            }.padding(.vertical, 14)
            InkRule()
            Button { page = 1; status = "" } label: {
                HStack {
                    Label("技能与插件", systemImage: "puzzlepiece.extension")
                    Spacer()
                    Text("已启用 " + String(resources.filter(\.enabled).count))
                        .foregroundStyle(palette.muted)
                    Image(systemName: "chevron.right").font(.caption)
                }.frame(height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        VStack(alignment: .leading, spacing: 8) {
            Label("工具与审批", systemImage: "checkmark.shield").font(.headline)
            Text(compact ? "点输入框左侧「＋」调整工具和审批方式。" : "在输入框的盾牌菜单里调整工具和审批方式。")
            Text("纯聊天不加载技能、插件或 MCP。")
        }.font(.callout).foregroundStyle(palette.muted).padding(.horizontal, 8)
    }

    @ViewBuilder private var mcpEditor: some View {
        Text("使用 Pi 的 mcpServers 配置。支持本机命令和 HTTPS 服务，工具直接提供给模型。")
            .font(.callout)
        LiteralTextEditor(text: $mcp).padding(8)
            .inkSurface()
            .frame(height: compact ? 95 : 160)
        Text("配置明文保存在本机，请勿粘贴密钥。保存后从下一轮生效。")
            .font(.caption).foregroundStyle(.secondary)
        Button("保存并启用配置") { pending = .mcp }.buttonStyle(.borderedProminent)
    }

    @ViewBuilder private var installed: some View {
        Text("更改从下一条消息起生效。本地资源从原路径更新。").font(.callout).foregroundStyle(.secondary)
        if !resources.isEmpty {
            PanelGroup {
                ForEach(resources) { item in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name).fontWeight(.medium).lineLimit(2).help(item.name)
                            Text(item.kind + " · " + item.version).font(.caption).foregroundStyle(palette.muted)
                        }
                        Spacer()
                        Toggle("启用 " + item.name, isOn: Binding(get: { item.enabled }, set: { _ in
                            perform { try installer.toggle(item); return item.enabled ? "已停用" : "已启用" }
                        })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        Menu {
                            Button("更新") { pending = .update(item) }
                            Button("移除", role: .destructive) { pending = .remove(item) }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 24, height: 28)
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24)
                            .accessibilityLabel(item.name + " 的操作")
                    }.padding(.vertical, 10)
                    if item.id != resources.last?.id { InkRule() }
                }
            }
        }
        if resources.isEmpty { Text("暂无技能或插件。") }
        Button("查找或导入") { page = 2; status = "" }
    }

    @ViewBuilder private var discover: some View {
        Text("本机文件").font(.headline)
        Button("从本机导入…") { importing = true }
        Text("选择单文件 SKILL.md 或 JS、TS 插件。含依赖的扩展请从 npm 安装。")
            .font(.callout).foregroundStyle(.secondary)
        InkRule()
        Text("在线安装").font(.headline)
        HStack {
            TextField("搜索 npm 技能和插件", text: $query).inkField().onSubmit(search)
            Button("搜索", action: search)
        }
        HStack {
            TextField("Git 仓库 HTTPS 地址", text: $git).inkField()
            Button("添加") { pending = .git(git) }.disabled(git.isEmpty)
        }
        ForEach(results) { info in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(info.name).fontWeight(.medium)
                    Spacer()
                    Button("安装") { pending = .npm(info) }
                        .disabled(version == nil || resources.contains(where: { $0.name == info.name }))
                }
                Text(info.description ?? info.version).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            InkRule()
        }
    }

    private func search() {
        perform {
            results = try await PackageInfo.search(query)
            return results.isEmpty ? "未找到匹配的 Pi 包。" : "找到 \(results.count) 个包，请核对来源。"
        }
    }

    private func apply(_ action: Action) {
        perform {
            switch action {
            case .mcp:
                try installer.saveMCP(mcp)
                mcp = try installer.mcpText()
                return "已保存 MCP 配置。"
            case .git(let url): try await installer.add(git: url)
            case .local(let url):
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                try await installer.add(local: url)
            case .npm(let info): try await installer.add(npm: info)
            case .update(let item): try await installer.refresh(item)
            case .remove(let item): try installer.toggle(item, remove: true)
            }
            page = 1
            return "已" + action.title
        }
    }

    private func reload() {
        version = installer.ready ? installer.installedVersion : nil
        do { resources = try installer.resources() }
        catch { status = "无法读取扩展清单，已保留原文件。" }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> String) {
        guard task == nil else { return }
        status = "处理中…"
        task = Task { @MainActor in
            defer { task = nil; reload() }
            do { status = try await work() }
            catch is CancellationError { status = "已取消。" }
            catch { status = (error as? SetupError)?.errorDescription ?? "操作失败，请检查来源、文件和网络。" }
        }
    }
}
