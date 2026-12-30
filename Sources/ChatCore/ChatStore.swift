// SPDX-License-Identifier: MPL-2.0
import Foundation
import Observation

// A presentation snapshot. Only the Rust backend mutates the durable conversation state.
@MainActor
@Observable
package final class ChatStore {
    package private(set) var library = Library()
    package private(set) var failures: [UUID: String] = [:]
    package private(set) var compactionFailures: [UUID: String] = [:]
    @ObservationIgnored private var positions = [UUID: Int]()
    @ObservationIgnored private var compacting = Set<UUID>()
    package private(set) var storageError: String?
    package private(set) var commandError: String?
    package func dismissCommandError() { commandError = nil }
    package private(set) var locked = false
    package private(set) var fastAvailable = false
    package let vault: APIKeyVault
    package let installer: PiRuntime
    package let prompts: PromptLibrary
    // A saved model preference describes how to log in, not whether the login still exists.
    private var oauthSessions: [String: Bool] = [:]

    package func setSignedIn(_ signed: Bool, provider: String) {
        oauthSessions[provider] = signed
    }

    package func signedIn(_ service: Service) -> Bool? {
        guard let catalog = service.catalog, catalog.oauth else { return nil }
        return oauthSessions[catalog.provider]
    }

    package func checkLogin(_ service: Service) async {
        guard service.supportedProvider, let catalog = service.catalog, catalog.oauth, oauthSessions[catalog.provider] == nil else { return }
        guard let list = try? await installer.catalog(), !Task.isCancelled,
              oauthSessions[catalog.provider] == nil else { return }
        oauthSessions[catalog.provider] = list.providers.contains { $0.id == catalog.provider && $0.signed }
    }

    package private(set) var approvals: [UUID: ToolRequest] = [:]
    package private(set) var tools: [UUID: ToolActivity] = [:]
    package private(set) var steering: Set<UUID> = []
    @ObservationIgnored package var activityChanged: (([UUID: ActivityState]) -> Void)?
    package private(set) var unread = Set<UUID>()
    package func markRead(_ id: UUID) { if unread.contains(id) { unread.remove(id) } }
    package func attention(_ chat: Conversation) -> ActivityState? {
        if approvals[chat.id] != nil { return .approval }
        if running(chat.id) { return .running }
        if chat.group?.plan?.canSummarize == true || chat.group?.plan?.tasks.isEmpty == false { return .approval }
        return ActivityState.resolve(chat, approval: false, running: false, failed: failures[chat.id] != nil)
    }
    package var attentionCount: Int { library.chats.filter { attention($0) == .approval }.count }
    package var busy: Bool { !active.isEmpty }
    private let backend = Bridge()
    private var active: Set<UUID> = []
    @ObservationIgnored private var polling: Task<Void, Never>?

    package init(directory: URL, runtime: URL? = nil) {
        vault = APIKeyVault(directory: directory)
        installer = PiRuntime(parent: directory, runtime: runtime)
        prompts = PromptLibrary(runtime: installer)
        if runtime == nil && !backend.selectRuntime(installer) {
            locked = true
            return
        }
        guard dispatch(Command(op: "open", directory: directory.path, initial: library)) else {
            locked = true
            return
        }
        // A read-only application directory can block both SQLite and its revocation marker.
        for project in library.projects where UserDefaults.standard.bool(forKey: revocationKey(project.id)) {
            trustProject(project.id, trusted: false)
        }
    }

    package func running(_ id: UUID) -> Bool { active.contains(id) }
    package func workspaceRuns(for chat: Conversation) -> Set<UUID> {
        library.workspaceRuns(for: chat, active: active)
    }
    package func setReplyLanguage(_ language: AppLanguage) {
        dispatch(Command(op: "language", english: language == .english))
    }
    package func shutdown() { vault.clear(); dispatch(Command(op: "shutdown")) }
    @discardableResult
    package func setWorkspace(_ url: URL?, project: UUID? = nil, for chat: UUID? = nil) -> Bool {
        let id = chat ?? library.selected
        guard library.selected == id else { return false }
        guard let url else {
            // Older independent chats may have a directory without a project.
            return dispatch(Command(op: "workspace")) && storageError == nil
        }
        do {
            let target = try ChatDestination(url, in: library, project: project)
            return dispatch(Command(op: "archivechat", id: id, destination: target))
                && storageError == nil && library.selected == id && library.current.project != nil
        } catch {
            commandError = error.localizedDescription
            return false
        }
    }

    package func setMode(_ mode: ToolMode) { dispatch(Command(op: "mode", mode: mode)) }
    package func fork(_ reply: UUID) { dispatch(Command(op: "fork", id: reply)) }
    package func compact(key: String) { dispatch(Command(op: "compact", key: key)) }
    package func think(_ level: Thinking) { dispatch(Command(op: "thinking", thinking: level)) }
    private var fullAccess: Set<UUID> = []

    package func effectivePolicy(for chat: Conversation) -> ApprovalPolicy {
        fullAccess.contains(chat.id) ? .unrestricted : chat.policy
    }

    package func setPolicy(_ policy: ApprovalPolicy, for id: UUID? = nil) {
        if policy == .unrestricted {
            guard let id else { return }
            dispatch(Command(op: "fullaccess", id: id))
        } else if id == nil || id == library.selected {
            dispatch(Command(op: "policy", policy: policy))
        }
    }
    package func decide(chat: UUID, request: UUID, allow: Bool, choice: Int? = nil) {
        dispatch(Command(op: "decide", id: chat, request: request, allow: allow, choice: choice))
    }
    package func setFast(_ enabled: Bool) { dispatch(Command(op: "fast", enabled: enabled)) }

    @discardableResult
    package func addProject(_ directory: URL, trusted: Bool) -> Bool {
        dispatch(Command(op: "addproject", directory: directory.path, trusted: trusted)) && storageError == nil
    }

    private func revocationKey(_ id: UUID) -> String { "MowenPendingRevocation." + id.uuidString }

    package func trustProject(_ id: UUID, trusted: Bool) {
        let key = revocationKey(id)
        if !trusted { UserDefaults.standard.set(true, forKey: key) }
        if dispatch(Command(op: "trustproject", id: id, trusted: trusted)), storageError == nil {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    package func detachProject(_ id: UUID) {
        guard creatingWorktree != id else { return }
        if dispatch(Command(op: "detachproject", id: id)), storageError != nil {
            UserDefaults.standard.set(true, forKey: revocationKey(id))
        }
    }

    package func removeProject(_ id: UUID) {
        if dispatch(Command(op: "removeproject", id: id)), storageError != nil {
            UserDefaults.standard.set(true, forKey: revocationKey(id))
        }
    }
    package func savePreferences(_ id: UUID, service: Service?, mode: ToolMode?) -> Bool {
        dispatch(Command(op: "projectpreferences", id: id, service: service, mode: mode)) && storageError == nil
    }

    package func projectChat(_ id: UUID) { dispatch(Command(op: "projectchat", id: id)) }
    package private(set) var creatingWorktree: UUID?

    @discardableResult
    package func createWorktree(_ project: LocalProject) async -> Bool {
        guard !locked, creatingWorktree == nil, library.projects.contains(project) else { return false }
        creatingWorktree = project.id
        defer { creatingWorktree = nil }
        let id = UUID()
        let checkout = installer.parent.resolvingSymlinksInPath()
            .appendingPathComponent("Worktrees/\(project.id.uuidString.lowercased())/\(id.uuidString.lowercased())", isDirectory: true)
        let git = WorkspaceGit(root: URL(fileURLWithPath: project.directory, isDirectory: true))
        do {
            try await Task.detached(priority: .userInitiated) {
                try git.createWorktree(at: checkout, id: id)
            }.value
            guard dispatch(Command(op: "worktree", id: project.id, request: id)), storageError == nil else {
                commandError = tr("工作树已保留，未能保存对话。路径为 %@", checkout.path)
                return false
            }
            return true
        } catch {
            commandError = error.localizedDescription
            return false
        }
    }

    package func createInProject() {
        if let project = library.current.project { projectChat(project) }
        else if let path = library.current.workspace {
            // Leave legacy records independent until the user explicitly assigns them.
            do {
                let destination = try ChatDestination(URL(fileURLWithPath: path), in: library)
                startChat(in: destination, group: nil)
            } catch {
                commandError = error.localizedDescription
            }
        } else { create() }
    }

    package func newConversation() {
        if let project = library.current.project { projectChat(project) }
        else { create() }
    }
    @discardableResult
    package func delegate(_ text: String, key: String) -> Bool {
        dispatch(Command(op: "delegate", text: text, key: key))
    }
    package func enqueue(text: String, images: [Data], files: [Attachment], steer: Bool) -> Bool {
        dispatch(Command(op: "append", text: text, images: images, files: files, steer: steer))
    }
    @discardableResult
    package func steer(_ id: UUID, reply: UUID) -> Bool {
        dispatch(Command(op: "steer", id: id, reply: reply))
    }

    @discardableResult
    package func unqueue(_ id: UUID) -> Bool { dispatch(Command(op: "unqueue", id: id)) }
    package func resume(key: String) { dispatch(Command(op: "resume", key: key)) }
    package func save() { dispatch(Command(op: "save")) }
    package func select(_ id: UUID) { dispatch(Command(op: "select", id: id)) }
    package func importHistory(origin: String, name: String, updated: Date, turns: [[String]]) throws {
        guard !busy, dispatch(Command(op: "importhistory", name: name, origin: origin, updated: updated, turns: turns)) else {
            throw SetupError(commandError ?? "无法读取 Pi 会话，已保留原文件。")
        }
    }

    package func create() { dispatch(Command(op: "create")) }
    package func delete(_ id: UUID) { dispatch(Command(op: "delete", id: id)) }
    package func pin(_ id: UUID) { dispatch(Command(op: "pin", id: id)) }
    package func rename(_ id: UUID, name: String) { dispatch(Command(op: "rename", id: id, name: name)) }
    @discardableResult
    package func selectBot(_ id: UUID?, for chat: UUID) -> Bool {
        dispatch(Command(op: "selectbot", id: chat, bot: id)) && storageError == nil
    }

    @discardableResult
    package func configure(_ service: Service) -> Bool {
        dispatch(Command(op: "configure", service: service)) && storageError == nil
    }

    // Uses a separate Rust run so verification cannot mutate the active conversation.
    package func verify(_ service: Service, key: String) async throws {
        guard service.supportedProvider else { throw SetupError("此服务商已停用，请切换模型后继续。") }
        let id = UUID()
        defer { _ = try? backend.call(Command(op: "cancelverification", id: id)) }
        var command = Command(op: "verify", id: id, service: service, key: key)
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let response = try backend.call(command)
            if let message = response.error ?? response.fatal { throw SetupError(message) }
            guard let verified = response.verified else { throw SetupError("连接验证异常，请重试。") }
            if verified { return }
            command = Command(op: "verification", id: id)
            try await Task.sleep(for: .milliseconds(80))
        }
        throw SetupError("验证超时，请检查网络或更换服务。")
    }
    package func stop(_ id: UUID) { dispatch(Command(op: "stop", id: id)) }
    func dispatchGroup(_ action: GroupAction) -> Bool {
        dispatch(Command(op: "group", action: action)) && storageError == nil
    }
    package func retry(key: String) { dispatch(Command(op: "retry", key: key)) }

    @discardableResult
    package func send(text: String, images: [Data], key: String, files: [Attachment] = []) -> Bool {
        dispatch(Command(op: "send", text: text, images: images, key: key, files: files))
    }

    @discardableResult
    func dispatch(_ command: Command) -> Bool {
        guard !locked else { return false }
        // History stays readable. No keyed operation (including retry, queue
        // resume, delegation and compaction) may reuse a retired provider.
        if command.key != nil && !library.current.service.supportedProvider {
            commandError = "此服务商已停用，请切换模型后继续。"
            return false
        }
        do {
            var command = command
            if ["send", "retry", "compact", "resume"].contains(command.op),
               let bot = library.current.assistant?.bot {
                do {
                    command.documents = try installer.documents(for: bot, project: library.current.project)
                } catch {
                    commandError = error.localizedDescription
                    return false
                }
            }
            let response = try backend.call(command)
            if let error = response.error { commandError = error; return false }
            if command.op != "poll" { commandError = nil }
            guard let running = response.active, let errors = response.failures, let updates = response.updates else {
                storageError = response.fatal ?? tr("后端返回异常，请重新打开墨问。")
                locked = true
                return false
            }
            if let available = response.fastAvailable { fastAvailable = available }
            if let selected = response.selected { library.selected = selected }
            if var snapshot = response.library {
                if let order = response.order {
                    var existing = Dictionary(uniqueKeysWithValues: library.chats.map { ($0.id, $0) })
                    for chat in snapshot.chats { existing[chat.id] = chat }
                    snapshot.chats = try order.map { id in
                        guard let chat = existing[id] else { throw CocoaError(.coderReadCorrupt) }
                        return chat
                    }
                }
                fullAccess = response.fullAccess ?? []
                positions = Dictionary(uniqueKeysWithValues: snapshot.chats.enumerated().map { ($1.id, $0) })
                library = snapshot
                if !unread.isEmpty { unread.formIntersection(snapshot.chats.map(\.id)) }
            }
            if response.library != nil || response.selected != nil { prompts.select(library.current.project) }
            for update in response.groupUpdates ?? [] {
                if let index = positions[update.chat] {
                    library.chats[index].group?.append(update)
                }
            }
            for update in updates {
                guard let index = positions[update.chat],
                      library.chats[index].messages.last?.id == update.reply else { continue }
                let last = library.chats[index].messages.count - 1
                library.chats[index].messages[last].text += update.text
                library.chats[index].messages[last].interrupted = update.interrupted
            }
            let mapped = Dictionary(uniqueKeysWithValues: errors.compactMap { key, value in
                UUID(uuidString: key).map { ($0, value) }
            })
            func byChat<T>(_ raw: [String: T]?) -> [UUID: T] {
                Dictionary(uniqueKeysWithValues: (raw ?? [:]).compactMap { key, value in
                    UUID(uuidString: key).map { ($0, value) }
                })
            }
            for (id, totals) in byChat(response.meters) {
                if let i = positions[id], library.chats[i].meter != totals { library.chats[i].meter = totals }
            }
            for (id, usage) in byChat(response.usage) {
                if let i = positions[id], library.chats[i].usage != usage {
                    library.chats[i].usage = usage
                }
            }
            let pending = byChat(response.approvals)
            let approvalsChanged = approvals != pending
            var events = [UUID: ActivityState]()
            let ended = command.op == "poll" ? active.subtracting(running) : []
            if approvalsChanged || !ended.isEmpty {
                for id in ended.union(pending.keys) {
                    guard let chat = library.chats.first(where: { $0.id == id }) else { continue }
                    events[id] = ActivityState.notification(previous: approvals[id]?.id, pending: pending[id]?.id,
                        ended: ended.contains(id), failed: mapped[id] != nil, compacting: compacting.contains(id),
                        last: chat.messages.last)
                    if ended.contains(id), chat.group != nil {
                        events[id] = ActivityState.resolve(chat, approval: false, running: false, failed: false)
                    }
                }
                approvals = pending
            }
            let executing = byChat(response.tools)
            if tools != executing { tools = executing }
            // A failed compression has no new reply and must not offer to retry the previous one.
            if command.op == "compact" { compacting.insert(library.selected) }
            compacting.formIntersection(running.union(mapped.keys))
            let notices = mapped.filter { compacting.contains($0.key) }
            let replies = mapped.filter { !compacting.contains($0.key) }
            if compactionFailures != notices { compactionFailures = notices }
            if failures != replies { failures = replies }
            if storageError != response.storageError { storageError = response.storageError }
            if let ids = response.steering, ids != steering { steering = ids }
            let runningChanged = active != running
            if runningChanged { active = running }
            for id in ended where id != library.selected { unread.insert(id) }
            if runningChanged || approvalsChanged || !events.isEmpty || (command.op != "poll" && response.library != nil) {
                activityChanged?(events)
            }
            if !active.isEmpty && polling == nil { startPolling() }
            return true
        } catch {
            locked = true
            storageError = tr("无法读取后端数据，已停止写入。请检查 chats.sqlite 和旧版 chats.json。")
            return false
        }
    }

    static func pollInterval(visible: Bool, lowPower: Bool) -> Duration {
        .milliseconds(visible ? (lowPower ? 60 : 33) : (lowPower ? 200 : 100))
    }

    private var nextPoll: Duration? {
        guard !active.isEmpty else { return nil }
        return Self.pollInterval(visible: active.contains(library.selected), lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    private func startPolling() {
        polling = Task { [weak self] in
            defer { self?.polling = nil }
            while let interval = self?.nextPoll {
                do { try await Task.sleep(for: interval) } catch { return }
                guard self?.active.isEmpty == false, self?.dispatch(Command(op: "poll")) == true else { return }
            }
        }
    }
}
