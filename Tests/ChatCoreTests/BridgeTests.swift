// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class BridgeTests: XCTestCase {
    private var directory: URL!
    private var file: URL { directory.appendingPathComponent("chats.json") }
    private let local = Service(endpoint: "https://127.0.0.1:1/chat/completions", model: "test")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    @MainActor
    func testV1RoundTripAndSidebar() async throws {
        var old = Library()
        let messages = [
            Message(id: UUID(), role: .user, text: "寻找 Mars", images: [Data([1, 2])], interrupted: false, model: nil),
            Message(id: UUID(), role: .assistant, text: "火星", images: [], interrupted: false, model: "v1")
        ]
        old.chats[0].messages = messages
        try JSONEncoder().encode(old).write(to: file)
        let store = ChatStore(directory: directory)
        XCTAssertFalse(store.locked)
        XCTAssertEqual(store.library.current.messages, messages)
        XCTAssertTrue(store.library.current.matches("mars"))
        let first = old.selected
        store.pin(first)
        store.rename(first, name: "  星球 🌎 ")
        store.configure(local)
        store.create()
        let second = store.library.selected
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(store.library.current.service, local)
        store.select(first)
        XCTAssertEqual(store.library.current.title, "星球 🌎")
        XCTAssertTrue(store.library.current.pinned)
        let restored = ChatStore(directory: directory)
        XCTAssertEqual(restored.library.selected, first)
        XCTAssertEqual(restored.library.current.messages, messages)
        XCTAssertFalse(restored.send(text: "continue", images: [], key: "fake"))
        restored.retry(key: "fake")
        restored.resume(key: "fake")
        XCTAssertFalse(restored.delegate("task", key: "fake"))
        XCTAssertFalse(restored.busy)
        XCTAssertEqual(restored.library.current.messages, messages)
        XCTAssertTrue(restored.configure(Service.presets[1]))
        XCTAssertEqual(restored.library.current.messages, messages)
        restored.delete(first)
        XCTAssertEqual(restored.library.selected, second)
        restored.delete(second)
        XCTAssertEqual(restored.library.chats.count, 1)
        XCTAssertFalse(restored.library.selected == second)
    }

    @MainActor
    func testCorruptHistoryIsPreserved() async throws {
        let data = Data("broken history".utf8)
        try data.write(to: file)
        let store = ChatStore(directory: directory)
        XCTAssertTrue(store.locked)
        store.save()
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    @MainActor
    func testValidationBeforeSending() async {
        let store = ChatStore(directory: directory)
        store.configure(local)
        for url in ["http://example.com", "https://user@host/path", "https://host/?key=x", "file:///etc"] {
            store.configure(Service(endpoint: url, model: "test"))
            XCTAssertEqual(store.library.current.service, local)
        }
        XCTAssertTrue(store.configure(Service.presets[0]))
        XCTAssertFalse(store.send(text: " ", images: [], key: "key"))
        XCTAssertFalse(store.send(text: "hi", images: [], key: "a\nb"))
        XCTAssertFalse(store.send(text: "hi", images: [Data()], key: "key"))
        XCTAssertTrue(store.library.current.messages.isEmpty)
    }

    @MainActor
    func testStopRetryAndErrorPolling() async throws {
        let store = ChatStore(directory: directory, runtime: directory.appendingPathComponent("no-runtime"))
        let id = store.library.selected
        XCTAssertTrue(store.send(text: "hi", images: [Data([42])], key: "private-test-key"))
        XCTAssertTrue(store.running(id))
        XCTAssertFalse(store.send(text: "duplicate", images: [], key: "private-test-key"))
        store.stop(id)
        XCTAssertFalse(store.running(id))
        XCTAssertEqual(store.library.current.messages.last?.interrupted, true)
        let stopped = store.library.current.messages.last?.id
        store.retry(key: "private-test-key")
        XCTAssertNotEqual(store.library.current.messages.last?.id, stopped)
        store.create()
        let other = store.library.selected
        for _ in 0..<200 where store.running(id) { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(store.running(id))
        XCTAssertNotNil(store.failures[id])
        XCTAssertNil(store.failures[other])
        XCTAssertTrue(store.library.current.messages.isEmpty)
        store.select(id)
        XCTAssertEqual(store.library.current.messages.count, 2)
        XCTAssertEqual(store.library.current.messages.first?.images, [Data([42])])
        XCTAssertNil(try Data(contentsOf: directory.appendingPathComponent("chats.sqlite")).range(of: Data("private-test-key".utf8)))
        store.retry(key: "key")
        store.delete(id)
        XCTAssertFalse(store.running(id))
        XCTAssertEqual(store.library.selected, other)
    }
}
