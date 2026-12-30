// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI
import UserNotifications

@MainActor
final class TaskNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = TaskNotifications()
    private var open: ((UUID) -> Void)?
    private var pending: UUID?

    func install(store: ChatStore, open: @escaping (UUID) -> Void) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        self.open = open
        UNUserNotificationCenter.current().delegate = self
        if let pending { self.pending = nil; open(pending) }
        store.activityChanged = { [weak self, weak store] events in
            guard let store else { return }
            self?.updateBadge(store)
            for (id, state) in events {
                let status = store.library.chats.first { $0.id == id }.flatMap { store.attention($0) } ?? state
                self?.notify(id, state: status, selected: store.library.selected)
            }
        }
        updateBadge(store)
    }

    func updateBadge(_ store: ChatStore) {
        let count = store.attentionCount
        NSApp.dockTile.badgeLabel = UserDefaults.standard.bool(forKey: "taskBadge") && count > 0 ? String(count) : nil
    }

    private func notify(_ id: UUID, state: ActivityState, selected: UUID) {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "taskNotifications"),
              !(NSApp.isActive && NSApp.keyWindow?.isMiniaturized == false && selected == id) else { return }
        let content = UNMutableNotificationContent()
        switch state {
        case .approval where defaults.bool(forKey: "notifyApproval"): content.title = tr("等待审批")
        case .finished where defaults.bool(forKey: "notifyFinished"): content.title = tr("任务已完成")
        case .failed where defaults.bool(forKey: "notifyFailed"): content.title = tr("任务失败")
        default: return
        }
        content.body = tr("打开墨问查看任务。")
        let request = UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let id = UUID(uuidString: response.notification.request.identifier) else { completionHandler(); return }
        Task { @MainActor in
            if let open { open(id) } else { pending = id }
            completionHandler()
        }
    }
}

struct NotificationPreferences: View {
    let store: ChatStore
    let compact: Bool
    @Environment(\.inkPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @AppStorage("taskNotifications") private var enabled = false
    @AppStorage("notifyApproval") private var approval = false
    @AppStorage("notifyFinished") private var finished = false
    @AppStorage("notifyFailed") private var failed = false
    @AppStorage("taskBadge") private var badge = false
    @State private var requesting = false
    @State private var denied = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            PanelHeader(title: tr("任务通知"), symbol: "bell", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            PanelGroup {
                VStack(alignment: .leading, spacing: 3) {
                    row(tr("系统通知"), symbol: "macwindow", isOn: Binding(get: { enabled }, set: request))
                        .disabled(requesting)
                    notice.font(.callout).fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, labelInset)
                }.padding(.vertical, compact ? 9 : 12)
                InkRule()
                VStack(spacing: 0) {
                    row(tr("等待审批"), isOn: $approval)
                    InkRule()
                    row(tr("任务已完成"), isOn: $finished)
                    InkRule()
                    row(tr("任务失败"), isOn: $failed)
                }
                .padding(.leading, labelInset)
                .disabled(!enabled)
            }
            PanelGroup {
                row(tr("Dock 显示待审批数量"), symbol: "app.badge", isOn: $badge)
                    .padding(.vertical, compact ? 9 : 12)
                    .onChange(of: badge) { TaskNotifications.shared.updateBadge(store) }
            }
        }
        .toggleStyle(.switch)
        .tint(palette.accent)
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth)
        .task {
            guard enabled else { return }
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            denied = settings.authorizationStatus == .denied
        }
    }

    private var labelInset: CGFloat { 28 }

    private func row(_ title: String, symbol: String? = nil, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol).frame(width: labelInset - 10)
                        .foregroundStyle(palette.muted).accessibilityHidden(true)
                }
                Text(title).fontWeight(symbol == nil ? .regular : .medium)
                    .foregroundStyle(symbol == nil && !enabled ? palette.muted : palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .controlSize(symbol == nil ? .small : .regular)
        .frame(minHeight: symbol == nil ? (compact ? 32 : 38) : 22)
    }

    @ViewBuilder private var notice: some View {
        if denied {
            Text(tr("请在系统设置的「通知」中允许墨问发送通知。你仍可在原对话中查看任务进度。"))
                .foregroundStyle(palette.warning)
        } else if let error {
            Text(verbatim: error).foregroundStyle(palette.warning)
        } else {
            Text(tr("仅显示任务状态，不显示消息正文和命令。")).foregroundStyle(palette.muted)
        }
    }

    private func request(_ value: Bool) {
        guard value else { enabled = false; return }
        requesting = true
        Task {
            defer { requesting = false }
            do {
                let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                denied = !allowed
                enabled = allowed
                if allowed && !approval && !finished && !failed { approval = true }
            } catch { self.error = error.localizedDescription }
        }
    }
}
