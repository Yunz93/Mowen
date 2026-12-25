import Foundation

/// User-local, opt-in CLI installation. No login shell, global npm or user startup files.
package struct PiInstaller {
    package static let version = "1.6.0"
    let parent: URL
    let home: URL
    let systemPaths: [String]

    package init() {
        home = FileManager.default.homeDirectoryForCurrentUser
        systemPaths = ["/opt/homebrew/bin", "/usr/local/bin"] +
            (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        parent = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MowenChat")
    }

    init(parent: URL, home: URL) { self.parent = parent; self.home = home; systemPaths = [] }
    var destination: URL { parent.appendingPathComponent("Pi") }

    package func isManaged(_ url: URL) -> Bool {
        url.standardizedFileURL == destination.appendingPathComponent("pi").standardizedFileURL &&
            (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
    }

    package func detect() -> URL? {
        let paths = [destination.path, ".pi/agent/bin", ".local/bin", "bin", ".npm-global/bin"] + systemPaths
        for dir in paths {
            let url = (dir.hasPrefix("/") ? URL(fileURLWithPath: dir) : home.appendingPathComponent(dir))
                .appendingPathComponent("pi")
            if FileManager.default.isExecutableFile(atPath: url.path),
               (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { return url }
        }
        return nil
    }

    static var node: (archive: String, checksum: String) {
        #if arch(arm64)
        return ("node-v24.24.0-darwin-arm64.tar.gz", "a729e07b7a04780eaf657544ab0a6d6c25a64a06f835cbc4caf50d9fe4126e14")
        #else
        return ("node-v24.24.0-darwin-x64.tar.gz", "584e8ea7a28ae61bd74d550c23883026b6febf7c0def35588a0ff62128875272")
        #endif
    }

    static var manifests: URL? {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        return bundle.resourceURL?.appendingPathComponent("Pi")
    }

    typealias Execute = (_ tool: String, _ args: [String], _ cwd: URL, _ timeout: Int) async throws -> String

    // Only shasum and --version produce captured output. Never show child process logs.
    static func run(tool: String, args: [String], cwd: URL, timeout: Int) async throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.currentDirectoryURL = cwd
        p.environment = ["HOME": cwd.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "CI": "1",
                         "npm_config_cache": cwd.appendingPathComponent("cache").path,
                         "npm_config_userconfig": "/dev/null", "PI_SKIP_VERSION_CHECK": "1"]
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        if args.contains("--version") || tool == "/usr/bin/shasum" {
            p.standardOutput = pipe
        } else { p.standardOutput = FileHandle.nullDevice }
        try Task.checkCancellation()
        try p.run()
        let deadline = ContinuousClock.now + .seconds(timeout)
        do {
            while p.isRunning {
                guard ContinuousClock.now < deadline else { throw SetupError("安装超时，请检查网络并重试。") }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            if p.isRunning { p.terminate() }
            if p.isRunning { await Task.detached { try? await Task.sleep(for: .milliseconds(500)) }.value }
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            p.waitUntilExit()
            throw error
        }
        guard p.terminationStatus == 0 else { throw CocoaError(.executableRuntimeMismatch) }
        pipe.fileHandleForWriting.closeFile()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    package func install(progress: @escaping @MainActor (String) -> Void) async throws -> URL {
        try await install(using: Self.run, progress: progress)
    }

    func install(using execute: Execute, progress: @MainActor (String) -> Void) async throws -> URL {
        let fm = FileManager.default
        if detect() != nil { throw SetupError("检测到已有 Pi，请重新检测。") }
        guard !fm.fileExists(atPath: destination.path) else {
            throw SetupError("Pi 安装目录已存在但缺少启动文件，已保留原目录。请检查 MowenChat/Pi。")
        }
        guard let manifests = Self.manifests else { throw SetupError("缺少 Pi 安装资源，请重新安装墨问。") }
        let stage = parent.appendingPathComponent(".pi-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let root = stage.appendingPathComponent("runtime")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        for name in ["package.json", "package-lock.json", "PI-LICENSE"] {
            try fm.copyItem(at: manifests.appendingPathComponent(name), to: root.appendingPathComponent(name))
        }
        let source = "https://nodejs.org/dist/v24.24.0/" + Self.node.archive
        let node = root.appendingPathComponent("bin/node").path
        var step = "下载 Node.js"
        do {
            await progress(step)
            _ = try await execute("/usr/bin/curl", ["-q", "--fail", "--silent", "--proto", "=https",
                "--connect-timeout", "15", "--max-time", "180", "--retry", "1", "-o", "node.tgz", source], stage, 380)
            step = "校验 Node.js"
            await progress(step)
            let digest = try await execute("/usr/bin/shasum", ["-a", "256", "node.tgz"], stage, 30)
            guard digest.split(separator: " ").first == Substring(Self.node.checksum) else {
                throw SetupError("下载文件校验失败，已停止安装。请检查网络后重试。")
            }
            step = "准备独立运行环境"
            await progress(step)
            _ = try await execute("/usr/bin/tar", ["-xzf", "node.tgz", "-C", "runtime", "--strip-components=1"], stage, 90)
            step = "安装 Pi 和锁定的依赖"
            await progress(step)
            _ = try await execute(node, ["runtime/lib/node_modules/npm/bin/npm-cli.js", "ci", "--prefix", root.path,
                "--ignore-scripts", "--no-audit", "--no-fund", "--fetch-retries=1",
                "--registry=https://registry.npmjs.org"], stage, 360)
            step = "验证 Pi 版本"
            await progress(step)
            let cli = "node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"
            let version = try await execute(node, ["runtime/" + cli, "--version"], stage, 30)
            guard version == Self.version else { throw SetupError("Pi 版本不符合预期，已取消安装。") }
            let wrapper = root.appendingPathComponent("pi")
            let script = """
            #!/bin/sh
            base="$(cd -P "$(/usr/bin/dirname "$0")" && pwd)" || exit 1
            exec "$base/bin/node" "$base/\(cli)" "$@"
            """
            try Data(script.utf8).write(to: wrapper, options: .withoutOverwriting)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
            try Task.checkCancellation()
            try fm.moveItem(at: root, to: destination)
            return destination.appendingPathComponent("pi")
        } catch is CancellationError { throw CancellationError() }
        catch let error as SetupError { throw error }
        catch { throw SetupError(step + "失败，请检查网络、磁盘空间与目录权限后重试。") }
    }
}
