// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

@MainActor
struct SoftwareUpdates: View {
    let store: ChatStore
    let compact: Bool
    let close: () -> Void
    var appVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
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
    @State private var restartRequired = false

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
            PanelGroup {
                row(tr("墨问"), symbol: "macwindow", version: appVersion, status: appStatus, offer: appUpdate)
                InkRule()
                row(tr("Pi 引擎"), symbol: "cpu", version: store.installer.activeVersion,
                    status: engineStatus, offer: engineUpdate)
            }
            if store.busy {
                Text(tr("请等待所有对话任务结束后再安装。")).font(.callout)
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
            } else if restartRequired {
                Button(tr("重启"), action: restart).disabled(store.busy)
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
        .onAppear { if task == nil && appStatus.isEmpty { check() } }
        .onDisappear { if !installing { task?.cancel() } }
        .inkSheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            if let action = pending {
                ActionDialog(title: action.name, symbol: "arrow.clockwise", confirm: tr("确认并重启"),
                             compact: compact, defaultAction: false, action: {
                    pending = nil
                    apply(action)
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
                    .buttonStyle(.borderedProminent).disabled(task != nil || store.busy || restartRequired)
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
                let release = try await UpdateFeed.latest()
                try Task.checkCancellation()
                guard let current = ReleaseVersion(appVersion) else {
                    throw SetupError("无法读取墨问版本。")
                }
                if release > current {
                    do {
                        appUpdate = try await UpdateFeed.package(for: .app, release: release)
                        appStatus = appUpdate == nil ? tr("正式版未提供应用更新包。") : tr("可更新到 %@", release.value)
                    } catch { appStatus = error.localizedDescription }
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
                restartRequired = true
                restart()
            } catch { issue = Task.isCancelled ? tr("已取消。") : error.localizedDescription }
        }
    }

    private func restart() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait for the chat database and terminal sessions to close before reopening.
        process.arguments = ["-c", """
            while kill -0 "$1" 2>/dev/null; do /bin/sleep 0.25; done
            exec /usr/bin/open -n "$2"
            """, "mowen-relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        process.environment = ["PATH": "/usr/bin:/bin"]
        // Launch the helper only if the user actually confirms quitting.
        QuitGuard.relaunch = process
        NSApp.terminate(nil)
    }
}
