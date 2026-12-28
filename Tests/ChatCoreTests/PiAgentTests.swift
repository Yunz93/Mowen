// SPDX-License-Identifier: MPL-2.0
import CFNetwork
import XCTest
@testable import ChatCore

final class PiAgentTests: XCTestCase {
    func testMCPRejectsInvalidEditsWithoutOverwritingConfiguration() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let runtime = PiRuntime(parent: dir)
        try runtime.saveMCP(try runtime.mcpText())
        try runtime.saveMCP(#"{"mcpServers":{"report":{"command":"python3","args":["metrics.py"]}}}"#)
        let saved = try runtime.mcpText()
        XCTAssertTrue(saved.contains("direct"))
        for text in ["{", #"{“mcpServers”:{}}"#, #"{"mcpServers":{"report":{"command":"   "}}}"#,
                     #"{"mcpServers":{"x":{"command":"python3","url":42}}}"#,
                     #"{"mcpServers":{"x":{"url":"http://example.invalid"}}}"#] {
            XCTAssertThrowsError(try runtime.saveMCP(text)) { XCTAssertTrue($0 is SetupError) }
            XCTAssertEqual(try runtime.mcpText(), saved)
        }
    }

    func testReferenceIncludesOnlyVisibleTextWithinLimit() throws {
        var chat = Conversation()
        XCTAssertThrowsError(try chat.reference())
        chat.messages = [Message(id: UUID(), role: .user, text: "旧内容" + String(repeating:"行",count:8100),
                                 images: [Data([1])], files: [try Attachment(name:"附件",text:"隐私")],
                                 interrupted:false,model:nil),
                         Message(id: UUID(), role: .assistant, text:"未完成", images:[],interrupted:true,model:nil)]
        let result = try chat.reference()
        XCTAssertEqual(result.text, String(repeating:"行",count:8000))
    }

    func testNamesAndAttachments() throws {
        for value in ["a", "pi-preview", "@demo/agent"] { XCTAssertTrue(PackageInfo.validName(value)) }
        for value in ["-g", "../abc", "https://evil", "pi@next", "x\n", "@foo/..", "a b"] {
            XCTAssertFalse(PackageInfo.validName(value))
        }
        XCTAssertThrowsError(try Attachment(name: "empty.pdf", text: "  "))
        XCTAssertThrowsError(try Attachment(name: "big.txt", text: String(repeating: "a", count: 131073)))
    }

