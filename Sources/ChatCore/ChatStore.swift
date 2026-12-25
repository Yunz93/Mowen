import Foundation
import Observation

// A presentation snapshot. Only the Rust backend mutates the durable conversation state.
@MainActor
@Observable
package final class ChatStore {
    package private(set) var library = Library()
    package private(set) var failures: [UUID: String] = [:]
    package private(set) var storageError: String?
    package private(set) var locked = false
    private let backend = Bridge()
    private var active: Set<UUID> = []
    @ObservationIgnored private var polling: Task<Void, Never>?

    package init(directory: URL) {
        if !dispatch(Command(op: "open", directory: directory.path, initial: library)) { locked = true }
    }

    package func running(_ id: UUID) -> Bool { active.contains(id) }
    package func save() { dispatch(Command(op: "save")) }
    package func select(_ id: UUID) { dispatch(Command(op: "select", id: id)) }
    package func create() { dispatch(Command(op: "create")) }
    package func delete(_ id: UUID) { dispatch(Command(op: "delete", id: id)) }
    package func pin(_ id: UUID) { dispatch(Command(op: "pin", id: id)) }
    package func rename(_ id: UUID, name: String) { dispatch(Command(op: "rename", id: id, name: name)) }
    @discardableResult
    package func configure(_ service: Service) -> Bool {
        dispatch(Command(op: "configure", service: service)) && storageError == nil
    }

    // Uses a separate Rust run so verification cannot mutate the active conversation.
    package func verify(_ service: Service, key: String) async throws {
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
    package func retry(key: String) { dispatch(Command(op: "retry", key: key)) }

    @discardableResult
    package func send(text: String, images: [Data], key: String) -> Bool {
        dispatch(Command(op: "send", text: text, images: images, key: key))
    }

    @discardableResult
    private func dispatch(_ command: Command) -> Bool {
        guard !locked else { return false }
        do {
            let response = try backend.call(command)
            if let error = response.error { storageError = error; return false }
            guard let running = response.active, let errors = response.failures, let updates = response.updates else {
                storageError = response.fatal ?? "后端返回异常，请重新打开墨问。"
                locked = true
                return false
            }
            if let snapshot = response.library { library = snapshot }
            for update in updates {
                guard let index = library.chats.firstIndex(where: { $0.id == update.chat }),
                      library.chats[index].messages.last?.id == update.reply else { continue }
                let last = library.chats[index].messages.count - 1
                library.chats[index].messages[last].text += update.text
                library.chats[index].messages[last].interrupted = update.interrupted
            }
            let mapped = Dictionary(uniqueKeysWithValues: errors.compactMap { key, value in
                UUID(uuidString: key).map { ($0, value) }
            })
            if failures != mapped { failures = mapped }
            if storageError != response.storageError { storageError = response.storageError }
            if active != running { active = running }
            if !active.isEmpty && polling == nil { startPolling() }
            return true
        } catch {
            locked = true
            storageError = "无法读取后端数据，已停止写入。请检查 chats.json。"
            return false
        }
    }

    private func startPolling() {
        polling = Task { [weak self] in
            defer { self?.polling = nil }
            while self?.active.isEmpty == false {
                try? await Task.sleep(nanoseconds: 33_000_000)
                guard self?.dispatch(Command(op: "poll")) == true else { return }
            }
        }
    }
}
