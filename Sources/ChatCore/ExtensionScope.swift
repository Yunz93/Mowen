// SPDX-License-Identifier: MPL-2.0
import Foundation

package struct ExtensionScope: Equatable {
    package var enabled: Bool
    // nil means all conversations. An empty list must never mean global access.
    package var projects: Set<UUID>?

    package init(enabled: Bool, projects: Set<UUID>? = nil) {
        self.enabled = enabled
        self.projects = projects
    }

    package func allows(_ project: UUID?) -> Bool {
        guard enabled else { return false }
        guard let projects else { return true }
        return project.map(projects.contains) ?? false
    }
}

package struct MCPPermissions {
    let servers: [String: [String: Any]]
    let restrictions: [String: Set<UUID>]

    package init(_ text: String) throws {
        guard let json = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let entries = json["mcpServers"] as? [String: [String: Any]] else {
            throw SetupError("无法读取 MCP 服务。")
        }
        servers = entries
        if let raw = json["mowenProjects"] {
            restrictions = try JSONDecoder().decode([String: Set<UUID>].self, from: Self.canonical(raw))
        } else { restrictions = [:] }
    }

    static func canonical(_ value: Any) throws -> Data {
        guard JSONSerialization.isValidJSONObject(value) else { throw SetupError("无法读取 MCP 服务。") }
        return try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    package var names: [String] { servers.keys.sorted() }

    package func scope(for name: String) -> ExtensionScope {
        ExtensionScope(enabled: servers[name] != nil && servers[name]?["enabled"] as? Bool != false,
                       projects: restrictions[name])
    }
}

extension PiRuntime {
    package func setMCPScope(_ scope: ExtensionScope, for name: String, expected: String) throws {
        let text = try mcpText()
        guard text.utf8.elementsEqual(expected.utf8), try MCPPermissions(text).servers[name] != nil else {
            throw SetupError("MCP 配置已在外部更改，未覆盖原文件。")
        }
        try writeMCP(text, authorization: (name, scope))
    }
}