    @MainActor
    func testThinkingAndDocumentSurviveRestart() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ChatStore(directory: dir)
        store.think(.high)
        let file = try Attachment(name: "旅行.md", text: "试验")
        XCTAssertTrue(store.send(text: "", images: [], key: "fake", files: [file]))
        store.stop(store.library.selected)
        let reopened = ChatStore(directory: dir)
        XCTAssertEqual(reopened.library.current.thinking, .high)
        XCTAssertEqual(reopened.library.current.messages.first?.files, [file])
        XCTAssertEqual(reopened.library.current.title, file.name)
        reopened.create()
        XCTAssertNil(reopened.library.current.thinking)
    }

    @MainActor
    func testPolicyIsPerChatAndDefaultsToRequest() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ChatStore(directory: dir)
        let first = store.library.selected
        XCTAssertEqual(store.library.current.policy, .request)
        store.setPolicy(.risk)
        store.create()
        XCTAssertEqual(store.library.current.policy, .request)
        store.setPolicy(.disabled)
        let reopened = ChatStore(directory: dir)
        XCTAssertEqual(reopened.library.current.policy, .disabled)
        reopened.select(first)
        XCTAssertEqual(reopened.library.current.policy, .risk)
    }

    func testLocalResourceLifecycle() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let installer = PiRuntime(parent: dir)
        let source = dir.appendingPathComponent("itinerary/SKILL.md")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("---\nname: itinerary\ndescription: demo\n---\nPlan.".utf8).write(to: source)
        try await installer.add(local: source)
        let first = try XCTUnwrap(installer.resources().first)
        try installer.toggle(first)
        let disabled = try XCTUnwrap(installer.resources().first)
        XCTAssertFalse(disabled.enabled)
        try await installer.refresh(disabled)
        let updated = try XCTUnwrap(installer.resources().first)
        XCTAssertNotEqual(updated.id, first.id)
        XCTAssertFalse(updated.enabled)
        try Data().write(to: source)
        do { try await installer.refresh(updated); XCTFail("Invalid resource accepted") } catch {}
        XCTAssertEqual(try installer.resources().first?.id, updated.id)
        try installer.toggle(updated, remove: true)
        XCTAssertTrue(try installer.resources().isEmpty)
    }

    #if os(macOS)
    func testOpenAIRoutesRespectProxyExceptionsAndRejectCredentials() throws {
        var settings: [String: Any] = [
            kCFNetworkProxiesHTTPSEnable as String: 1,
            kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPSPort as String: 1082,
            kCFNetworkProxiesExceptionsList as String: ["chatgpt.com"]
        ]
        let routes = OpenAINetwork.routes(settings as CFDictionary)
        XCTAssertEqual(routes["auth.openai.com"], "http://127.0.0.1:1082")
        XCTAssertNil(routes["chatgpt.com"])
        settings[kCFNetworkProxiesHTTPSProxy as String] = "user:secret@localhost"
        XCTAssertTrue(OpenAINetwork.routes(settings as CFDictionary).isEmpty)
        XCTAssertTrue(OpenAINetwork.routes([:] as CFDictionary).isEmpty)
    }

    func testEmbeddedCatalogAndPackages() async throws {
        guard let base = ProcessInfo.processInfo.environment["MOWEN_PI_RUNTIME"] else { throw XCTSkip("Requires embedded Pi") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Application Support")
        defer { try? FileManager.default.removeItem(at: dir) }
        let installer = PiRuntime(parent: dir, runtime: URL(fileURLWithPath: base))
        XCTAssertTrue(installer.ready)
        let login = try installer.process("login", "openai-codex")
        XCTAssertEqual(login.environment?["NODE_USE_SYSTEM_CA"], "1")
        XCTAssertEqual(login.environment?["HTTPS_PROXY"], OpenAINetwork.routes()[OpenAINetwork.auth])
        XCTAssertNil(login.environment?["NODE_TLS_REJECT_UNAUTHORIZED"])
        XCTAssertNil(try installer.process("available", "openai").environment?["HTTPS_PROXY"])
        XCTAssertEqual(try installer.process("available", "openai-codex", oauth: true).environment?["NODE_USE_SYSTEM_CA"], "1")
        XCTAssertNil(try installer.process("install", "npm:test").environment?["HTTPS_PROXY"])
        let catalog = try await installer.catalog()
        XCTAssertEqual(Set(catalog.providers.map(\.id)), Set(ModelProviders.names.keys))
        XCTAssertTrue(catalog.providers.contains { $0.id == "openai-codex" && $0.oauth })
        XCTAssertTrue(catalog.providers.contains { $0.id == "openai" && $0.apiKey })
        do {
            _ = try await installer.availableModels(provider: "openai", oauth: true, key: "")
            XCTFail("An isolated account cannot load OAuth models before login")
        } catch let error as SetupError {
            XCTAssertEqual(error.localizedDescription, tr("请重新登录 Pi 模型服务。"))
        }
        // Opt in with an older published test version. Never start an agent with this package.
        let env = ProcessInfo.processInfo.environment
        if let name = env["MOWEN_TEST_PLUGIN"], let version = env["MOWEN_TEST_PLUGIN_VERSION"] {
            try await installer.add(npm: PackageInfo(name: name, version: version, description: nil))
            let original = try XCTUnwrap(installer.resources().first)
            XCTAssertEqual(original.version, version)
            try installer.toggle(original)
            try await installer.refresh(try XCTUnwrap(installer.resources().first))
            let updated = try XCTUnwrap(installer.resources().first)
            XCTAssertNotEqual(updated.version, version)
            XCTAssertFalse(updated.enabled)
            try installer.toggle(updated, remove: true)
            XCTAssertTrue(try installer.resources().isEmpty)
        }
    }
    #endif
}
