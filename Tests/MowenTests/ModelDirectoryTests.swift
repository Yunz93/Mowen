// SPDX-License-Identifier: MPL-2.0
import Security
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

final class ModelDirectoryTests: XCTestCase {
    @MainActor
    func testOnlyTheCurrentCredentialCanPopulateTheList() async throws {
        let list = ModelDirectory()
        func waitFor(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while !condition() && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(condition())
        }
        func entry(_ id: String) -> PiCatalog.Entry {
            PiCatalog.Entry(id: id, name: id, endpoint:"https://local.invalid", levels:[.off], images:false)
        }
        let first = entry("one"), second = entry("two")
        var delayed: CheckedContinuation<[PiCatalog.Entry], Never>?
        var returned = false
        list.load(preferred: "one") {
            defer { returned = true }
            return await withCheckedContinuation { delayed = $0 }
        }
        try await waitFor { delayed != nil }
        XCTAssertEqual(list.phase, .loading)
        list.load(preferred:"two") { [first, second, second] }
        XCTAssertNil(list.selection)
        try await waitFor { list.phase == .ready }
        let old = try XCTUnwrap(delayed)
        old.resume(returning:[first])
        try await waitFor { returned }
        XCTAssertEqual(list.phase, .ready)
        XCTAssertEqual(list.entries.map(\.id), ["one","two"])
        XCTAssertEqual(list.selection?.id, "two")
        list.load(preferred:"two") { [] }
        try await waitFor { list.phase != .loading }
        XCTAssertEqual(list.phase, .empty)
        XCTAssertNil(list.selection)
        list.load(preferred:"two") { throw SetupError("example") }
        try await waitFor { list.phase != .loading }
        XCTAssertEqual(list.phase, .failed("example"))
        XCTAssertNil(list.selection)
        list.load(preferred:"missing") { [first] }
        try await waitFor { list.phase != .loading }
        XCTAssertEqual(list.selection?.id,"one")
        list.reset()
        XCTAssertEqual(list.phase, .waiting)
        XCTAssertNil(list.selection)
    }

