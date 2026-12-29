// SPDX-License-Identifier: MPL-2.0
import CommonCrypto
import CryptoKit
import Foundation

// One instance per application profile. Pi tools never receive the master password.
@MainActor
package final class APIKeyVault {
    private struct Envelope: Codable, Equatable {
        let version: Int
        let salt: Data
        let accounts: [String]
        let ciphertext: Data
    }

    private let file: URL
    private var envelope: Envelope?
    private var invalid = false
    private var key: SymmetricKey?
    private var salt: Data?
    package var session: [String: String] = [:]
    package var sessionReceipts: [String: Data] = [:]
    package var unlocked: Bool { key != nil }
    package var exists: Bool { invalid || envelope != nil }
    package var hasLockedKeys: Bool {
        !unlocked && envelope?.accounts.contains(where: { session[$0] == nil }) == true
    }
    package func contains(_ account: String) -> Bool { envelope?.accounts.contains(account) == true }

    package init(directory: URL) {
        file = directory.appendingPathComponent("api-keys.enc")
        do { envelope = try load() } catch { invalid = true }
    }

    private func load() throws -> Envelope? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let bytes = try WorkspaceFiles.data(file, root: file.deletingLastPathComponent(), limit: 1 << 20)
        let record = try JSONDecoder().decode(Envelope.self, from: bytes)
        guard record.version == 1, record.salt.count == 16 else { throw CocoaError(.fileReadCorruptFile) }
        return record
    }

    private nonisolated static func derive(_ password: String, salt: Data) throws -> SymmetricKey {
        var result = Data(count: 32)
        let status = result.withUnsafeMutableBytes { output in
            salt.withUnsafeBytes { bytes in
                password.withCString { text in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), text, password.utf8.count,
                        bytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                        output.bindMemory(to: UInt8.self).baseAddress, 32)
                }
            }
        }
        guard status == kCCSuccess else { throw SetupError("无法创建加密密钥。") }
        return SymmetricKey(data: result)
    }

    private func contents(_ record: Envelope, key: SymmetricKey) throws -> [String: String] {
        let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: record.ciphertext), using: key)
        let values = try JSONDecoder().decode([String: String].self, from: bytes)
        guard values.keys.sorted() == record.accounts else { throw CocoaError(.fileReadCorruptFile) }
        return values
    }

    package func unlock(_ password: String) async throws {
        guard !invalid else { throw SetupError("加密文件无法读取，已保留原文件。") }
        guard exists || password.count >= 8 else { throw SetupError("主密码至少需要 8 个字符。") }
        let snapshot = envelope
        let salt = snapshot?.salt ?? SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let candidate = try await Task.detached(priority: .userInitiated) {
            try Self.derive(password, salt: salt)
        }.value
        try Task.checkCancellation()
        guard snapshot == envelope else { throw SetupError("加密文件已变化，请重新打开墨问。") }
        if let snapshot {
            do { _ = try contents(snapshot, key: candidate) }
            catch { throw SetupError("主密码不正确或加密文件已损坏。") }
        }
        key = candidate
        self.salt = salt
    }

    // Use a separate system keychain item for each vault generation. The salt
    // identifies the file, but possession of the file alone cannot unlock it.
    package var unlockAccount: String? {
        (envelope?.salt ?? salt).map { "vault.v1." + $0.base64EncodedString() }
    }

    package func rememberUnlock(using save: (String, Data) throws -> Void) throws {
        guard let key, let account = unlockAccount else { throw SetupError("请先解锁本地密钥。") }
        try key.withUnsafeBytes { try save(account, Data($0)) }
    }

    package func restoreUnlock(using loadKey: (String) -> Data?) {
        guard !unlocked, let envelope, let account = unlockAccount,
              let data = loadKey(account), data.count == 32 else { return }
        let candidate = SymmetricKey(data: data)
        guard (try? contents(envelope, key: candidate)) != nil else { return }
        key = candidate
        salt = envelope.salt
    }

    package func clear() {
        key = nil
        salt = nil
        session.removeAll()
        sessionReceipts.removeAll()
    }

    package func read(_ account: String) throws -> String {
        guard let key else { throw SetupError("请先解锁本地密钥。") }
        guard let envelope else { return "" }
        return try contents(envelope, key: key)[account] ?? ""
    }

    package func write(_ value: String?, account: String) throws {
        guard let key, let salt else { throw SetupError("请先解锁本地密钥。") }
        do {
            guard try load() == envelope else { throw SetupError("加密文件已变化，请重新打开墨问。") }
            var values = try envelope.map { try contents($0, key: key) } ?? [:]
            values[account] = value
            let box = try AES.GCM.seal(JSONEncoder().encode(values), using: key)
            guard let ciphertext = box.combined else { throw CocoaError(.fileWriteUnknown) }
            let next = Envelope(version: 1, salt: salt, accounts: values.keys.sorted(), ciphertext: ciphertext)
            let data = try JSONEncoder().encode(next)
            let temp = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            try data.write(to: temp, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: temp) }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
            guard rename(temp.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            envelope = next
        } catch let error as SetupError { throw error }
        catch { throw SetupError("无法保存本地密钥，请检查目录权限和磁盘空间。") }
    }
}
