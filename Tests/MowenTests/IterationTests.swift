// SPDX-License-Identifier: MPL-2.0
import XCTest
import SwiftUI
@testable import ChatCore
@testable import Mowen

@MainActor
final class IterationTests: XCTestCase {
    func testNotificationsOnlyOnNewApprovalOrTerminalReply() {
        let request = UUID()
        var reply = Message(id: UUID(), role: .assistant, text: "", images: [], interrupted: true, model: nil)
        func event(_ previous: UUID?, _ pending: UUID?, ended: Bool = false, failed: Bool = false,
                   compact: Bool = false) -> ActivityState? {
            ActivityState.notification(previous: previous, pending: pending, ended: ended,
                                       failed: failed, compacting: compact, last: reply)
        }
        XCTAssertEqual(event(nil, request), .approval)
        XCTAssertNil(event(request, request))
        XCTAssertNil(event(request, nil))
        XCTAssertNil(event(nil, nil, ended: true))
        XCTAssertEqual(event(nil, nil, ended: true, failed: true), .failed)
        reply.interrupted = false
        XCTAssertEqual(event(nil, nil, ended: true), .finished)
        XCTAssertNil(event(nil, nil, ended: true, compact: true))
    }

    private func checkPanel<V: View>(_ view: V, _ name: String, compact: Bool,
                                     preview: String = "MOWEN_PANEL_PREVIEW") async throws {
        let scheme: ColorScheme = compact ? .dark : .light
        let palette = Palette(scheme, accent: .clay, glass: !compact)
        let panel = view.windowSurface(.sheet).background(palette.canvas)
            .environment(\.colorScheme, scheme).environment(\.inkPalette, palette)
            .foregroundStyle(palette.ink)
        let host = NSHostingView(rootView: panel)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await Task.sleep(for: .milliseconds(70))
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.fittingSize.width, compact ? 326 : 480, accuracy: 1, name)
        XCTAssertLessThanOrEqual(host.fittingSize.height, compact ? 390 : 520, name)
        if let path = ProcessInfo.processInfo.environment[preview] {
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name)-\(compact).png"))
        }
    }

    func testNewSheetsFitMiniAndStandard() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ChatStore(directory: root)
        defer { store.shutdown() }
        let data = Data(#"{"id":"00000000-0000-0000-0000-000000000001","directory":"/tmp/Mowen"}"#.utf8)
        let project = try JSONDecoder().decode(LocalProject.self, from: data)
        var chat = Conversation()
        chat.messages = [
            Message(id: UUID(), role: .user, text: "怎样导出当前对话？", images: [], interrupted: false, model: nil),
            Message(id: UUID(), role: .assistant, text: "在对话菜单中选择「导出对话」，选择文件格式后保存。",
                    images: [], interrupted: false, model: nil)
        ]
        for compact in [false, true] {
            try await checkPanel(AdvancedConnection(store: store, compact: compact, resume: false,
                                                    back: {}, finish: { _ in }), "connection", compact: compact)
            try await checkPanel(ProjectPreferences(store: store, project: project, compact: compact),
                                 "project", compact: compact)
            try await checkPanel(ExportDialog(export: ConversationExport(chat), compact: compact), "export", compact: compact)
            try await checkPanel(ExportDialog(export: ConversationExport(Conversation()), compact: compact),
                                 "empty-export", compact: compact)
            try await checkPanel(KeyStorageDialog(vault: store.vault, compact: compact,
                                                  prompt: KeyStoragePrompt(initial: .encrypted)) { _ in },
                                 "storage", compact: compact)
            let failure = String(repeating: "钥匙串不可用。", count: 32)
            try await checkPanel(KeyStorageDialog(vault: store.vault, compact: compact,
                                                  prompt: KeyStoragePrompt(initial: .encrypted, failure: failure)) { _ in },
                                 "storage-error", compact: compact)
        }
        try await store.vault.unlock(UUID().uuidString)
        try store.vault.write("fixture", account: "test")
        store.vault.clear()
        for compact in [false, true] {
            let prompt = KeyStoragePrompt(initial: .encrypted, unlockOnly: true)
            try await checkPanel(KeyStorageDialog(vault: store.vault, compact: compact, prompt: prompt) { _ in },
                                 "unlock", compact: compact)
        }
    }

    func testNotificationPreferencesFitBothWindows() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ChatStore(directory: root)
        defer { store.shutdown() }
        for compact in [false, true] {
            defaults.set(compact, forKey: "taskBadge")
            try await checkPanel(NotificationPreferences(store: store, compact: compact).defaultAppStorage(defaults),
                                 "notifications", compact: compact, preview: "MOWEN_NOTIFICATION_PREVIEW")
        }
    }

    func testRememberUnlockRestoresOnlyMatchingVault() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = APIKeyVault(directory: root)
        let password = UUID().uuidString
        let token = UUID().uuidString
        try await vault.unlock(password)
        var saved = [String: Data]()
        try vault.rememberUnlock { saved[$0] = $1 }
        try vault.write(token, account: "test")
        vault.clear()
        XCTAssertFalse(vault.unlocked)
        let reopened = APIKeyVault(directory: root)
        reopened.restoreUnlock { _ in nil }
        XCTAssertFalse(reopened.unlocked)
        reopened.restoreUnlock { _ in Data(repeating: 0, count: 32) }
        XCTAssertFalse(reopened.unlocked)
        reopened.restoreUnlock { saved[$0] }
        XCTAssertEqual(try reopened.read("test"), token)
        let data = try XCTUnwrap(saved.values.first)
        XCTAssertNotEqual(data, Data(password.utf8))
        let file = try Data(contentsOf: root.appendingPathComponent("api-keys.enc"))
        XCTAssertNil(file.range(of: data))
        saved.removeAll()
        reopened.clear()
        reopened.restoreUnlock { saved[$0] }
        XCTAssertFalse(reopened.unlocked)
        try await reopened.unlock(password)
        XCTAssertEqual(try reopened.read("test"), token)
    }

    func testCustomAddressAndAccountIsolation() throws {
        let id = UUID()
        func model(_ address: String, _ api: CustomAPI = .openAI) -> Service? {
            api.service(address: address, model: "test", id: id)
        }
        let local = try XCTUnwrap(model("http://127.0.0.1:11434/v1/"))
        XCTAssertEqual(local.endpoint, "http://127.0.0.1:11434/v1/chat/completions")
        XCTAssertEqual(model(local.endpoint), local)
        let gateway = try XCTUnwrap(model("https://example.com/tenant/v1", .anthropic))
        XCTAssertEqual(gateway.endpoint, "https://example.com/tenant/v1/messages")
        XCTAssertEqual(model(gateway.endpoint, .anthropic), gateway)
        XCTAssertNotEqual(gateway.account, local.account)
        XCTAssertNotEqual(model("https://api.openai.com/v1")?.account, Service.presets[1].account)
        XCTAssertNil(model("https://user:pass@example.com/v1"))
        XCTAssertNil(model("https://example.com/v1?key=value"))
        XCTAssertNil(model("http://localhost.example.org"))
        XCTAssertNil(model("http://192.168.1.1"))
        XCTAssertFalse(Service(endpoint: local.endpoint, model: "test").supportedProvider)
    }

    func testExportRedactsWholeQuotedValuesAndPreservesNearbyText() {
        var chat = Conversation()
        let question = #"password="demo words only" after, api_key='one,two}three' end"#
        let answer = #"{"access_token":"demo\" words,rest","next":"keep"}"# +
            "\nrefresh_token='not closed\nnext line\nAPI_KEY=bare-value"
        chat.messages = [
            Message(id: UUID(), role: .user, text: question, images: [], interrupted: false, model: nil),
            Message(id: UUID(), role: .assistant, text: answer, images: [], interrupted: false, model: nil)
        ]
        let export = ConversationExport(chat)
        for format in ConversationExport.Format.allCases {
            let document = export.document(format)
            XCTAssertTrue(document.contains("[REDACTED] after, [REDACTED] end"))
            XCTAssertTrue(document.contains(#""next":"keep""#))
            XCTAssertTrue(document.contains("next line"))
            XCTAssertEqual(document.components(separatedBy: "[REDACTED]").count, 6)
            for secret in ["demo", "words", "only", "one,two", "three", "rest", "closed", "bare-value"] {
                XCTAssertFalse(document.contains(secret))
            }
        }
    }

    func testExportOmitsUnfinishedPairsAndEscapesHTML() throws {
        func message(_ role: Message.Role, _ text: String, interrupted: Bool = false) throws -> Message {
            Message(id: UUID(), role: role, text: text, images: [],
                    files: [try Attachment(name: "private", text: "excluded-file")],
                    steps: nil, interrupted: interrupted, model: nil)
        }
        var chat = Conversation()
        chat.messages = try [message(.user, "<script>alert(1)</script>"),
                             message(.assistant, "API_KEY=test-only-value"),
                             message(.user, "unfinished"), message(.assistant, "stopped", interrupted: true)]
        let export = ConversationExport(chat)
        XCTAssertEqual(export.turns.count, 1)
        let html = export.document(.html)
        XCTAssertTrue(html.contains("&lt;script&gt;"))
        XCTAssertFalse(html.contains("<script>"))
        for format in ConversationExport.Format.allCases {
            let text = export.document(format)
            for excluded in ["test-only-value", "excluded-file", "unfinished", "stopped"] {
                XCTAssertFalse(text.contains(excluded))
            }
        }
    }
}
