// SPDX-License-Identifier: MPL-2.0
import ChatCore
import CryptoKit
import Foundation

extension LocalPi {
    // Copy the installed package graph offline. Never follow arbitrary links,
    // run install scripts, or reference mutable code in the CLI installation.
    func stage(_ item: Item, in runtime: PiRuntime) throws -> PiResource {
        let fm = FileManager.default
        let id = UUID()
        let base = runtime.parent.appendingPathComponent("Resources/" + id.uuidString)
        let invalid = SetupError("资源不完整、过大或包含不支持的路径。")
        guard base.resolvingSymlinksInPath().path.hasPrefix(runtime.parent.resolvingSymlinksInPath().path + "/Resources/") else { throw invalid }
        try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var complete = false
        defer { if !complete { try? fm.removeItem(at: base) } }
        var remaining = 256 << 20
        var count = 0
        var digest = SHA256()
        func copy(_ path: String, to target: String, depth: Int = 0) throws {
            try Task.checkCancellation()
            count += 1
            guard depth < 32, count < 25000 else { throw invalid }
            let file = root.appendingPathComponent(path)
            if try file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                for child in try children(path) {
                    let part = (child as NSString).lastPathComponent
                    if part != "node_modules" { try copy(child, to: target + "/" + part, depth: depth + 1) }
                }
                return
            }
            let bytes = try data(path, limit: min(remaining, 64 << 20))
            remaining -= bytes.count
            let destination = base.appendingPathComponent(target)
            guard destination.standardizedFileURL.path.hasPrefix(base.standardizedFileURL.path + "/") else { throw invalid }
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: destination, options: .withoutOverwriting)
            digest.update(data: Data((target + "\0" + String(bytes.count) + "\0").utf8))
            digest.update(data: bytes)
        }
        var visited = Set<String>()
        func install(_ path: String, into target: String, depth: Int = 0) throws {
            guard visited.insert(path).inserted else { return }
            guard depth < 64 else { throw invalid }
            let manifest = try json(path + "/package.json")
            try copy(path, to: target)
            let required = Set((manifest["dependencies"] as? [String: String] ?? [:]).keys)
            let optional = Set((manifest["optionalDependencies"] as? [String: String] ?? [:]).keys)
            for name in required.union(optional).sorted() {
                guard Self.validPackage(name) else { throw invalid }
                if name.hasPrefix("@earendil-works/pi-") || name.hasPrefix("@mariozechner/pi-") { continue }
                var folder = path
                var found = false
                while !folder.isEmpty {
                    let relative = folder + "/node_modules/" + name
                    if exists(relative + "/package.json") {
                        let dest = folder == path ? target + "/node_modules/" + name :
                            (relative.hasPrefix("npm/") ? String(relative.dropFirst(4)) : "node_modules/" + name)
                        try install(relative, into: dest, depth: depth + 1)
                        found = true
                        break
                    }
                    folder = (folder as NSString).deletingLastPathComponent
                }
                if !found && !optional.contains(name) { throw invalid }
            }
        }

        var relative: String?
        var version = "本地"
        let url = root.appendingPathComponent(item.path)
        if item.kind == .skill {
            let bytes = try data(item.path, limit: 128 << 10)
            guard AgentSkill.validDocument(bytes) else { throw invalid }
            try copy(item.path, to: "skills/" + item.name + "/SKILL.md")
        } else if exists(item.path + "/package.json") {
            let manifest = try json(item.path + "/package.json")
            guard let name = manifest["name"] as? String, Self.validPackage(name) else { throw invalid }
            if let entries = (manifest["pi"] as? Object)?["extensions"] as? [String] {
                guard entries.allSatisfy({ !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }) else { throw invalid }
            }
            version = manifest["version"] as? String ?? version
            let target = "node_modules/" + name
            try install(item.path, into: target)
            relative = target
        } else {
            let target = "extensions/" + url.lastPathComponent
            try copy(item.path, to: target)
            relative = target
        }
        complete = true
        return PiResource(snapshot: id, name: item.name, kind: item.kind == .skill ? "技能" : "插件",
                          version: version, path: relative, source: identity(item),
                          digest: Data(digest.finalize()).base64EncodedString())
    }
}
