// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore
@testable import Mowen

final class LocalPiTests: XCTestCase {
    private var folder: URL!
    private var source: LocalPi { LocalPi(root: folder.appendingPathComponent("local")) }
    private var destination: URL { folder.appendingPathComponent("app") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func write(_ text: String, _ path: String) throws {
        let url = source.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @MainActor
    func testDiscoveryCredentialsAndDefaults() async throws {
        let runtime = ProcessInfo.processInfo.environment["MOWEN_PI_RUNTIME"].map { URL(fileURLWithPath: $0) }
        let store = ChatStore(directory: destination, runtime: runtime ?? folder)
        let oauth = #"{"type":"oauth","access":"fake-access","refresh":"fake-refresh","expires":4123456789000,"accountId":"test-account"}"#
        XCTAssertFalse(source.detected)
        try write(#"{"defaultProvider":"openai-codex","defaultModel":"test","defaultThinkingLevel":"high"}"#, "settings.json")
        try write(#"{"providers":{"other":{"baseUrl":"https://local.invalid/v1","api":"openai-completions","apiKey":"fake-other"}}}"#, "models.json")
        try write(#"{"openai-codex":\#(oauth),"deepseek":{"type":"api_key","key":"fake-secret"}}"#, "auth.json")
        let original = try source.data("auth.json")
        let index = try source.scan()
        XCTAssertTrue(source.detected)
        XCTAssertEqual(index.items.count, 5)
        XCTAssertFalse(String(describing: index).contains("fake-"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.installer.agent.appendingPathComponent("auth.json").path))
        var keys = [String: String]()
        let sync = LocalPiSync(source, store: store, readKey: { keys[$0] ?? "" }, saveKey: { keys[$1] = $0 })
        let catalog = PiCatalog(providers: [
            .init(id: "openai-codex", name: "Codex", oauth: true, apiKey: false, signed: false),
            .init(id: "deepseek", name: "DeepSeek", oauth: false, apiKey: true, signed: false)
        ])
        for item in index.items {
            let first = try await sync.apply(item, catalog: catalog)
            let second = try await sync.apply(item, catalog: catalog)
            XCTAssertTrue(first)
            XCTAssertFalse(second)
        }
        XCTAssertEqual(keys["pi:deepseek"], "fake-secret")
        XCTAssertEqual(keys["https://local.invalid/v1/chat/completions"], "fake-other")
        XCTAssertEqual(try source.data("auth.json"), original)
        let state = try PiSyncState.read(store.installer)
        XCTAssertEqual(state.preference?.thinking, .high)
        XCTAssertEqual(state.preferredID, "openai-codex")
        let stateText = try String(contentsOf: PiSyncState.file(store.installer), encoding: .utf8)
        XCTAssertFalse(stateText.contains("fake-"))
        XCTAssertTrue(VerifiedModels(store.installer).groups(current: store.library.current.service).isEmpty)
        let authFile = store.installer.agent.appendingPathComponent("auth.json")
        let attrs = try FileManager.default.attributesOfItem(atPath: authFile.path)
        XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)
        if runtime != nil {
            let live = try await store.installer.catalog()
            XCTAssertTrue(live.providers.contains { $0.id == "openai-codex" && $0.signed })
        }
        let keyItem = try XCTUnwrap(index.items.first { $0.key == "deepseek" })
        try write(#"{"deepseek":{"type":"api_key","key":"fake-new"}}"#, "auth.json")
        _ = try await sync.apply(keyItem, catalog: catalog)
        XCTAssertEqual(keys["pi:deepseek"], "fake-new")
        keys["pi:deepseek"] = "app-modified"
        do { _ = try await sync.apply(keyItem, catalog: catalog); XCTFail("overwrote key") } catch {}
        XCTAssertEqual(keys["pi:deepseek"], "app-modified")
        for key in ["!touch /tmp/never", "ENV_KEY", "$ENV_KEY"] {
            try write(#"{"deepseek":{"type":"api_key","key":"\#(key)"}}"#, "auth.json")
            keys.removeAll()
            do { _ = try await sync.apply(keyItem, catalog: catalog); XCTFail("interpreted helper") } catch {}
            XCTAssertTrue(keys.isEmpty)
        }
    }

    @MainActor
    func testActiveBranchAndIncrementalHistorySurviveRestart() async throws {
        let file = "sessions/--private--/one.jsonl"
        let log = """
        {"type":"session","id":"a","cwd":"/forbidden"}
        {"type":"message","id":"1","parentId":null,"message":{"role":"user","content":"hello"}}
        {"type":"message","id":"2","parentId":"1","message":{"role":"assistant","content":"discarded"}}
        {"type":"message","id":"3","parentId":"1","message":{"role":"assistant","content":[{"type":"thinking","thinking":"hidden"},{"type":"text","text":"visible"}]}}
        {"type":"message","id":"4","parentId":"3","message":{"role":"toolResult","content":"secret"}}
        {"type":"session_info","id":"5","parentId":"4","name":"Example"}
        """
        try write(log, file)
        try write("{broken", "sessions/bad.jsonl")
        let scan = try source.scan()
        XCTAssertEqual(scan.skipped, 1)
        let item = try XCTUnwrap(scan.items.first)
        XCTAssertEqual(item.name, "Example")
        var id: UUID?
        do {
            let store = ChatStore(directory: destination, runtime: folder)
            let selected = store.library.selected
            let sync = LocalPiSync(source, store: store)
            let changed = try await sync.apply(item, catalog: nil)
            XCTAssertTrue(changed)
            let chat = try XCTUnwrap(store.library.chats.first { $0.piOrigin != nil })
            id = chat.id
            XCTAssertEqual(chat.messages.map(\.text), ["hello", "visible"])
            XCTAssertNil(chat.workspace)
            XCTAssertEqual(store.library.selected, selected)
            XCTAssertEqual(chat.policy, .request)
            store.rename(chat.id, name: "My title")
            store.shutdown()
        }
        let store = ChatStore(directory: destination, runtime: folder)
        let sync = LocalPiSync(source, store: store)
        let same = try await sync.apply(item, catalog: nil)
        XCTAssertFalse(same)
        let tail = """
        {"type":"message","id":"6","parentId":"5","message":{"role":"user","content":"again"}}
        {"type":"message","id":"7","parentId":"6","message":{"role":"assistant","content":"next"}}
        """
        try write(log + "\n" + tail, file)
        _ = try await sync.apply(item, catalog: nil)
        XCTAssertEqual(store.library.chats.count, 2)
        let chat = try XCTUnwrap(store.library.chats.first { $0.id == id })
        XCTAssertEqual(chat.name, "My title")
        XCTAssertEqual(chat.messages.map(\.text), ["hello", "visible", "again", "next"])
        try write(log, file)
        do { _ = try await sync.apply(item, catalog: nil); XCTFail("lost turns") } catch {}
        XCTAssertEqual(store.library.chats.first { $0.id == id }?.messages.count, 4)
    }

    @MainActor
    func testOfflinePackagesSkillsTemplatesAndMCP() async throws {
        let store = ChatStore(directory: destination, runtime: folder)
        let sync = LocalPiSync(source, store: store)
        let pkg = "npm/node_modules/@test/tool/"
        try write(#"{"packages":["npm:@test/tool@1.0.0"]}"#, "settings.json")
        try write(#"{"name":"@test/tool","version":"1.0.0","pi":{"extensions":["./index.ts"]},"dependencies":{"dep":"1"}}"#, pkg + "package.json")
        try write("throw new Error('must not run')", pkg + "index.ts")
        try write(#"{"name":"dep","version":"1.0.0"}"#, "npm/node_modules/dep/package.json")
        try write("export default () => {}", "extensions/local.ts")
        try write("---\nname: guide\ndescription: local guide\n---\nBody", "skills/guide/SKILL.md")
        try write("---\ndescription: Sample\n---\nSummarize", "prompts/demo.md")
        try write(#"{"mcpServers":{"sample":{"command":"echo","args":["a"]}}}"#, "mcp.json")
        let index = try source.scan()
        XCTAssertEqual(index.items.count, 5)
        for item in index.items {
            let imported = try await sync.apply(item, catalog: nil)
            let repeated = try await sync.apply(item, catalog: nil)
            XCTAssertTrue(imported)
            XCTAssertFalse(repeated)
        }
        let resources = try store.installer.resources()
        XCTAssertEqual(resources.filter(\.enabled).count, 1)
        let plugin = try XCTUnwrap(resources.first { $0.name == "@test/tool" })
        XCTAssertFalse(plugin.enabled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("Resources/\(plugin.id.uuidString)/node_modules/dep/package.json").path))
        XCTAssertEqual(try store.installer.agentSkills(home: destination).map(\.name), ["guide"])
        XCTAssertEqual(store.prompts.personal.first?.body, "Summarize")
        XCTAssertTrue(try store.installer.mcpText().contains("direct"))
        let server = try XCTUnwrap(index.items.first { $0.kind == .mcp })
        try store.installer.saveMCP(#"{"mcpServers":{"sample":{"command":"local"}}}"#)
        do { _ = try await sync.apply(server, catalog: nil); XCTFail("lost local server") } catch {}
        XCTAssertTrue(try store.installer.mcpText().contains("local"))
        try store.installer.toggle(plugin)
        try write("export default () => {}", pkg + "index.ts")
        _ = try await sync.apply(try XCTUnwrap(index.items.first { $0.name == plugin.name }), catalog: nil)
        let updated = try store.installer.resources().filter { $0.name == plugin.name }
        XCTAssertEqual(updated.count, 1)
        XCTAssertFalse(updated[0].enabled)
        XCTAssertNotEqual(updated[0].id, plugin.id)
    }

    @MainActor
    func testCredentialScopesAndChangedMCPRequireReview() async throws {
        let store = ChatStore(directory: destination, runtime: folder)
        try write(#"{"providers":{"custom":{"api":"openai-completions","baseUrl":"https://one.invalid/v1"}}}"#, "models.json")
        try write(#"{"custom":{"type":"api_key","key":"demo-token"}}"#, "auth.json")
        try write(#"{"mcpServers":{"server":{"command":"first"}}}"#, "mcp.json")
        let index = try source.scan()
        var keys: [String: String] = [:]
        let sync = LocalPiSync(source, store: store, readKey: { keys[$0] ?? "" }, saveKey: { keys[$1] = $0 })
        let credential = try XCTUnwrap(index.items.first { $0.kind == .credential })
        _ = try await sync.apply(credential, catalog: nil)
        XCTAssertEqual(keys, ["https://one.invalid/v1/chat/completions": "demo-token"])
        try write(#"{"providers":{"custom":{"api":"openai-completions","baseUrl":"https://two.invalid/v1"}}}"#, "models.json")
        do { _ = try await sync.apply(credential, catalog: nil); XCTFail("changed endpoint") } catch {}
        XCTAssertEqual(keys.count, 1)
        let server = try XCTUnwrap(index.items.first { $0.kind == .mcp })
        try write(#"{"mcpServers":{"server":{"command":"second"}}}"#, "mcp.json")
        do { _ = try await sync.apply(server, catalog: nil); XCTFail("changed command") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.installer.mcpFile.path))
    }

    func testRejectCyclesAndEscapingLinks() throws {
        try write("{}","settings.json")
        try FileManager.default.createSymbolicLink(at: source.root.appendingPathComponent("auth.json"),
                                                   withDestinationURL: source.root.appendingPathComponent("settings.json"))
        XCTAssertThrowsError(try source.json("auth.json"))
        XCTAssertNil(source.relative("../other"))
        try write("{\"type\":\"session\",\"id\":\"x\"}\n{\"type\":\"message\",\"id\":\"1\",\"parentId\":\"1\"}", "cycle.jsonl")
        XCTAssertThrowsError(try source.history("cycle.jsonl"))
    }
}
