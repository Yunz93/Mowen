// SPDX-License-Identifier: MPL-2.0
import ChatCore
import Foundation
import Observation

@MainActor @Observable
final class CreationDraft {
    private(set) var destination: ChatDestination = .independent
    private(set) var folderError: String?
    private(set) var members: [UUID] = []
    private(set) var submitting = false
    private(set) var dirty = false
    var issue: String?
    var name = "" { didSet { changed() } }
    var goal = "" { didSet { changed() } }
    var showGoal = false
    var lead: UUID? { didSet { changed() } }

    init(library: Library, project: UUID? = nil) {
        if let project { select(project, library: library) }
        let available = (library.bots ?? []).filter { $0.capability?.available != false }.map(\.id)
        if let previous = library.chats.compactMap({ $0.group?.config }).first(where: {
            $0.members.allSatisfy(available.contains) && $0.members.contains($0.lead)
        }) {
            members = previous.members
            lead = previous.lead
        } else {
            members = available
            lead = members.first
        }
        dirty = false
    }

    private func changed() {
        dirty = true
        issue = nil
    }

    func select(_ id: UUID, library: Library) {
        guard let p = library.projects.first(where: { $0.id == id }) else {
            changed()
            folderError = "项目已移除，请重新选择工作目录。"
            return
        }
        choose(URL(fileURLWithPath: p.directory), library: library, project: id)
    }

    func choose(_ url: URL?, library: Library, project: UUID? = nil) {
        changed()
        do {
            destination = try url.map { try ChatDestination($0, in: library, project: project) } ?? .independent
            folderError = nil
        } catch {
            folderError = error.localizedDescription
        }
    }

    func toggle(_ id: UUID) {
        changed()
        if members.contains(id) {
            members.removeAll { $0 == id }
            if lead == id { lead = nil }
        } else {
            members.append(id)
            if members.count == 1 { lead = id }
        }
    }

    func addRecommended(to store: ChatStore) {
        guard (store.library.bots ?? []).isEmpty, !submitting else { return }
        let profiles = BotProfile.examples(store.library.current.service)
        guard store.saveBots(profiles) else {
            issue = store.commandError ?? store.storageError ?? "添加失败，请重新核对模型连接。"
            store.dismissCommandError()
            return
        }
        members = profiles.map(\.id)
        lead = members.first
        changed()
    }

    func refreshBots(_ bots: [BotProfile]) {
        let ids = Set(bots.map(\.id))
        guard members.contains(where: { !ids.contains($0) }) else { return }
        members.removeAll { !ids.contains($0) }
        if let lead, !ids.contains(lead) { self.lead = nil }
        issue = "成员资料已更新，请核对群成员与主理人。"
    }

    var folderName: String? {
        destination.folder.map { URL(fileURLWithPath: $0.directory).lastPathComponent }
    }

    func submit(to store: ChatStore) -> Bool {
        guard !submitting, folderError == nil else { return false }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.unicodeScalars.count <= 60 else { return fail("请输入群名称，最多 60 个字。") }
        guard !members.isEmpty else { return fail("请至少选择一位成员。") }
        guard let lead, members.contains(lead) else { return fail("请从已选成员中指定主理人。") }
        guard goal.unicodeScalars.count <= 2000 else { return fail("群目标最多 2000 个字。") }
        let initial = InitialGroup(name: title, members: members, lead: lead, goal: goal)
        submitting = true
        guard store.startChat(in: destination, group: initial) else {
            let message = store.commandError ?? store.storageError ?? "创建失败，请核对当前会话。"
            store.dismissCommandError()
            submitting = false
            return fail(message)
        }
        return true
    }

    private func fail(_ reason: String) -> Bool {
        issue = reason
        return false
    }
}
