// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

@MainActor
struct SoftwareUpdates: View {
    let store: ChatStore
    let compact: Bool
    let close: () -> Void
    var appVersion: String = ReleaseVersion.installed(Bundle.main.infoDictionary)?.value ?? "—"
    @AppStorage("updates.receiveBeta") private var receiveBeta = false
    @Environment(\.inkPalette) private var palette
    @State private var appUpdate: UpdatePackage?
    @State private var engineUpdate: UpdatePackage?
    @State private var appStatus = ""
    @State private var engineStatus = ""
    @State private var activity: UpdateActivity?
    @State private var issue = ""
    @State private var task: Task<Void, Never>?
    @State private var installing = false
    @State private var pending: Action?
    private let update = QuitGuard.update
    @State private var confirmed: Action?

    private enum Action {
        case install(UpdatePackage), restore
        var name: String {
            switch self {
            case .install(let item):
                return (item.product == .app ? tr("墨问") : tr("Pi 引擎")) + " " + item.version.value
            case .restore: return tr("恢复内置 Pi") + " " + PiRuntime.version
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 16) {
            PanelHeader(title: tr("软件更新"), symbol: "arrow.triangle.2.circlepath", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭")) { task?.cancel(); close() }
                    .keyboardShortcut(.cancelAction).disabled(installing)
            }
            Toggle(tr("接收 Beta 更新"), isOn: $receiveBeta)
                .toggleStyle(.switch).controlSize(.small)
                .disabled(task != nil || update.required)
                .onChange(of: receiveBeta) { _, _ in check() }
            PanelGroup {
                row(tr("墨问"), symbol: "macwindow", version: appVersion, status: appStatus, offer: appUpdate)
                InkRule()
                row(tr("Pi 引擎"), symbol: "cpu", version: store.installer.activeVersion,
                    status: engineStatus, offer: engineUpdate)
            }
            if update.required {
                Text(tr("更新已安装，重启墨问后生效。")).font(.callout)
                if let error = update.error { Text(tr(error)).font(.callout).foregroundStyle(.red) }
            }
            if store.busy {
                Text(update.required ? tr("请等待所有对话任务结束后再重启。") : tr("请等待所有对话任务结束后再安装。")).font(.callout)
            }
            if !issue.isEmpty {
                Text(issue).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let activity {
                UpdateProgressView(activity: activity) { task?.cancel() }
            } else if task != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(tr("正在检查更新…")).font(.callout)
                    Spacer()
                    Button(tr("取消")) { task?.cancel() }
                }
            } else if update.required {
                Button(tr("重启"), action: restart).buttonStyle(.borderedProminent).disabled(store.busy || update.requested)
            } else {
                HStack {
                    if !store.installer.isBundled {
                        Button(tr("恢复内置 Pi")) { pending = .restore }.buttonStyle(.link).disabled(store.busy)
                    }
                    Spacer()
                    Button(tr("检查更新"), action: check)
                }
            }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth)
        .interactiveDismissDisabled(installing)
        .onAppear { if task == nil && appStatus.isEmpty && !update.required { check() } }
        .onDisappear { if !installing { task?.cancel() } }
        .inkSheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), onDismiss: {
            if let action = confirmed {
                confirmed = nil
                apply(action)
            }
        }) {
            if let action = pending {
                ActionDialog(title: action.name, symbol: "arrow.clockwise", confirm: tr("确认并重启"),
                             compact: compact, defaultAction: false, action: {
                    confirmed = action
                    pending = nil
                }) {
                    Text(tr("更新完成后会重启墨问。请先保存文件和草稿，运行中的终端将关闭。"))
                }
            }
        }
    }

    private func row(_ title: String, symbol: String, version: String, status: String, offer: UpdatePackage?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(palette.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title).fontWeight(.medium)
                    Text(verbatim: version).monospacedDigit().foregroundStyle(palette.muted)
                }
                if !status.isEmpty { Text(status).font(.caption).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            if let offer {
                Button(tr("更新")) { pending = .install(offer) }
                    .buttonStyle(.borderedProminent).disabled(task != nil || store.busy || update.required)
            }
        }.padding(.vertical, 14)
    }

    private func check() {
        guard task == nil else { return }
        appStatus = ""; engineStatus = ""; issue = ""
        appUpdate = nil; engineUpdate = nil
        task = Task {
            defer { task = nil }
            do {
                let release = try await UpdateFeed.latest(includingBeta: receiveBeta)
                try Task.checkCancellation()
                guard let current = ReleaseVersion(appVersion) else {
                    throw SetupError("无法读取墨问版本。")
                }
                if release > current {
                    do {
                        appUpdate = try await UpdateFeed.package(for: .app, release: release)
                        appStatus = appUpdate == nil ? tr("此版本未提供应用更新包。") : tr("可更新到 %@", release.value)
                    } catch { appStatus = error.localizedDescription }
                } else if current.beta != nil && !receiveBeta {
                    appStatus = tr("当前为 Beta，仅检查正式版，不会降级。")
                } else { appStatus = tr("已是最新版本。") }
                try Task.checkCancellation()
                if let engine = try await UpdateFeed.package(for: .engine, release: release) {
                    if let current = ReleaseVersion(store.installer.activeVersion), engine.version > current {
                        engineUpdate = engine
                        engineStatus = tr("可更新到 %@", engine.version.value)
                    } else { engineStatus = tr("已是最新版本。") }
                } else { engineStatus = tr("暂无独立的兼容引擎包。") }
            } catch {
                issue = Task.isCancelled ? tr("已取消。") : error.localizedDescription
            }
        }
    }

    private func apply(_ action: Action) {
        guard task == nil, !store.busy else { return }
        issue = ""
        task = Task {
            defer { activity = nil; installing = false; task = nil }
            do {
                switch action {
                case .restore:
                    try UpdateInstaller.restoreBundled(runtime: store.installer)
                case .install(let item):
                    let transfer = UpdateActivity(name: action.name)
                    activity = transfer
                    let archive = try await UpdateFeed.download(item) { value in
                        Task { @MainActor in transfer.receive(value) }
                    }
                    defer { try? FileManager.default.removeItem(at: archive) }
                    try Task.checkCancellation()
                    guard !store.busy else { return }
                    installing = true
                    try await UpdateInstaller.install(item, archive: archive, runtime: store.installer) {
                        transfer.phase = $0
                    }
                }
                appUpdate = nil
                engineUpdate = nil
                appStatus = ""
                engineStatus = ""
                update.installed()
                restart()
            } catch { issue = Task.isCancelled ? tr("已取消。") : error.localizedDescription }
        }
    }

    private func restart() {
        guard !store.busy, update.request() else { return }
        close()
    }
}
