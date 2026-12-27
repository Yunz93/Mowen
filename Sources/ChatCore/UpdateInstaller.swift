// SPDX-License-Identifier: MPL-2.0
import CryptoKit
import Darwin
import Foundation

package enum UpdateInstaller {
    private static let files = FileManager.default
    private static let invalid = SetupError("更新包签名、标识或版本不匹配，已停止安装。")
    private static let blocked = SetupError("无法替换应用。请将墨问移到可写的应用程序目录后重试。")

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw invalid }
    }

    static func checkDigest(_ file: URL, expected: String) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        var size = 0
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            size += chunk.count
            guard size <= 512 * 1024 * 1024 else { throw invalid }
            hash.update(data: chunk)
        }
        guard size > 0, hash.finalize().map({ String(format: "%02x", $0) }).joined() == expected else {
            throw SetupError("更新包 SHA-256 校验失败，已停止安装。")
        }
    }

    // A matching download checksum alone does not authenticate a release.
    static func verify(_ url: URL, product: UpdateProduct, version: ReleaseVersion) throws {
        guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw invalid }
        let requirement = """
        anchor apple generic and certificate leaf[subject.OU] = "NJJXASUWWK" and \
        certificate leaf[field.1.2.840.113635.100.6.1.13] exists and identifier "\(product.identifier)"
        """
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "--all-architectures", "-R=" + requirement, url.path])
        let data = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == product.identifier,
              info["CFBundleShortVersionString"] as? String == version.value else { throw invalid }
        if product == .engine {
            guard info["MowenEngineAPI"] as? Int == PiRuntime.api else { throw invalid }
            let pi = url.appendingPathComponent("Contents/Resources/Pi")
            let metadata = try PackageInfo.load(pi.appendingPathComponent("node_modules/@earendil-works/pi-coding-agent"))
            guard metadata.name == "@earendil-works/pi-coding-agent", metadata.version == version.value,
                  files.isExecutableFile(atPath: pi.appendingPathComponent("bin/node").path),
                  files.fileExists(atPath: pi.appendingPathComponent("pi-admin.mjs").path) else { throw invalid }
        } else {
            guard info["CFBundleExecutable"] as? String == "Mowen",
                  files.isExecutableFile(atPath: url.appendingPathComponent("Contents/MacOS/Mowen").path) else { throw invalid }
            if let minimum = info["LSMinimumSystemVersion"] as? String {
                let os = ProcessInfo.processInfo.operatingSystemVersion
                let value = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
                guard minimum.compare(value, options: .numeric) != .orderedDescending else {
                    throw SetupError("此更新需要更高版本的 macOS。")
                }
            }
        }
    }

    private static func engines(_ parent: URL) -> URL {
        parent.appendingPathComponent("Engines/api\(PiRuntime.api)", isDirectory: true)
    }

    static func activeEngine(in parent: URL) -> (url: URL, version: ReleaseVersion)? {
        let directory = engines(parent)
        guard let selection = try? String(contentsOf: directory.appendingPathComponent("selected"), encoding: .utf8),
              let version = ReleaseVersion(selection), let bundled = ReleaseVersion(PiRuntime.version),
              version > bundled else { return nil }
        let package = directory.appendingPathComponent(version.value + ".bundle")
        guard (try? verify(package, product: .engine, version: version)) != nil else { return nil }
        return (package.appendingPathComponent("Contents/Resources/Pi"), version)
    }

    package static func restoreBundled(runtime: PiRuntime) throws {
        try "bundled".write(to: engines(runtime.parent).appendingPathComponent("selected"), atomically: true, encoding: .utf8)
    }

    // The running process keeps its original versioned directory until it exits.
    static func installEngine(_ candidate: URL, version: ReleaseVersion, parent: URL) throws {
        let folder = engines(parent)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(version.value + ".bundle")
        if files.fileExists(atPath: target.path) {
            try exchange(candidate, with: target)
        } else {
            try files.moveItem(at: candidate, to: target)
        }
        try version.value.write(to: folder.appendingPathComponent("selected"), atomically: true, encoding: .utf8)
    }

    static func exchange(_ staged: URL, with destination: URL) throws {
        guard renamex_np(staged.path, destination.path, UInt32(RENAME_SWAP)) == 0 else { throw blocked }
    }

    package static func install(_ package: UpdatePackage, archive: URL, runtime: PiRuntime,
                                progress: @MainActor @Sendable (InstallPhase) -> Void) async throws {
        let app = Bundle.main.bundleURL
        let isApp = package.product == .app
        let local = isApp ? Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String : runtime.activeVersion
        guard let local, let current = ReleaseVersion(local), package.version > current else { throw invalid }
        if isApp {
            guard app.pathExtension == "app", Bundle.main.bundleIdentifier == package.product.identifier,
                  files.isWritableFile(atPath: app.deletingLastPathComponent().path),
                  !app.path.contains("/AppTranslocation/") else { throw blocked }
        }
        await progress(.checksum)
        try checkDigest(archive, expected: package.digest)
        let stage = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                  appropriateFor: isApp ? app : runtime.parent, create: true)
        defer { try? files.removeItem(at: stage) }
        try Task.checkCancellation()
        await progress(.unpacking)
        try run("/usr/bin/ditto", ["-x", "-k", archive.path, stage.path])
        let candidate = stage.appendingPathComponent(package.product.bundleName)
        await progress(.signature)
        try verify(candidate, product: package.product, version: package.version)
        try Task.checkCancellation()
        if isApp {
            await progress(.installing)
            // An external installer might have upgraded the app during the download.
            let info = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
            guard let disk = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
                  disk["CFBundleIdentifier"] as? String == package.product.identifier,
                  disk["CFBundleShortVersionString"] as? String == current.value,
                  try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw blocked }
            try exchange(candidate, with: app)
        } else {
            await progress(.engineProbe)
            let probe = PiRuntime(probe: stage.appendingPathComponent("probe"),
                                  runtime: candidate.appendingPathComponent("Contents/Resources/Pi"), version: package.version)
            guard try await !probe.catalog().providers.isEmpty else { throw invalid }
            try Task.checkCancellation()
            await progress(.installing)
            try installEngine(candidate, version: package.version, parent: runtime.parent)
        }
    }
}
