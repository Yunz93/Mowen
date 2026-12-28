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
        XCTAssertEqual(index.items.count, 3)
        XCTAssertFalse(index.items.contains { $0.key == "other" })
        XCTAssertFalse(String(describing: index).contains("fake-"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.installer.agent.appendingPathComponent("auth.json").path))
        var keys = [String: String]()
        let sync = LocalPiSync(source, store: store, readKey: { keys[$0] ?? "" }, saveKey: { value, account, _ in keys[account] = value })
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
        XCTAssertNil(keys["https://local.invalid/v1/chat/completions"])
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
        let original = try store.installer.mcpText()
        XCTAssertFalse(try MCPPermissions(original).scope(for: "sample").enabled)
        let limited = ExtensionScope(enabled: true, projects: [UUID()])
        try store.installer.setMCPScope(limited, for: "sample", expected: original)
        let changed = try await sync.apply(server, catalog: nil)
        XCTAssertFalse(changed)
        XCTAssertEqual(try MCPPermissions(store.installer.mcpText()).scope(for: "sample"), limited)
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
        try write(#"{"providers":{"openai":{"api":"openai-completions","baseUrl":"https://api.openai.com/v1"}}}"#, "models.json")
        try write(#"{"openai":{"type":"api_key","key":"demo-token"}}"#, "auth.json")
        try write(#"{"mcpServers":{"server":{"command":"first"}}}"#, "mcp.json")
        let index = try source.scan()
        var keys: [String: String] = [:]
        let sync = LocalPiSync(source, store: store, readKey: { keys[$0] ?? "" }, saveKey: { value, account, _ in keys[account] = value })
        let credential = try XCTUnwrap(index.items.first { $0.kind == .credential })
        _ = try await sync.apply(credential, catalog: nil)
        XCTAssertEqual(keys, ["https://api.openai.com/v1/chat/completions": "demo-token"])
        try write(#"{"providers":{"openai":{"api":"openai-completions","baseUrl":"https://two.invalid/v1"}}}"#, "models.json")
        do { _ = try await sync.apply(credential, catalog: nil); XCTFail("changed endpoint") } catch {}
        XCTAssertFalse(try source.scan().items.contains { $0.kind == .credential || $0.kind == .models })
        XCTAssertEqual(keys.count, 1)
        let server = try XCTUnwrap(index.items.first { $0.kind == .mcp })
        try write(#"{"mcpServers":{"server":{"command":"second"}}}"#, "mcp.json")
        do { _ = try await sync.apply(server, catalog: nil); XCTFail("changed command") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.installer.mcpFile.path))
    }

    @MainActor
    func testPackageAndNamesakeSkillCanSyncIndependentlyInEitherOrder() async throws {
        let pkg = "npm/node_modules/stock/"
        try write(#"{"packages":["npm:stock"]}"#, "settings.json")
        try write(#"{"name":"stock","pi":{"extensions":["./index.ts"],"skills":["./skills"]}}"#, pkg + "package.json")
        try write("export default () => {}", pkg + "index.ts")
        let document = "---\nname: stock\ndescription: Stock check\n---\nInspect stock"
        try write(document, pkg + "skills/stock/SKILL.md")
        let items = try source.scan().items
        XCTAssertEqual(items.count, 2)
        for (index, order) in [items, Array(items.reversed())].enumerated() {
            let app = destination.appendingPathComponent(String(index))
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            let store = ChatStore(directory: app, runtime: folder)
            defer { store.shutdown() }
            let sync = LocalPiSync(source, store: store)
            for row in order {
                let first = try await sync.apply(row, catalog: nil)
                XCTAssertTrue(first)
            }
            let plugin = try XCTUnwrap(store.installer.resources().first(where: \.hasPlugin))
            XCTAssertFalse(plugin.enabled)
            XCTAssertEqual(try store.installer.agentSkills(home: app).map(\.name), ["stock"])
            try store.installer.toggle(plugin)
            for row in order {
                let repeated = try await sync.apply(row, catalog: nil)
                XCTAssertFalse(repeated)
            }
            XCTAssertTrue(try store.installer.resources().first(where: \.hasPlugin)?.enabled == true)
            let other = LocalPi(root: folder.appendingPathComponent("other"))
            try FileManager.default.createDirectory(at: other.root.appendingPathComponent("skills/stock"), withIntermediateDirectories: true)
            try Data(document.utf8).write(to: other.root.appendingPathComponent("skills/stock/SKILL.md"))
            let duplicate = try XCTUnwrap(other.scan().items.first)
            do {
                _ = try await LocalPiSync(other, store: store).apply(duplicate, catalog: nil)
                XCTFail("Same-kind conflict overwritten")
            } catch is SetupError {}
            XCTAssertEqual(try store.installer.resources().count, 2)
        }
    }

    @MainActor
    func testSkillUpdatePreservesDisabledStateAndSourceDeletionLeavesCopy() async throws {
        let path = "skills/stock/SKILL.md"
        let v1 = "---\nname: stock\ndescription: Stock check\n---\nFirst"
        try write(v1, path)
        let store = ChatStore(directory: destination, runtime: folder)
        defer { store.shutdown() }
        let sync = LocalPiSync(source, store: store)
        let item = try XCTUnwrap(source.scan().items.first)
        _ = try await sync.apply(item, catalog: nil)
        let skill = try XCTUnwrap(store.installer.agentSkills(home: destination).first)
        let resource = try XCTUnwrap(store.installer.resources().first)
        try store.installer.toggle(resource)
        try write(v1 + "\nSecond", path)
        _ = try await sync.apply(item, catalog: nil)
        let updated = try XCTUnwrap(store.installer.resources().first)
        XCTAssertFalse(updated.enabled)
        XCTAssertTrue(try store.installer.agentSkills(home: destination).isEmpty)
        XCTAssertThrowsError(try store.installer.skillReference(skill))
        try FileManager.default.removeItem(at: source.root.appendingPathComponent(path))
        XCTAssertTrue(try source.scan().items.isEmpty)
        try store.installer.toggle(updated)
        let copy = try XCTUnwrap(store.installer.agentSkills(home: destination).first)
        XCTAssertTrue(try store.installer.skillReference(copy).text.hasSuffix("Second"))
    }

    func testSkillOnlyScanMatchesOriginalPathAndSkipsCredentialsAndHistory() throws {
        let text = "---\nname: plan\ndescription: Plan\n---\nDraft"
        try write(text, "skills/plan/SKILL.md")
        try write(text, "skills/other/SKILL.md")
        try write("bad JSON", "auth.json")
        try write("invalid", "sessions/invalid.jsonl")
        let item = LocalPi.Item(kind: .skill, name: "plan", path: "skills/plan/SKILL.md")
        let index = try source.scan(skillSource: source.identity(item))
        XCTAssertEqual(index.items.map(\.id), [item.id])
        XCTAssertEqual(index.skipped, 0)
        XCTAssertTrue(try source.scan(skillSource: "other").items.isEmpty)
    }

    func testIncompleteHistoryDoesNotBecomeAnAnswerOrLeakIntoTheNextTurn() throws {
        let path = "sessions/stock.jsonl"
        let header = #"{"type":"session","id":"stock"}"#
        let question = #"{"type":"message","message":{"role":"user","content":"unfinished"}}"#
        let completed = """
        {"type":"message","message":{"role":"user","content":"new question"}}
        {"type":"message","message":{"role":"assistant","stopReason":"stop","content":"final"}}
        """
        for reason in ["error", "aborted", "pending", "deferred", "toolUse", "length"] {
            let interrupted = """
            \(header)
            \(question)
            {"type":"message","message":{"role":"assistant","stopReason":"toolUse","content":"working"}}
            {"type":"message","message":{"role":"assistant","stopReason":"\(reason)","content":"partial"}}
            """
            try write(interrupted, path)
            XCTAssertThrowsError(try source.history(path), reason)
            try write(interrupted + "\n" + completed, path)
            XCTAssertEqual(try source.history(path).turns, [["new question", "final"]], reason)
        }
        try write(header + "\n" + question + "\n" +
                  #"{"type":"message","message":{"role":"assistant","stopReason":"error","content":[]}}"# +
                  "\n" + completed, path)
        XCTAssertEqual(try source.history(path).turns, [["new question", "final"]])
        let retried = """
        \(header)
        \(question)
        {"type":"message","message":{"role":"assistant","stopReason":"error","content":"failed attempt"}}
        {"type":"message","message":{"role":"assistant","stopReason":"toolUse","content":"checking"}}
        {"type":"message","message":{"role":"toolResult","content":"private"}}
        {"type":"message","message":{"role":"assistant","stopReason":"stop","content":"done"}}
        """
        try write(retried, path)
        XCTAssertEqual(try source.history(path).turns, [["unfinished", "checking\n\ndone"]])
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