    @MainActor
    func testCatalogReservesSpaceDuringInitialLoadingInBothWindowSizes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ChatStore(directory: folder)
        defer { store.shutdown() }
        for compact in [false,true] {
            for welcome in [true, false] {
                let view = ModelSettings(store: store, compact: compact, welcome: welcome, resume: false, finish: { _ in })
                let size = NSHostingView(rootView: view).fittingSize
                XCTAssertEqual(size.width, compact ? 326 : 480, accuracy: 1)
                XCTAssertEqual(size.height, compact ? 356 : 480, accuracy: 1)
            }
        }
    }

    func testProvidersOfferOnlySupportedMethodsAndKeepLegacyKeysSeparate() {
        let both = PiCatalog.Vendor(id: "openai", name: "OpenAI", oauth: true, apiKey: true, signed: false)
        let login = PiCatalog.Vendor(id: "openai-codex", name: "OpenAI Codex", oauth: true, apiKey: false, signed: false)
        let key = PiCatalog.Vendor(id: "deepseek", name: "DeepSeek", oauth: false, apiKey: true, signed: false)
        let signed = PiCatalog.Vendor(id: "anthropic", name: "Anthropic", oauth: true, apiKey: true, signed: true)
        let removed = PiCatalog.Vendor(id: "openrouter", name: "Other", oauth: true, apiKey: true, signed: true)
        let catalog = PiCatalog(providers: [login, both, key, signed, removed])
        let choices = ConnectionProvider.list(catalog, saved: Service.presets + Service.presets + [Service(endpoint: "https://api.openai.com.other.invalid/v1/chat/completions", model: "x")])
        XCTAssertEqual(ConnectionProvider.suggested(choices, current: key.id, imported: login.id, onboarding: true), login.id)
        XCTAssertEqual(ConnectionProvider.suggested(choices, current: key.id, imported: nil, onboarding: true), signed.id)
        XCTAssertEqual(ConnectionProvider.suggested(choices, current: key.id, imported: login.id, onboarding: false), key.id)
        XCTAssertEqual(ConnectionProvider.suggested(choices.filter { $0.id != signed.id }, current: key.id,
                                                    imported: "missing", onboarding: true), login.id)
        XCTAssertEqual(choices.filter { $0.id == "openai" }.count, 1)
        XCTAssertEqual(choices.first { $0.id == "openai" }?.methods, [.oauth, .apiKey, .compatible])
        XCTAssertEqual(choices.first { $0.id == login.id }?.methods, [.oauth])
        XCTAssertEqual(choices.first { $0.id == key.id }?.methods, [.apiKey, .compatible])
        XCTAssertEqual(choices.first { $0.id == signed.id }?.methods, [.oauth, .apiKey])
        XCTAssertEqual(Set(choices.map(\.id)), ["openai", "openai-codex", "deepseek", "anthropic", "google"])
        XCTAssertEqual(choices.first { $0.id == "openai" }?.preferred(for: Service.presets[1]), .compatible)
    }

    @MainActor
    func testReopeningOAuthModelReadsPiSessionWithoutAKey() async throws {
        guard let path = ProcessInfo.processInfo.environment["MOWEN_PI_RUNTIME"] else { throw XCTSkip("Requires embedded Pi") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ChatStore(directory: folder, runtime: URL(fileURLWithPath: path))
        defer { store.shutdown() }
        let catalog = try await store.installer.catalog()
        let vendor = try XCTUnwrap(catalog.providers.first { $0.id == "openai" && $0.oauth })
        let entry = PiCatalog.Entry(id: "test", name: "test", endpoint: "https://example.org", levels: [.off], images: false)
        let service = Service(vendor: vendor, entry: entry, oauth: true)
        XCTAssertTrue(store.configure(service))
        for compact in [false, true] {
            store.setSignedIn(true, provider: vendor.id)
            let view = ModelSettings(store: store, compact: compact, welcome: false, resume: false) { _ in
                XCTFail("Opening a connection should not verify or dismiss it")
            }
            let scheme: ColorScheme = compact ? .dark : .light
            let palette = Palette(scheme, accent: .clay, glass: false)
            let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme)
                .environment(\.inkPalette, palette).foregroundStyle(palette.ink))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            let deadline = ContinuousClock.now + .seconds(6)
            while store.signedIn(service) == true && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(store.signedIn(service), false)
            if let directory = ProcessInfo.processInfo.environment["MOWEN_OAUTH_PREVIEW"] {
                try await Task.sleep(for: .milliseconds(300))
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("oauth-\(compact).png"))
            }
        }
    }
}

