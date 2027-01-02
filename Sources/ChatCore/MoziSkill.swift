// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Only inspect known application bundles. Discovery never launches an app or opens a vault.
package struct MoziSkill: Sendable {
    package static let disabledKey = "moziBuiltInSkillDisabled"
    let resources: URL
    let applications: [URL]
    var enabled: @Sendable () -> Bool = { !UserDefaults.standard.bool(forKey: disabledKey) }

    static var bundled: Self? {
        guard Bundle.main.bundleURL.pathExtension == "app",
              let resources = Bundle.main.resourceURL else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        return Self(resources: resources, applications: roots.flatMap { root in
            ["墨知.app", "Mozi.app"].map { root.appendingPathComponent($0) }
        })
    }

    struct Installation: Sendable, Equatable {
        let executable: URL
        let resources: URL
        let version: ReleaseVersion
        var file: URL { resources.appendingPathComponent("Skills/mozi/SKILL.md") }
        var script: URL { resources.appendingPathComponent("Skills/mozi/mozi.mjs") }
        var node: URL { resources.appendingPathComponent("Pi/bin/node") }

        func render(_ text: String) throws -> String {
            let paths = [node.path, script.path, executable.path]
            guard text.contains("{{MOZI_COMMAND}}"), paths.allSatisfy({
                $0.rangeOfCharacter(from: .controlCharacters) == nil && !$0.contains("`")
            }) else { throw SetupError("技能内容无效。") }
            let quoted = paths.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            let command = quoted[0] + " " + quoted[1] + " --exe " + quoted[2]
            return text.replacingOccurrences(of: "{{MOZI_COMMAND}}", with: command)
        }
    }

    private func installation(at app: URL) -> Installation? {
        let info = app.appendingPathComponent("Contents/Info.plist")
        let exe = app.appendingPathComponent("Contents/MacOS/app")
        guard app.resolvingSymlinksInPath().path == app.path,
              info.resolvingSymlinksInPath().path == info.path,
              let data = try? WorkspaceFiles.data(info, root: app, limit: 1024 * 1024),
              let plist = try? PropertyListDecoder().decode(Info.self, from: data),
              plist.CFBundleIdentifier == "com.bxyz.markdown-press",
              plist.CFBundleExecutable == "app",
              let version = Self.supportedVersion(plist.CFBundleShortVersionString),
              exe.resolvingSymlinksInPath().path == exe.path,
              (try? WorkspaceFiles.validate(exe, root: app)) != nil,
              FileManager.default.isExecutableFile(atPath: exe.path) else { return nil }
        let result = Installation(executable: exe, resources: resources, version: version)
        guard FileManager.default.isExecutableFile(atPath: result.node.path),
              [result.node, result.script, result.file].allSatisfy({
                  (try? WorkspaceFiles.validate($0, root: resources)) != nil
              }) else { return nil }
        return result
    }

    private struct Info: Decodable {
        let CFBundleIdentifier, CFBundleExecutable, CFBundleShortVersionString: String
    }

    static func supportedVersion(_ raw: String) -> ReleaseVersion? {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        let value = parts.count == 2 && !raw.contains("-") ? raw + ".0" : raw
        guard let version = ReleaseVersion(value), let minimum = ReleaseVersion("2.5.0-beta.1"),
              version >= minimum else { return nil }
        return version
    }

    func detect() -> Installation? {
        guard enabled() else { return nil }
        for app in applications {
            if let installation = installation(at: app) { return installation }
        }
        return nil
    }
}
