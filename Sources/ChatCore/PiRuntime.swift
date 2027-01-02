// SPDX-License-Identifier: MPL-2.0
import Foundation

package struct PiCatalog: Decodable {
    package struct Entry: Decodable, Identifiable {
        package let id, name, endpoint: String
        package let levels: [Thinking]
        package let images: Bool
    }
    package struct Vendor: Decodable, Identifiable {
        package let id, name: String
        package let oauth, apiKey, signed: Bool
    }
    package let providers: [Vendor]
}

package struct PiRuntime {
    package static let version = "1.11.0"
    package static let api = 1
    package let activeVersion: String
    package var isBundled: Bool { activeVersion == Self.version }
    var moziSkill: MoziSkill? = .bundled
    package let parent: URL
    let destination: URL
    package var agent: URL { parent.appendingPathComponent("Agent") }
    package var ready: Bool {
        FileManager.default.isExecutableFile(atPath: destination.appendingPathComponent("bin/node").path)
            && installedVersion == activeVersion
    }
    package var installedVersion: String? {
        try? PackageInfo.load(destination.appendingPathComponent("node_modules/@earendil-works/pi-coding-agent")).version
    }

    init(parent: URL, runtime: URL? = nil) {
        self.parent = parent
        if runtime == nil, let selected = UpdateInstaller.activeEngine(in: parent) {
            destination = selected.url
            activeVersion = selected.version.value
        } else {
            destination = runtime ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Pi")
            activeVersion = Self.version
        }
    }

    init(probe: URL, runtime: URL, version: ReleaseVersion) {
        parent = probe
        destination = runtime
        activeVersion = version.value
    }

    package func process(_ operation: String, _ value: String = "", directory: URL? = nil, oauth: Bool = false) throws -> Process {
        guard ready else { throw SetupError("内置 Pi 不完整，请重新安装墨问。") }
        let dir = directory ?? agent
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let p = Process()
        p.executableURL = destination.appendingPathComponent("bin/node")
        p.arguments = [destination.appendingPathComponent("pi-admin.mjs").path, operation, value]
        p.currentDirectoryURL = dir
        p.environment = ["HOME": dir.path, "PATH": destination.appendingPathComponent("bin").path + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "PI_CODING_AGENT_DIR": dir.path, "PI_SKIP_VERSION_CHECK": "1", "CI": "1",
            "npm_config_ignore_scripts": "true", "npm_config_userconfig": "/dev/null",
            "npm_config_cache": parent.appendingPathComponent("NpmCache").path,
            "GIT_TERMINAL_PROMPT": "0", "GIT_ALLOW_PROTOCOL": "https"]
        if ["openai-codex", "openai"].contains(value), operation == "login" || (operation == "available" && oauth) {
            if operation == "login" { p.environment?["MOWEN_LOGIN_LANGUAGE"] = LanguageSettings.shared.resolved.rawValue }
            p.environment?["NODE_USE_SYSTEM_CA"] = "1"
            if let proxy = OpenAINetwork.routes()[OpenAINetwork.auth] {
                p.environment?["NODE_USE_ENV_PROXY"] = "1"
                p.environment?["HTTPS_PROXY"] = proxy
                p.environment?["NO_PROXY"] = "localhost,127.0.0.1,::1"
            }
        }
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        return p
    }

    func run(_ operation: String, _ value: String = "", directory: URL? = nil, input: Data? = nil, oauth: Bool = false) async throws -> Data {
        let p = try process(operation, value, directory: directory, oauth: oauth)
        let pipe = Pipe()
        p.standardOutput = pipe
        if let input {
            // Bound the write to fit an empty pipe. Never put keys in argv or the environment.
            guard input.count <= 8192 else { throw SetupError("接口或密钥过长。") }
            let stdin = Pipe()
            try stdin.fileHandleForWriting.write(contentsOf: input)
            try stdin.fileHandleForWriting.close()
            p.standardInput = stdin
        }
        try Task.checkCancellation()
        try p.run()
        let reader = Task.detached { pipe.fileHandleForReading.readDataToEndOfFile() }
        let deadline = ContinuousClock.now + .seconds(operation == "install" ? 240 : 30)
        do {
            while p.isRunning {
                if ContinuousClock.now >= deadline { throw SetupError("Pi 操作超时。") }
                try await Task.sleep(for: .milliseconds(80))
            }
            try Task.checkCancellation()
        } catch {
            if p.isRunning { p.terminate() }
            throw error
        }
        guard p.terminationStatus == 0 else { throw SetupError("Pi 操作失败，请检查配置或来源。") }
        return await reader.value
    }

    package func catalog() async throws -> PiCatalog {
        let catalog = try JSONDecoder().decode(PiCatalog.self, from: await run("catalog"))
        return PiCatalog(providers: catalog.providers.filter { ModelProviders.supports($0.id) })
    }

    package func availableModels(provider: String, oauth: Bool, key: String, endpoint: String? = nil) async throws -> [PiCatalog.Entry] {
        guard endpoint.map({ ModelProviders.legacyID($0) != nil }) ?? ModelProviders.supports(provider) else {
            throw SetupError("此服务商已停用，请切换模型后继续。")
        }
        struct Input: Encodable { let key: String; let oauth: Bool; let endpoint: String? }
        struct Result: Decodable { let error: String?; let models: [PiCatalog.Entry]? }
        let input = try JSONEncoder().encode(Input(key: oauth ? "" : key, oauth: oauth, endpoint: endpoint))
        let data = try await run("available", provider, input: input, oauth: oauth)
        let result = try JSONDecoder().decode(Result.self, from: data)
        if result.error == "credentials" {
            throw SetupError(oauth ? "请重新登录 Pi 模型服务。" : "认证失败，请检查 API 密钥。")
        }
        if result.error == "forbidden" { throw SetupError("无权读取模型目录，请检查密钥权限。") }
        guard let models = result.models else { throw SetupError("无法加载模型，请检查网络及服务商的模型列表接口。") }
        return models
    }

    package func logout(_ id: String) async throws {
        _ = try await run("logout", id)
    }

    package var mcpFile: URL { agent.appendingPathComponent("mcp.json") }
    package func mcpText() throws -> String {
        if !FileManager.default.fileExists(atPath: mcpFile.path) { return "{\n  \"mcpServers\": {}\n}" }
        return try String(contentsOf: mcpFile, encoding: .utf8)
    }

    package func saveMCP(_ text: String) throws {
        try writeMCP(text, authorization: nil)
    }

    func writeMCP(_ text: String, authorization: (String, ExtensionScope)?) throws {
        let previous = try mcpText()
        // A repaired file has no trustworthy grants. Reauthorize each service explicitly.
        let existing = try (try? MCPPermissions(previous)) ?? MCPPermissions(#"{"mcpServers":{}}"#)
        var restrictions = existing.restrictions
        guard var config = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              var servers = config["mcpServers"] as? [String: [String: Any]] else {
            throw SetupError("请检查 JSON 格式，使用英文直引号，并提供 mcpServers 对象。")
        }
        for (name, var server) in servers {
            let command = (server["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let url = (server["url"] as? String).flatMap(URL.init(string:))
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (server["command"] == nil) != (server["url"] == nil),
                  command != nil || url != nil,
                  command?.isEmpty != true, url == nil || (url?.scheme == "https" && url?.host != nil),
                  server["args"] == nil || server["args"] is [String] else {
                throw SetupError("请检查服务名称、命令、参数或 HTTPS 地址。")
            }
            // Mowen exposes direct tools only, keeping calls in the approval pipeline.
            server["exposure"] = "direct"
            if let (target, scope) = authorization, target == name {
                restrictions[name] = scope.projects
                server["enabled"] = scope.enabled
            } else {
                // JSON edits must never implicitly authorize a new or replaced command.
                var definition = server
                definition.removeValue(forKey: "enabled")
                var old = existing.servers[name]
                old?.removeValue(forKey: "enabled")
                if old?["exposure"] == nil { old?["exposure"] = "direct" }
                let same = try old.map { try MCPPermissions.canonical($0) } == MCPPermissions.canonical(definition)
                if !same || existing.servers[name]?["enabled"] as? Bool == false { server["enabled"] = false }
                if !same { restrictions[name] = nil }
            }
            servers[name] = server
        }
        restrictions = restrictions.filter { servers[$0.key] != nil }
        config["mowenProjects"] = restrictions.isEmpty ? nil : restrictions.mapValues { $0.map(\.uuidString).sorted() }
        config["mcpServers"] = servers
        try FileManager.default.createDirectory(at: agent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
            .write(to: mcpFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mcpFile.path)
    }
}