extension ModelDirectoryTests {
    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Agent"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func login(in folder: URL, account: String, refresh: String = "sample-refresh", provider: String = "openai") throws {
        let data: [String: Any] = [provider: ["type": "oauth", "accountId": account, "access": "sample-access",
                                               "refresh": refresh, "expires": 4_102_444_800_000] as [String: Any]]
        try JSONSerialization.data(withJSONObject: data).write(to: folder.appendingPathComponent("Agent/auth.json"))
    }

    private func model(_ id: String, oauth: Bool = true) -> Service {
        let vendor = PiCatalog.Vendor(id: "openai", name: "OpenAI", oauth: true, apiKey: true, signed: true)
        let entry = PiCatalog.Entry(id: id, name: id, endpoint: "https://api.openai.com/v1",
                                    levels: [.off, .low, .medium, .high], images: true)
        return Service(vendor: vendor, entry: entry, oauth: oauth)
    }

    @MainActor
    func testLegacyDeepSeekUpgradeKeepsTheExactEndpointAndOriginalKey() throws {
        let vendor = PiCatalog.Vendor(id: "deepseek", name: "DeepSeek", oauth: false, apiKey: true, signed: false)
        let old = Service(endpoint: "https://api.deepseek.com/chat/completions", model: "deepseek-v4-flash")
        let store = ChatStore(directory: try temporaryFolder())
        defer { store.shutdown() }
        let catalog = PiCatalog(providers: [vendor])
        let item = try XCTUnwrap(ConnectionProvider.list(catalog, saved: [old, Service.presets[0]]).first)
        XCTAssertEqual(item.id, "deepseek")
        XCTAssertEqual(item.endpoint, old.endpoint)
        XCTAssertEqual(item.preferred(for: Service.presets[1]), .compatible)
        XCTAssertEqual(item.preferred(for: Service.presets[1], hasKey: true), .apiKey)
        let entry = PiCatalog.Entry(id: "deepseek-flash", name: "Flash", endpoint: "https://api.deepseek.com",
                                    levels: [.off], images: false)
        let native = Service(vendor: vendor, entry: entry, oauth: false)
        XCTAssertEqual(item.preferred(for: native, hasKey: false), .compatible)
        XCTAssertEqual(item.preferred(for: native, hasKey: true), .apiKey)
        let access = VerifiedModels(store.installer, readKey: { $0 == old.endpoint ? "old" : "" })
        try access.record(old, name: vendor.name, verifiedWith: XCTUnwrap(access.fingerprint(old)))
        XCTAssertEqual(access.groups(current: old).first?.services, [old])
        XCTAssertEqual(try access.credential(for: old), "old")
        XCTAssertFalse(access.allows(Service.presets[0]))
        for bad in ["https://api.deepseek.com.example.org/chat/completions", old.endpoint + "?redirect=x",
                    "https://api.deepseek.com@other.invalid/chat/completions"] {
            XCTAssertNil(ModelProviders.legacyID(bad))
        }
    }

    @MainActor
    func testChangedThinkingLevelsDoNotDisconnectExistingChats() throws {
        let store = ChatStore(directory: try temporaryFolder())
        defer { store.shutdown() }
        let original = model("alpha", oauth: false)
        var changed = original
        changed.catalog = Service.Catalog(provider: "openai", oauth: false, levels: [.off, .high])
        let access = VerifiedModels(store.installer, readKey: { _ in "key" })
        try access.record(changed, name: "OpenAI", verifiedWith: XCTUnwrap(access.fingerprint(changed)))
        XCTAssertTrue(access.allows(original))
        XCTAssertEqual(access.groups(current: original).first?.selection(for: original), changed)
        var differentEndpoint = original
        differentEndpoint.endpoint = "https://other.invalid"
        XCTAssertFalse(access.allows(differentEndpoint))
        access.handleDenial("没有模型访问权限。", for: original)
        XCTAssertFalse(access.allows(changed))
    }

    @MainActor
    func testUnknownReceiptAndUnrelatedLoginDoNotHideValidModels() throws {
        let folder = try temporaryFolder()
        let store = ChatStore(directory: folder)
        defer { store.shutdown() }
        let records = folder.appendingPathComponent("verified-models.json")
        let auth = folder.appendingPathComponent("Agent/auth.json")
        let access = VerifiedModels(store.installer, readKey: { _ in "original" })
        let service = Service.presets[0]
        try access.record(service, name: "DeepSeek", verifiedWith: XCTUnwrap(access.fingerprint(service)))
        let old = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: records)) as? [Any])
        let extra = ["future": "format"]
        try JSONSerialization.data(withJSONObject: old + [extra]).write(to: records)
        try login(in: folder, account: "first")
        var data = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: auth)) as? [String: Any])
        data["unrelated"] = ["expires": "unknown"]
        try JSONSerialization.data(withJSONObject: data).write(to: auth)
        let oauth = model("alpha")
        XCTAssertTrue(access.allows(service))
        try access.record(oauth, name: "OpenAI", verifiedWith: XCTUnwrap(access.fingerprint(oauth)))
        XCTAssertTrue(access.allows(service))
        XCTAssertTrue(access.allows(oauth))
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: records)) as? [Any])
        XCTAssertEqual(saved.last as? [String: String], extra)
    }

    @MainActor
    func testFailedReceiptUpdateRestoresOldKeyAndPreservesFile() throws {
        let folder = try temporaryFolder()
        let store = ChatStore(directory: folder)
        defer { store.shutdown() }
        let file = folder.appendingPathComponent("verified-models.json")
        let malformed = Data("{".utf8)
        try malformed.write(to: file)
        let service = Service.presets[0]
        var key = "previous"
        let access = VerifiedModels(store.installer, readKey: { _ in key })
        let binding = try XCTUnwrap(access.fingerprint(service, key: "candidate"))
        XCTAssertThrowsError(try access.record(service, name: "DeepSeek", verifiedWith: binding, newKey: "candidate",
                                               replace: { _, value, _ in key = value })) { error in
            XCTAssertEqual((error as? SetupError)?.key, "无法读取模型验证记录，已保留原文件。")
        }
        XCTAssertEqual(key, "previous")
        XCTAssertEqual(try Data(contentsOf: file), malformed)
        try Data("[]".utf8).write(to: file)
        try access.record(service, name: "DeepSeek", verifiedWith: binding, newKey: "candidate",
                          replace: { _, value, _ in key = value })
        XCTAssertTrue(access.allows(service))
        XCTAssertEqual(key, "candidate")
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains(key))
    }

    @MainActor
    func testOnlyVerifiedModelsSurviveReopeningAndCredentialChanges() throws {
        let folder = try temporaryFolder()
        let store = ChatStore(directory: folder)
        defer { store.shutdown() }
        let service = model("alpha", oauth: false)
        let other = model("beta", oauth: false)
        let custom = Service(endpoint: "https://other.invalid/v1/chat/completions", model: "alpha")
        var keys = [service.account: "temporary-test-key", custom.account: "custom-test-key"]
        let access = VerifiedModels(store.installer, readKey: { keys[$0] ?? "" })
        XCTAssertTrue(store.configure(service))
        XCTAssertTrue(access.groups(current: service).isEmpty)
        XCTAssertEqual(try access.credential(for: service), "")
        let original = try XCTUnwrap(access.fingerprint(service))
        try access.record(service, name: "OpenAI", verifiedWith: original)
        XCTAssertFalse(access.allows(other))
        try access.record(other, name: "OpenAI", verifiedWith: original)
        try access.record(service, name: "OpenAI", verifiedWith: original)
        try access.record(custom, name: "Other", verifiedWith: XCTUnwrap(access.fingerprint(custom)))
        let reopened = VerifiedModels(store.installer, readKey: { keys[$0] ?? "" })
        XCTAssertEqual(reopened.groups(current: custom).map(\.services), [[service, other]])
        XCTAssertFalse(reopened.allows(custom))
        XCTAssertEqual(try reopened.credential(for: custom), "")
        XCTAssertEqual(keys[custom.account], "custom-test-key")
        XCTAssertEqual(try reopened.credential(for: service), keys[service.account])
        access.handleDenial("没有模型访问权限。", for: service)
        XCTAssertFalse(access.allows(service))
        XCTAssertTrue(access.allows(other))
        access.handleDenial("请求过于频繁或额度不足。", for: other)
        XCTAssertTrue(access.allows(other))
        try access.record(service, name: "OpenAI", verifiedWith: original)
        keys[service.account] = "replacement"
        XCTAssertThrowsError(try access.record(other, name: "OpenAI", verifiedWith: original))
        XCTAssertFalse(access.allows(service))
        XCTAssertEqual(access.groups(current: service).map(\.services), [])
        try access.record(other, name: "OpenAI", verifiedWith: XCTUnwrap(access.fingerprint(other)))
        XCTAssertFalse(access.allows(service))
        keys.removeValue(forKey: custom.account)
        XCTAssertEqual(access.groups(current: custom).map(\.services), [[other]])
        access.handleDenial("认证失败，请检查 API 密钥。", for: service)
        XCTAssertTrue(access.groups(current: service).isEmpty)
    }

    @MainActor
    func testOAuthAndKeyShareAProviderButNeverAnAuthorization() throws {
        let folder = try temporaryFolder()
        let store = ChatStore(directory: folder)
        defer { store.shutdown() }
        let oauth = model("alpha"), key = model("alpha", oauth: false)
        let access = VerifiedModels(store.installer, readKey: { _ in "temporary-test-key" })
        try login(in: folder, account: "first-account")
        try access.record(oauth, name: "OpenAI", verifiedWith: XCTUnwrap(access.fingerprint(oauth)))
        XCTAssertFalse(access.allows(key))
        try access.record(key, name: "OpenAI", verifiedWith: XCTUnwrap(access.fingerprint(key)))
        try login(in: folder, account: "first-account", refresh: "rotated")
        XCTAssertEqual(access.groups(current: oauth).map(\.services), [[oauth, key]])
        let group = try XCTUnwrap(access.groups(current: oauth).first)
        XCTAssertNotEqual(group.modelTitle(oauth), group.modelTitle(key))
        XCTAssertEqual(group.selection(for: key), key)
        let text = try String(contentsOf: folder.appendingPathComponent("verified-models.json"), encoding: .utf8)
        for secret in ["first-account", "temporary-test-key", "sample-access", "sample-refresh"] {
            XCTAssertFalse(text.contains(secret))
        }
        try login(in: folder, account: "second-account")
        XCTAssertEqual(try access.credential(for: oauth), "")
        XCTAssertEqual(access.groups(current: oauth).map(\.services), [[key]])
        try access.record(oauth, name: "OpenAI", verifiedWith: XCTUnwrap(access.fingerprint(oauth)))
        try access.forget(account: oauth.account, oauth: true)
        XCTAssertFalse(access.allows(oauth))
        XCTAssertTrue(access.allows(key))
        try access.record(oauth, name: "OpenAI", verifiedWith: XCTUnwrap(access.fingerprint(oauth)))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("Agent/auth.json"))
        XCTAssertFalse(access.allows(oauth))
    }

    @MainActor
    func testModelSelectionIsScopedToTheBrowsedProvider() throws {
        let folder = try temporaryFolder()
        let store = ChatStore(directory: folder)
        defer { store.shutdown() }
        let luna = model("gpt-5.6-luna", oauth: false)
        let sol = model("gpt-5.6-sol", oauth: false)
        let other = Service(endpoint: Service.presets[0].endpoint, model: luna.model)
        let access = VerifiedModels(store.installer, readKey: { _ in "temporary-test-key" })
        for item in [luna, sol, other] {
            try access.record(item, name: item.providerID, verifiedWith: XCTUnwrap(access.fingerprint(item)))
        }
        XCTAssertTrue(store.configure(luna))
        let groups = access.groups(current: luna)
        let openAI = try XCTUnwrap(groups.first { $0.id == luna.providerID })
        let second = try XCTUnwrap(groups.first { $0.id == other.providerID })
        XCTAssertEqual(openAI.services, [luna, sol])
        XCTAssertEqual(second.services, [other])
        XCTAssertNil(second.selection(for: store.library.current.service))
        XCTAssertEqual(openAI.selection(for: store.library.current.service), luna)
        XCTAssertEqual(openAI.modelTitle(luna), luna.displayName)
        XCTAssertTrue(store.configure(sol))
        XCTAssertEqual(openAI.selection(for: store.library.current.service), sol)
        XCTAssertTrue(store.configure(other))
        XCTAssertNil(openAI.selection(for: store.library.current.service))
        XCTAssertEqual(second.selection(for: store.library.current.service), other)
    }

    @MainActor
    func testModelChoiceOpensFromSheetAndRechecksAccessOnSelection() async throws {
        for compact in [false, true] {
            let folder = try temporaryFolder()
            let store = ChatStore(directory: folder)
            defer { store.shutdown() }
            let vendor = PiCatalog.Vendor(id: "openai-codex", name: "OpenAI Codex", oauth: true, apiKey: false, signed: true)
            try login(in: folder, account: "original", provider: vendor.id)
            let access = VerifiedModels(store.installer)
            for id in ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-5.6-luna"] {
                let entry = PiCatalog.Entry(id: id, name: id, endpoint: "https://chatgpt.com/backend-api",
                                            levels: [.minimal, .low, .medium, .high, .xhigh, .max], images: true)
                let service = Service(vendor: vendor, entry: entry, oauth: true)
                try access.record(service, name: vendor.name, verifiedWith: XCTUnwrap(access.fingerprint(service)))
                if id == "gpt-6.3-astra" { XCTAssertTrue(store.configure(service)) }
            }
            store.think(.high)
            store.setFast(true)
            let panel = ModelConfiguration(store: store, compact: compact, more: { _ in XCTFail() },
                                           configure: { XCTAssertTrue(store.configure($0)) })
            let host = NSHostingView(rootView: Color.clear.frame(width: 740, height: 540)
                .inkSheet(isPresented: .constant(true)) { panel })
            let parent = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                  styleMask: .titled, backing: .buffered, defer: false)
            parent.contentView = host
            parent.alphaValue = 0
            parent.orderFront(nil)
            defer { parent.orderOut(nil); parent.contentView = nil }
            try await Task.sleep(for: .milliseconds(450))
            let sheet = try XCTUnwrap(parent.attachedSheet)
            let chat = store.library.selected

            // Send events directly to these test windows without moving the system pointer.
            func click(_ window: NSWindow, fromTop: CGFloat) throws {
                let point: NSPoint
                if window === sheet {
                    let bounds = try XCTUnwrap(window.contentView).bounds
                    point = NSPoint(x: bounds.midX, y: bounds.height - fromTop)
                } else {
                    point = try menuRowPoint(in: window, width: compact ? 268 : 368, fromTop: fromTop)
                }
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = NSEvent.mouseEvent(with: type, location: point,
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
                    window.sendEvent(try XCTUnwrap(event))
                }
            }
            func openChoices() async throws -> NSWindow {
                let existing = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
                try click(sheet, fromTop: compact ? 104 : 128)
                let deadline = ContinuousClock.now + .seconds(2)
                repeat {
                    try await Task.sleep(for: .milliseconds(50))
                    if let overlay = NSApp.windows.first(where: {
                        $0.isVisible && !existing.contains(ObjectIdentifier($0)) && $0.frame.width >= 260
                    }) {
                        try await Task.sleep(for: .milliseconds(220))
                        return overlay
                    }
                } while ContinuousClock.now < deadline
                throw SetupError("未弹出模型列表。")
            }
            let first = try await openChoices()
            XCTAssertEqual(store.library.current.service.model, "gpt-6.3-astra")
            let rowHeight: CGFloat = compact ? 29 : 32
            try click(first, fromTop: rowHeight / 2)
            try await Task.sleep(for: .milliseconds(350))
            XCTAssertEqual(store.library.current.service.model, "gpt-5.6-luna")
            XCTAssertEqual(store.library.current.thinking, .high)
            XCTAssertFalse(store.library.current.fast)
            XCTAssertTrue(parent.attachedSheet === sheet)
            let second = try await openChoices()
            try login(in: folder, account: "changed", provider: vendor.id)
            try click(second, fromTop: rowHeight * 1.5)
            try await Task.sleep(for: .milliseconds(350))
            XCTAssertEqual(store.library.current.service.model, "gpt-5.6-luna")
            XCTAssertEqual(store.library.selected, chat)
        }
    }

    @MainActor
    func testConfigurationFitsVerifiedAndEmptyStates() async throws {
        let folder = try temporaryFolder()
        let store = ChatStore(directory: folder)
        defer { store.shutdown() }
        let service = model("gpt-5.6-luna")
        XCTAssertTrue(store.configure(service))
        try login(in: folder, account: "test-account")
        let access = VerifiedModels(store.installer)
        for populated in [false, true] {
            if populated {
                for item in [service, model("gpt-5.6-sol"), model("extended-model-name-with-a-very-long-identifier-2026")] {
                    try access.record(item, name: "OpenAI", verifiedWith: XCTUnwrap(access.fingerprint(item)))
                }
            }
            for compact in [false, true] {
                let scheme: ColorScheme = compact ? .dark : .light
                let palette = Palette(scheme, accent: .clay, glass: false)
                let panel = ModelConfiguration(store: store, compact: compact, more: { _ in }, configure: { _ in XCTFail() })
                    .environment(\.colorScheme, scheme).environment(\.inkPalette, palette).foregroundStyle(palette.ink)
                let host = NSHostingView(rootView: panel)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = host
                defer { window.contentView = nil }
                try await Task.sleep(for: .milliseconds(120))
                window.setContentSize(host.fittingSize)
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.fittingSize.width, compact ? 326 : 454, accuracy: 1)
                XCTAssertLessThanOrEqual(host.fittingSize.height, compact ? 418 : 570)
                XCTAssertGreaterThan(host.fittingSize.height, populated ? 264 : 124)
                if let path = ProcessInfo.processInfo.environment["MOWEN_OAUTH_PREVIEW"] {
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("models-\(populated)-\(compact).png"))
                }
            }
        }
    }
}

