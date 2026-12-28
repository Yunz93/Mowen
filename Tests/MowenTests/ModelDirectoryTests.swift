// SPDX-License-Identifier: MPL-2.0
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

    private func login(in folder: URL, account: String, refresh: String = "sample-refresh") throws {
        let data: [String: Any] = ["openai": ["type": "oauth", "accountId": account, "access": "sample-access",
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
