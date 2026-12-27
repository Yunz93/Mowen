// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class SetupTests: XCTestCase {
    private var temp: URL!

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: temp) }

    func testFirstLaunchAndProviderLinks() {
        var library = Library()
        XCTAssertTrue(Provider.needsWelcome(seen: false, locked: false, library: library))
        XCTAssertFalse(Provider.needsWelcome(seen: true, locked: false, library: library))
        XCTAssertFalse(Provider.needsWelcome(seen: false, locked: true, library: library))
        library.chats[0].service = Provider.gemini.service
        XCTAssertFalse(Provider.needsWelcome(seen: false, locked: false, library: library))
        library.chats[0].service = Provider.deepSeek.service
        library.chats[0].messages = [Message(id: UUID(), role: .user, text: "你好", images: [], interrupted: false, model: nil)]
        XCTAssertFalse(Provider.needsWelcome(seen: false, locked: false, library: library))
        for item in Provider.allCases where item != .custom {
            XCTAssertEqual(Provider.matching(item.service), item)
            XCTAssertEqual(item.keyPage?.scheme, "https")
        }
        let unknown = Service(endpoint: "https://api.openai.com.example.com/v1/chat/completions", model: "test")
        XCTAssertNil(Provider.matching(unknown).keyPage)
    }

    @MainActor
    func testFailedVerificationPreservesChat() async {
        let store = ChatStore(directory: temp)
        let current = store.library.current
        do {
            try await store.verify(Provider.openAI.service, key: "has space")
            XCTFail("Invalid key accepted")
        } catch { XCTAssertTrue(error.localizedDescription.contains(LanguageSettings.shared.resolved == .english ? "key" : "密钥")) }
        XCTAssertEqual(current, store.library.current)
        XCTAssertFalse(store.running(current.id))
        XCTAssertNil(store.storageError)
        XCTAssertTrue(store.failures.isEmpty)
    }

    func testPinnedEngineAndLocalMCP() throws {
        let app = PiRuntime(parent: temp)
        let lockURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ChatCore/Pi/package-lock.json")
        let lock = try JSONSerialization.jsonObject(with: Data(contentsOf: lockURL)) as! [String: Any]
        let packages = lock["packages"] as! [String: [String: Any]]
        XCTAssertEqual(packages["node_modules/@earendil-works/pi-coding-agent"]?["version"] as? String, PiRuntime.version)
        for (name, value) in packages where !name.isEmpty {
            XCTAssertTrue((value["integrity"] as? String)?.hasPrefix("sha512-") == true)
            XCTAssertTrue((value["resolved"] as? String)?.hasPrefix("https://registry.npmjs.org/") == true)
        }
        try app.saveMCP(#"{"mcpServers":{"demo":{"command":"node","args":["demo.js"]}}}"#)
        let before = try app.mcpText()
        XCTAssertTrue(before.contains("direct"))
        XCTAssertThrowsError(try app.saveMCP(#"{"mcpServers":{"demo":{"url":"http://example.org"}}}"#))
        XCTAssertEqual(try app.mcpText(), before)
    }
}