extension ModelDirectoryTests {
    @MainActor
    func testFirstKeySaveCanRetryWithoutBillingVerificationAgain() async throws {
        let store = ChatStore(directory: try temporaryFolder())
        defer { store.shutdown() }
        let directory = ModelDirectory()
        let service = model("alpha", oauth: false)
        var key = ""
        let access = VerifiedModels(store.installer, readKey: { _ in key })
        let binding = try XCTUnwrap(access.fingerprint(service, key: "candidate"))
        let attempt = ModelDirectory.PendingSave(service: service, chat: UUID(), fingerprint: binding)
        var requests = 0, saves = 0
        func connect() async throws {
            try await directory.verifyAndSave(attempt, hasNewKey: true) {
                requests += 1
            } save: {
                try access.record(service, name: "OpenAI", verifiedWith: binding, newKey: "candidate") { _, value, replacing in
                    XCTAssertFalse(replacing)
                    saves += 1
                    if saves == 1 { throw Keychain.failure(errSecNoDefaultKeychain, operation: .save) }
                    key = value
                }
            }
        }
        do { try await connect(); XCTFail("Expected a failed insert") }
        catch { XCTAssertTrue(error.localizedDescription.contains(String(errSecNoDefaultKeychain))) }
        XCTAssertFalse(access.allows(service))
        XCTAssertEqual(directory.pendingSave, attempt)
        try await connect()
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(saves, 2)
        XCTAssertNil(directory.pendingSave)
        XCTAssertTrue(access.allows(service))
        let replacement = try XCTUnwrap(access.fingerprint(service, key: "replacement"))
        try access.record(service, name: "OpenAI", verifiedWith: replacement, newKey: "replacement") { _, value, replacing in
            XCTAssertTrue(replacing)
            key = value
        }
        XCTAssertEqual(try access.credential(for: service), "replacement")
    }

