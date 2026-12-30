// SPDX-License-Identifier: MPL-2.0
import XCTest
import SwiftUI
@testable import Mowen
@testable import ChatCore

@MainActor
final class KeyStorageTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func save(_ value: String, service: Service, store: ChatStore, storage: KeyStorage) throws {
        let access = VerifiedModels(store, storage: storage)
        try access.record(service, name: "Test", verifiedWith: XCTUnwrap(access.fingerprint(service, key: value)), newKey: value)
    }

    func testEncryptedRestartAndSessionOverlay() async throws {
        let root = try folder()
        let store = ChatStore(directory: root)
        let service = Service.presets[0]
        let password = UUID().uuidString
        let permanent = UUID().uuidString
        let temporary = UUID().uuidString
        let file = root.appendingPathComponent("api-keys.enc")
        let receipts = root.appendingPathComponent("verified-models.json")
        XCTAssertEqual(store.vault.storage(for: service.account), .keychain)
        try await store.vault.unlock(password)
        try save(permanent, service: service, store: store, storage: .encrypted)
        let disk = try Data(contentsOf: file)
        let original = try Data(contentsOf: receipts)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertNil(disk.range(of: Data(permanent.utf8)))
        XCTAssertNil(disk.range(of: Data(password.utf8)))
        XCTAssertEqual(try VerifiedModels(store).credential(for: service), permanent)
        try save(temporary, service: service, store: store, storage: .session)
        XCTAssertEqual(try VerifiedModels(store).credential(for: service), temporary)
        XCTAssertEqual(VerifiedModels(store).groups(current: service).first?.services, [service])
        XCTAssertEqual(try Data(contentsOf: receipts), original)
        XCTAssertEqual(try Data(contentsOf: file), disk)
        store.shutdown()
        XCTAssertTrue(store.vault.session.isEmpty)
        XCTAssertTrue(store.vault.sessionReceipts.isEmpty)
        let reopened = ChatStore(directory: root)
        defer { reopened.shutdown() }
        XCTAssertEqual(reopened.vault.storage(for: service.account), .encrypted)
        XCTAssertTrue(reopened.vault.hasLockedKeys)
        XCTAssertFalse(VerifiedModels(reopened).allows(service))
        do { try await reopened.vault.unlock("incorrect"); XCTFail("Wrong password accepted") }
        catch { XCTAssertFalse(reopened.vault.unlocked) }
        XCTAssertEqual(try Data(contentsOf: file), disk)
        try await reopened.vault.unlock(password)
        XCTAssertFalse(reopened.vault.hasLockedKeys)
        XCTAssertEqual(try VerifiedModels(reopened).credential(for: service), permanent)
        try reopened.vault.replace(service.account, with: "", in: .encrypted, replacing: true)
        try VerifiedModels(reopened, storage: .encrypted).forget(account: service.account, oauth: false)
        XCTAssertFalse(reopened.vault.contains(service.account))
        XCTAssertFalse(VerifiedModels(reopened).allows(service))
    }

    func testMissingDefaultKeychainIsDetectedBeforeAddingCredentials() async throws {
        let home = try folder()
        let environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path]
        XCTAssertThrowsError(try Keychain.requireDefault(environment: environment)) { error in
            XCTAssertEqual((error as? SetupError)?.keychainStatus, errSecNoDefaultKeychain)
            XCTAssertFalse(error.localizedDescription.contains(home.path))
        }
    }

    func testRejectedKeychainCanSaveTemporaryWithoutSecondVerification() async throws {
        let root = try folder()
        let store = ChatStore(directory: root)
        defer { store.shutdown() }
        let service = Service.presets[0]
        let temporary = UUID().uuidString
        let directory = ModelDirectory()
        let binding = try XCTUnwrap(VerifiedModels(store).fingerprint(service, key: temporary))
        let candidate = ModelDirectory.PendingSave(service: service, chat: UUID(), fingerprint: binding)
        var requests = 0
        do {
            try await directory.verifyAndSave(candidate, hasNewKey: true) { requests += 1 } save: {
                throw Keychain.failure(errSecInteractionNotAllowed, operation: .save)
            }
            XCTFail("Expected keychain failure")
        } catch { XCTAssertEqual((error as? SetupError)?.keychainStatus, errSecInteractionNotAllowed) }
        try await directory.verifyAndSave(candidate, hasNewKey: true) { requests += 1 } save: {
            try save(temporary, service: service, store: store, storage: .session)
        }
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(try VerifiedModels(store).credential(for: service), temporary)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("verified-models.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("api-keys.enc").path))
        try VerifiedModels(store).forget(account: service.account, oauth: false)
        XCTAssertFalse(VerifiedModels(store).allows(service))
    }

    func testCorruptVaultAndExternalChangesFailClosed() async throws {
        let root = try folder()
        let vault = APIKeyVault(directory: root)
        let password = UUID().uuidString
        try await vault.unlock(password)
        try vault.write("first", account: "pi:one")
        try vault.write("second", account: "pi:two")
        let file = root.appendingPathComponent("api-keys.enc")
        let saved = try Data(contentsOf: file)
        let corrupted = Data(String(decoding: saved, as: UTF8.self).replacingOccurrences(of: "pi:one", with: "pi:new").utf8)
        try corrupted.write(to: file)
        XCTAssertThrowsError(try vault.write("replacement", account: "pi:two"))
        let locked = APIKeyVault(directory: root)
        do { try await locked.unlock(password); XCTFail("Tampered index accepted") }
        catch { XCTAssertFalse(locked.unlocked) }
        XCTAssertEqual(try Data(contentsOf: file), corrupted)
    }

    func testEncryptedAndTemporaryImports() async throws {
        let root = try folder()
        let source = LocalPi(root: try folder())
        let store = ChatStore(directory: root)
        defer { store.shutdown() }
        let token = UUID().uuidString.lowercased()
        let login = ["deepseek": ["type":"api_key", "key":token]]
        try JSONEncoder().encode(login).write(to: source.root.appendingPathComponent("auth.json"))
        let item = try XCTUnwrap(source.scan().items.first)
        let catalog = PiCatalog(providers: [.init(id:"deepseek", name:"DeepSeek", oauth:false, apiKey:true, signed:false)])
        try await store.vault.unlock(UUID().uuidString)
        for destination in [KeyStorage.encrypted, .session] {
            let importer = LocalPiSync(source, store: store, storage: destination)
            let changed = try await importer.apply(item, catalog: catalog)
            XCTAssertTrue(changed)
            XCTAssertEqual(store.vault.storage(for: "pi:deepseek"), destination)
            XCTAssertEqual(try store.vault.token("pi:deepseek"), token)
            XCTAssertTrue(VerifiedModels(store).groups(current: store.library.current.service).isEmpty)
        }
    }
}
