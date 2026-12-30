// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Pin the chosen folder until the backend has validated and committed the request.
package struct ProjectFolder: Equatable {
    package let directory: String
    package let fingerprint: String

    package init(_ url: URL) throws {
        guard url.isFileURL, let resolved = realpath(url.path, nil) else {
            throw SetupError("无法访问文件夹，请重新选择。")
        }
        defer { free(resolved) }
        let path = String(cString: resolved)
        var info = stat()
        guard path != "/", stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw SetupError("请选择可访问的项目文件夹。")
        }
        directory = path
        fingerprint = "\(UInt32(truncatingIfNeeded: info.st_dev)):\(info.st_ino)"
    }
}

package enum ChatDestination: Encodable, Equatable {
    case independent
    case existing(UUID, ProjectFolder)
    case new(ProjectFolder, trusted: Bool)

    package init(_ url: URL, in library: Library, project expected: UUID? = nil) throws {
        let folder = try ProjectFolder(url)
        let match = library.projects.first { $0.directory == folder.directory }
        if let expected, match?.id != expected {
            throw SetupError("工作目录已变化，请重新选择。")
        }
        if let match {
            self = .existing(match.id, folder)
        } else {
            self = .new(folder, trusted: false)
        }
    }

    package var folder: ProjectFolder? {
        switch self {
        case .independent: return nil
        case .new(let folder, _), .existing(_, let folder): return folder
        }
    }

    private enum Key: CodingKey { case kind, id, directory, fingerprint, trusted }

    package func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        switch self {
        case .independent:
            try values.encode("independent", forKey: .kind)
        case let .existing(id, folder):
            try values.encode("existing", forKey: .kind)
            try values.encode(id, forKey: .id)
            try values.encode(folder.fingerprint, forKey: .fingerprint)
        case let .new(folder, trusted):
            try values.encode("new", forKey: .kind)
            try values.encode(folder.directory, forKey: .directory)
            try values.encode(folder.fingerprint, forKey: .fingerprint)
            try values.encode(trusted, forKey: .trusted)
        }
    }
}

package struct InitialGroup: Encodable {
    let name: String
    let config: GroupConfig

    package init(name: String, members: [UUID], lead: UUID, goal: String) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var config = GroupConfig(members: members)
        config.lead = lead
        config.goal = goal
        self.config = config
    }
}

extension ChatStore {
    @discardableResult
    package func startChat(in destination: ChatDestination, group: InitialGroup?) -> Bool {
        let previous = library.selected
        return dispatch(Command(op: "startchat", destination: destination, group: group))
            && storageError == nil && library.selected != previous
    }
}