    @MainActor
    func testSaveRetryIsBoundToSelectionChatAndKey() async throws {
        let directory = ModelDirectory()
        let service = model("alpha", oauth: false)
        let attempt = ModelDirectory.PendingSave(service: service, chat: UUID(), fingerprint: Data([1]))
        func failSave() async {
            do {
                try await directory.verifyAndSave(attempt, hasNewKey: true) {} save: { throw SetupError("test") }
                XCTFail("Expected failure")
            } catch { XCTAssertEqual(directory.pendingSave, attempt) }
        }
        for other in [ModelDirectory.PendingSave(service: service, chat: UUID(), fingerprint: Data([1])),
                      ModelDirectory.PendingSave(service: service, chat: attempt.chat, fingerprint: Data([2]))] {
            await failSave()
            do {
                try await directory.verifyAndSave(other, hasNewKey: true) { XCTFail() } save: { XCTFail() }
                XCTFail("Expected a stale selection")
            } catch { XCTAssertNil(directory.pendingSave) }
        }
        await failSave()
        directory.selected = "beta"
        XCTAssertNil(directory.pendingSave)
        await failSave()
        directory.reset()
        XCTAssertNil(directory.pendingSave)
    }

    func testKeychainErrorsIncludeStatusWithoutAssumingTheKeychainIsLocked() {
        for status in [errSecAuthFailed, errSecUserCanceled, errSecDuplicateItem, errSecNoDefaultKeychain,
                       errSecInteractionNotAllowed, errSecMissingEntitlement, errSecReadOnly, OSStatus(-10001)] {
            let message = Keychain.failure(status, operation: .save).localizedDescription
            XCTAssertTrue(message.contains(String(status)))
            XCTAssertFalse(message.contains("%@"))
            if status != errSecInteractionNotAllowed {
                XCTAssertFalse(message.localizedCaseInsensitiveContains("unlock"))
                XCTAssertFalse(message.contains("解锁"))
            }
        }
    }
}
