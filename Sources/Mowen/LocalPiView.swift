// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct LocalPiView: View {
    @Environment(\.inkPalette) private var palette
    let store: ChatStore
    let compact: Bool
    let close: () -> Void
    var skillSource: String? = nil
    @State var source = LocalPi.standard
    @AppStorage("MowenPiImportFolder") private var lastFolder = ""
    @AppStorage("MowenPiImportSelection") private var lastSelection = Data()
    @State private var index = LocalPi.Index()
    @State private var selected = Set<String>()
    @State private var expanded = Set<LocalPi.Kind>()
    @State private var status = ""
    @State private var reports: [String: String] = [:]
    @State private var choosing = false
    @State private var confirming = false
    @State private var storage: KeyStorage?
    @State private var keyPrompt: KeyStoragePrompt?
    @State private var retryKeys: [LocalPi.Item] = []
    @State private var loading = true
    @State private var progress = 0
    @State private var work: Task<Void, Never>?
    @State private var revision = UUID()
    @State private var initial = true

    private var selection: [LocalPi.Item] { index.items.filter { selected.contains($0.id) } }
    private var warning: String {
        let kinds = Set(selection.map(\.kind))
        var notes: [String] = []
        if kinds.contains(.credential) { notes.append(tr("按所选方式保存 API 密钥，OAuth 复制到墨问。两端刷新授权后可能需要重新登录。")) }
        if kinds.contains(.plugin) { notes.append(tr("导入或更新的插件默认停用。启用后可执行本机代码并读取凭据。")) }
        if kinds.contains(.mcp) { notes.append(tr("新增或更改的服务默认停用。保存后可逐个设置加载范围。")) }
        return notes.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 9 : 14) {
            PanelHeader(title: tr("从本地 Pi 同步"), symbol: "arrow.down.doc", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭"), action: close)
                    .keyboardShortcut(.cancelAction).disabled(work != nil)
            }
            HStack {
                Text((source.root.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).help(source.root.path)
                Spacer()
                Button(tr("选择目录…")) { choosing = true }.buttonStyle(.link)
                IconControl(symbol: "arrow.clockwise", title: tr("重新扫描")) { revision = UUID() }
            }.font(.callout).disabled(work != nil || loading)
            if loading || index.items.isEmpty {
                VStack(spacing: 10) {
                    if loading { ProgressView().controlSize(.small) }
                    Text(loading ? tr("正在扫描本地 Pi…") : tr("未发现可导入的数据。请选择 Pi 的 agent 目录。"))
                        .multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(LocalPi.Kind.allCases, id: \.self) { kind in
                            let rows = index.items.filter { $0.kind == kind }
                            if !rows.isEmpty { section(kind, rows) }
                        }
                    }.padding(.horizontal, 12)
                }.inkSurface().disabled(work != nil)
            }
            if selection.contains(where: { $0.kind == .credential && $0.detail != "OAuth" }) {
                Button {
                    retryKeys = []
                    keyPrompt = KeyStoragePrompt(initial: storage ?? .keychain)
                } label: {
                    HStack {
                        Text(tr("密钥存储"))
                        Spacer()
                        Text(storage?.title ?? tr("沿用当前方式，新账号用钥匙串"))
                        ChoiceChevron()
                    }.font(.callout).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(work != nil)
            }
            if work != nil {
                ProgressView(value: Double(progress), total: Double(max(1, selected.count)))
            }
            Text(status.isEmpty ? (skillSource == nil ? tr("仅复制到墨问，保留冲突项。历史仅同步当前分支的文字问答。") :
                tr("只同步所选技能，保留本地 Pi 原文件。")) : status)
                .font(.caption).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                if store.busy { Text(tr("请等待任务结束。")).font(.caption) }
                else { Text(tr("已选 %@ 项", String(selected.count))).font(.callout) }
                Spacer()
                Button(work == nil ? tr("同步所选") : tr("停止")) {
                    if let work { work.cancel() }
                    else if warning.isEmpty { sync() }
                    else { confirming = true }
                }.buttonStyle(DialogButtonStyle(kind: .primary))
                    .disabled(work == nil && (selected.isEmpty || loading || store.busy || store.locked))
            }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth, height: compact ? 356 : 480)
        .interactiveDismissDisabled(work != nil)
        .task(id: revision) { await scan() }
        .onDisappear { work?.cancel() }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if let url = try? result.get() { source = LocalPi(root: url); revision = UUID() }
        }
        .inkSheet(item: $keyPrompt) { prompt in
            KeyStorageDialog(vault: store.vault, compact: compact, prompt: prompt) { choice in
                storage = choice
                if !retryKeys.isEmpty { sync(items: retryKeys) }
            }
        }
        .inkConfirmation(tr("确认同步所选内容？"), isPresented: $confirming, symbol: "hand.raised",
                         confirm: tr("同步所选"), compact: compact, message: warning, action: { sync() })
    }

    @ViewBuilder private func section(_ kind: LocalPi.Kind, _ rows: [LocalPi.Item]) -> some View {
        let ids = Set(rows.map(\.id))
        let count = selected.intersection(ids).count
        HStack {
            Button {
                if !expanded.insert(kind).inserted { expanded.remove(kind) }
            } label: {
                HStack {
                    Image(systemName: expanded.contains(kind) ? "chevron.down" : "chevron.right")
                        .font(.caption).frame(width: 12)
                    Text(tr(kind.rawValue)).fontWeight(.medium)
                    Spacer()
                    Text("\(count) / \(rows.count)").foregroundStyle(palette.muted).monospacedDigit()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button(count == rows.count ? tr("清空") : tr("全选")) {
                if count == rows.count { selected.subtract(ids) }
                else { selected.formUnion(ids); expanded.insert(kind) }
            }.buttonStyle(.link)
        }.frame(height: compact ? 32 : 38)
        if expanded.contains(kind) {
            if kind == .mcp {
                Button(tr("在访达中查看 mcp.json")) {
                    NSWorkspace.shared.activateFileViewerSelecting([source.root.appendingPathComponent("mcp.json")])
                }.buttonStyle(.link).font(.caption).padding(.vertical, 4)
            }
            ForEach(rows) { row in
                Toggle(isOn: Binding(get: { selected.contains(row.id) }, set: { on in
                    if on { selected.insert(row.id) } else { selected.remove(row.id) }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: row.name).lineLimit(1).truncationMode(.middle)
                        if !row.detail.isEmpty { Text(verbatim: row.detail).font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(palette.muted) }
                        if let report = reports[row.id] { Text(report).font(.caption).foregroundStyle(palette.accent) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.toggleStyle(.checkbox).padding(.leading, 18).padding(.vertical, 5)
            }
        }
        InkRule()
    }

    private func scan() async {
        loading = true
        selected.removeAll()
        expanded.removeAll()
        reports = [:]
        status = ""
        if initial && !lastFolder.isEmpty && source.root == LocalPi.standard.root {
            let previous = LocalPi(root: URL(fileURLWithPath: lastFolder))
            if previous.detected { source = previous }
        }
        initial = false
        let input = source
        let task = Task.detached(priority: .userInitiated) { [skillSource] in try input.scan(skillSource: skillSource) }
        let result = await withTaskCancellationHandler(operation: { try? await task.value }, onCancel: { task.cancel() })
        guard !Task.isCancelled else { return }
        index = result ?? .init()
        if skillSource != nil {
            selected = Set(index.items.map(\.id))
            expanded = [.skill]
        } else if let choices = try? JSONDecoder().decode(Set<String>.self, from: lastSelection) {
            selected = Set(index.items.filter { choices.contains(input.identity($0)) }.map(\.id))
        }
        if index.skipped > 0 { status = tr("已跳过 %@ 项不兼容或无法读取的内容。", String(index.skipped)) }
        if index.integratedMCP { status += tr("墨问已内置 MCP，已略过重复的适配器。") }
        loading = false
    }

    private func sync(items retry: [LocalPi.Item]? = nil) {
        let items = retry ?? selection
        retryKeys = []
        let importer = LocalPiSync(source, store: store, storage: storage)
        if skillSource == nil {
            lastFolder = source.root == LocalPi.standard.root ? "" : source.root.path
            lastSelection = (try? JSONEncoder().encode(selection.map(source.identity))) ?? Data()
        }
        progress = 0
        if retry == nil { reports = [:] }
        work = Task {
            defer { work = nil }
            let needsCatalog = items.contains { $0.kind == .credential && $0.path == "auth.json" }
            let catalog = needsCatalog ? try? await store.installer.catalog() : nil
            var changes = 0, skipped = 0
            var storageFailure: KeyStoragePrompt?
            for item in items {
                if Task.isCancelled { break }
                status = tr("正在同步 %@", item.name)
                do {
                    let changed = try await importer.apply(item, catalog: catalog)
                    if changed { changes += 1 }
                    reports[item.id] = changed ? tr("已同步") : tr("无变化")
                } catch is CancellationError { break }
                catch {
                    skipped += 1
                    if let issue = error as? SetupError, item.kind == .credential {
                        if issue.keychainStatus != nil {
                            retryKeys.append(item)
                            storageFailure = KeyStoragePrompt(initial: .session, failure: issue.localizedDescription)
                        } else if issue.key == "请先解锁本地密钥。" {
                            retryKeys.append(item)
                            storageFailure = KeyStoragePrompt(initial: .encrypted)
                        }
                    }
                    reports[item.id] = (error as? SetupError)?.errorDescription ?? tr("无法同步，请检查文件和访问权限。")
                    expanded.insert(item.kind)
                }
                progress += 1
                await Task.yield()
            }
            if !Task.isCancelled { keyPrompt = storageFailure }
            status = tr("已同步 %@ 项，无变化 %@ 项，跳过 %@ 项。", String(changes), String(progress - changes - skipped), String(skipped))
            if Task.isCancelled { status += tr("已停止。") }
            else if needsCatalog || items.contains(where: { $0.kind == .models }) {
                status += tr("请在「连接模型」中验证后使用。")
            }
        }
    }
}
