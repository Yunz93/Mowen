// SPDX-License-Identifier: MPL-2.0
import CryptoKit
import Foundation

package struct GitOrigin: Equatable, Sendable {
    package let address: String
    package let pushAddresses: [String]
    package let separatePush: Bool
    package let multiple: Bool
    package let redacted: Bool
    // Detect edits to hidden credentials without keeping the original URL in the UI.
    private let stamp: SHA256.Digest

    init(config: String, push: String) {
        let records = config.split(separator: "\0")
        let urls = records.compactMap { record -> String? in
            let prefix = "remote.origin.url\n"
            return record.hasPrefix(prefix) ? String(record.dropFirst(prefix.count)) : nil
        }
        let raw = urls.first ?? ""
        address = Self.display(raw)
        redacted = address != raw
        multiple = urls.count > 1
        separatePush = records.contains { $0.hasPrefix("remote.origin.pushurl\n") }
        pushAddresses = push.split(separator: "\n").map { Self.display(String($0)) }
        stamp = SHA256.hash(data: Data((config + "\0" + push).utf8))
    }

    private static func display(_ value: String) -> String {
        guard value.contains("://") else { return value }
        guard var url = URLComponents(string: value) else { return tr("地址已隐藏") }
        if url.scheme?.lowercased() != "ssh" { url.user = nil }
        url.password = nil
        url.query = nil
        url.fragment = nil
        return url.string ?? tr("地址已隐藏")
    }

    package static func validate(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = SetupError("请输入有效的 HTTPS、SSH 或本地仓库地址。")
        guard !value.isEmpty, value.utf8.count <= 4096, value.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw invalid
        }
        if value.hasPrefix("/"), value.count > 1 { return value }
        guard value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { throw invalid }
        if value.contains("://") {
            guard let url = URLComponents(string: value), let scheme = url.scheme?.lowercased(),
                  ["https", "http", "ssh", "git"].contains(scheme),
                  let host = url.host, !host.isEmpty, !host.hasPrefix("-"),
                  url.path.count > 1, url.port.map({ (1...65535).contains($0) }) ?? true else { throw invalid }
            guard url.password == nil, url.user == nil || scheme == "ssh",
                  url.query == nil, url.fragment == nil else {
                throw SetupError("请移除地址中的登录凭据、查询参数或片段。")
            }
        } else {
            // Git's scp-like shorthand. Never accept remote-helper syntax such as ext::.
            guard !value.contains("::"),
                  value.range(of: #"^(?:[A-Za-z0-9_][A-Za-z0-9._-]*@)?[A-Za-z0-9_][A-Za-z0-9._-]*:[^@?#]+$"#,
                              options: .regularExpression) != nil else { throw invalid }
        }
        return value
    }
}
