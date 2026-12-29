// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore
import UniformTypeIdentifiers

@MainActor
struct PiSetup: View {
    @Environment(\.inkPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    let store: ChatStore
    let compact: Bool
    let done: () -> Void
    var openMCP = false
    private var installer: PiRuntime { store.installer }
    @State private var page = 0
    @State private var updates = false
    @State private var localPi = false
    @State private var detected = false
    @State private var task: Task<Void, Never>?
    @State private var status = ""
    @State private var mcp = ""
    @State private var originalMCP: String?
    @State private var discarding = false
    private var modified: Bool { originalMCP.map { $0 != mcp } ?? false }
    @State private var git = ""
    @State private var version: String?
    @State private var resources: [PiResource] = []
    @State private var query = ""
    @State private var results: [PackageInfo] = []
    @State private var importing = false
    @State private var pending: Action?
    private struct Server: Identifiable {
        let id: String
        let scope: ExtensionScope
        let original: String
    }
    @State private var server: Server?
    @State private var enabling: PiResource?
    private enum Action {
        case mcp, git(String), local(URL), npm(PackageInfo), update(PiResource), remove(PiResource)
        var button: String {
            switch self {
            case .mcp: return tr("保存配置")
            case .update: return tr("更新")
            case .remove: return tr("移除")
            default: return tr("安装")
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
        var dialogTitle: String { subject == nil ? tr("保存 MCP 配置") : tr("%@资源", button) }
        var title: String { subject.map { button + " " + $0 } ?? dialogTitle }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: tr("Pi 引擎与扩展"), symbol: "puzzlepiece.extension", compact: compact) {
                Button(task == nil ? tr("返回") : tr("取消")) {
                    if let task { task.cancel() }
                    else if modified { discarding = true }
                    else { done() }
                }.keyboardShortcut(.cancelAction)
            }
            let pages = [tr("引擎"), tr("已安装"), tr("发现"), "MCP"]
            InkChoice(title: tr("功能"), selection: Binding(get: { page }, set: { page = $0; status = "" }),
                      options: Array(pages.indices), segmented: true, compact: compact) { pages[$0] }
                .disabled(task != nil)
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

                }
            }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth, height: compact ? 345 : 438)
        .interactiveDismissDisabled(task != nil || modified)
        .onAppear {
            if openMCP { page = 3 }
            reload()
            if originalMCP == nil {
                originalMCP = try? installer.mcpText()
                mcp = originalMCP ?? ""
            }
        }
        .inkConfirmation(tr("放弃未保存的修改？"), isPresented: $discarding, symbol: "exclamationmark.triangle",
                         confirm: tr("放弃修改"), destructive: true, compact: compact,
                         message: tr("关闭后将丢弃未保存的 MCP 配置。"), action: done)
        .task { detected = await Task.detached { LocalPi.standard.detected }.value }
        .inkSheet(isPresented: $localPi) {
            LocalPiView(store: store, compact: compact, close: { localPi = false })
        }
        .onChange(of: localPi) {
            if !localPi {
                reload()
                originalMCP = try? installer.mcpText()
                mcp = originalMCP ?? ""
            }
        }
        .inkSheet(item: $enabling) { item in
            ExtensionScopeEditor(name: item.name, scope: item.scope, projects: store.library.projects, compact: compact) { scope in
                enabling = nil
                perform { try installer.setScope(scope, for: item); return tr("已保存加载范围。") }
            }
        }
        .inkSheet(item: $server) { item in
            ExtensionScopeEditor(name: item.id, scope: item.scope, projects: store.library.projects, compact: compact) { scope in
                server = nil
                perform {
                    try installer.setMCPScope(scope, for: item.id, expected: item.original)
                    mcp = try installer.mcpText()
                    originalMCP = mcp
                    return tr("已保存加载范围。")
                }
            }
        }
        .inkSheet(isPresented: $updates, onDismiss: {
            // The engine page can itself be inside the model connection sheet.
            if QuitGuard.update.requested { dismiss() }
        }) {
            SoftwareUpdates(store: store, compact: compact, close: { updates = false })
        }
        .onChange(of: query) { results = []; status = "" }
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
                        Text(tr("新增或更改的服务默认停用。保存后可逐个设置加载范围。"))
                    } else if action.isRemoval {
                        Text(tr("从墨问移除，保留原始文件。"))
                    } else {
                        Text(tr("插件可直接执行本机代码、读取对话和凭据。工具审批不能隔离插件代码。技能可影响模型行为。请仅使用可信来源。"))
                    }
                }
            }
        }
    }

    @ViewBuilder private var engine: some View {
        PanelGroup {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label(tr("Pi 引擎"), systemImage: "cpu").font(.headline)
                    Spacer()
                    Text(version.map { (installer.isBundled ? tr("内置 ") : "") + $0 } ?? tr("引擎资源缺失"))
                        .foregroundStyle(palette.muted).monospacedDigit()
                }
                Button(tr("检查更新…")) { updates = true }.disabled(modified)
                Text(tr("仅安装墨问签名的兼容引擎，重启后生效。"))
                    .foregroundStyle(palette.muted).font(.callout)
            }.padding(.vertical, 14)
            InkRule()
            Button { localPi = true } label: {
                HStack {
                    Label(tr("从本地 Pi 同步"), systemImage: "arrow.down.doc")
                    Spacer()
                    if detected { Text(tr("已检测到")).font(.caption).foregroundStyle(palette.muted) }
                    Image(systemName: "chevron.right").font(.caption)
                }.frame(height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(modified)
            InkRule()
            Button { page = 1; status = "" } label: {
                HStack {
                    Label(tr("Pi 资源包"), systemImage: "puzzlepiece.extension")
                    Spacer()
                    Text(tr("已启用 ") + String(resources.filter(\.enabled).count))
                        .foregroundStyle(palette.muted)
                    Image(systemName: "chevron.right").font(.caption)
                }.frame(height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        VStack(alignment: .leading, spacing: 8) {
            Label(tr("工具与审批"), systemImage: "checkmark.shield").font(.headline)
            Text(tr("在输入框的盾牌菜单里调整工具和审批方式。"))
            Text(tr("纯聊天不加载技能、插件或 MCP。"))
        }.font(.callout).foregroundStyle(palette.muted).padding(.horizontal, 8)
    }

    @ViewBuilder private var mcpEditor: some View {
        if let originalMCP, let config = try? MCPPermissions(originalMCP) {
            ForEach(config.names, id: \.self) { name in
                let scope = config.scope(for: name)
                HStack {
                    Label(name, systemImage: "server.rack").lineLimit(1)
                    Spacer()
                    Button(scope.label) { server = Server(id: name, scope: scope, original: originalMCP) }
                        .disabled(modified)
                }
            }
        }
        Text(tr("使用 Pi 的 mcpServers 配置。支持本机命令和 HTTPS 服务，工具直接提供给模型。"))
            .font(.callout)
        if originalMCP == nil { Text(tr("无法读取 MCP 服务。")).foregroundStyle(.red) }
        LiteralTextEditor(text: $mcp).padding(8).disabled(originalMCP == nil)
            .inkSurface()
            .frame(height: compact ? 95 : 160)
        Text(tr("配置以明文保存在本机，请勿粘贴密钥。新服务保存后需单独启用。"))
            .font(.caption).foregroundStyle(.secondary)
        Button(tr("保存配置")) { pending = .mcp }.buttonStyle(.borderedProminent).disabled(!modified)
    }

    @ViewBuilder private var installed: some View {
        Text(tr("新装或更新的插件默认停用。点击插件旁的状态设置加载范围。")).font(.callout).foregroundStyle(.secondary)
        if !resources.isEmpty {
            PanelGroup {
                ForEach(resources) { item in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name).fontWeight(.medium).lineLimit(2).help(item.name)
                            Text(tr(item.kind) + " · " + tr(item.version)).font(.caption).foregroundStyle(palette.muted)
                        }
                        Spacer()
                        if item.hasPlugin {
                            Button(item.scope.label) { enabling = item }
                        } else {
                            Toggle(tr("启用 ") + item.name, isOn: Binding(get: { item.enabled }, set: { _ in
                                perform { try installer.toggle(item); return item.enabled ? tr("已停用") : tr("已启用") }
                            })).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(palette.accent)
                        }
                        InkMenu(compact: compact) {
                            let update = item.piSource != nil
                                ? InkMenuItem(tr("从本地 Pi 同步"), symbol: "arrow.triangle.2.circlepath", disabled: modified) { localPi = true }
                                : InkMenuItem(tr("更新"), symbol: "arrow.down.circle") { pending = .update(item) }
                            return [update, .divider, .init(tr("移除"), symbol: "trash", destructive: true) { pending = .remove(item) }]
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 24, height: 28)
                        }.buttonStyle(.plain)
                            .accessibilityLabel(item.name + tr(" 的操作"))
                    }.padding(.vertical, 10)
                    if item.id != resources.last?.id { InkRule() }
                }
            }
        }
        if resources.isEmpty { Text(tr("暂无技能或插件。")) }
        Button(tr("查找或导入")) { page = 2; status = "" }
    }

    @ViewBuilder private var discover: some View {
        Text(tr("本机文件")).font(.headline)
        Button(tr("从本机导入…")) { importing = true }
        Text(tr("选择单文件 SKILL.md 或 JS、TS 插件。含依赖的扩展请从 npm 安装。"))
            .font(.callout).foregroundStyle(.secondary)
        InkRule()
        Text(tr("在线安装")).font(.headline)
        HStack {
            TextField(tr("搜索 npm 技能和插件"), text: $query).inkField().onSubmit(search)
            Button(tr("搜索"), action: search).disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        HStack {
            TextField(tr("Git 仓库 HTTPS 地址"), text: $git).inkField()
            Button(tr("添加")) { pending = .git(git) }.disabled(git.isEmpty)
        }
        ForEach(results) { info in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(info.name).fontWeight(.medium)
                    Spacer()
                    Button(tr("安装")) { pending = .npm(info) }
                        .disabled(version == nil || resources.contains(where: { $0.name == info.name }))
                }
                Text(info.description ?? info.version).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            InkRule()
        }
    }

    private func search() {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        perform {
            results = try await PackageInfo.search(query)
            return results.isEmpty ? tr("未找到匹配的 Pi 包。") : tr("找到 %@ 个包，请核对来源。", String(results.count))
        }
    }

    private func apply(_ action: Action) {
        perform {
            switch action {
            case .mcp:
                guard try installer.mcpText() == originalMCP else {
                    throw SetupError("MCP 配置已在外部更改，未覆盖原文件。")
                }
                try installer.saveMCP(mcp)
                mcp = try installer.mcpText()
                originalMCP = mcp
                return tr("已保存 MCP 配置。")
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
            switch action {
            case .remove: return tr("已移除")
            case .update: return tr("已更新")
            default: return tr("已安装")
            }
        }
    }

    private func reload() {
        version = installer.ready ? installer.installedVersion : nil
        do { resources = try installer.resources() }
        catch { status = tr("无法读取扩展清单，已保留原文件。") }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> String) {
        guard task == nil else { return }
        status = tr("处理中…")
        task = Task { @MainActor in
            defer { task = nil; reload() }
            do { status = try await work() }
            catch is CancellationError { status = tr("已取消。") }
            catch { status = (error as? SetupError)?.errorDescription ?? tr("操作失败，请检查来源、文件和网络。") }
        }
    }
}
