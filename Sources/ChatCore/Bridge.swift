// SPDX-License-Identifier: MPL-2.0
import Foundation
import CMowen

struct Command: Encodable {
    let op: String
    var id: UUID?
    var directory: String?
    var initial: Library?
    // projectpreferences clears each override when its optional field is absent.
    var service: Service?
    var name: String?
    var text: String?
    var images: [Data]?
    var key: String?
    var files: [Attachment]?
    var thinking: Thinking?
    // Approval request ID, or the generated checkout ID for op "worktree".
    var request: UUID?
    var reply: UUID?
    var allow: Bool?
    var choice: Int?
    var policy: ApprovalPolicy?
    var mode: ToolMode?
    var steer: Bool?
    var trusted: Bool?
    var enabled: Bool?
    var english: Bool?
    var origin: String?
    var updated: Date?
    var turns: [[String]]?
    var routes: [String: String]?
    // Includes the explicit exchange action. replyTo arrives in group snapshots.
    var action: GroupAction?
    // selectbot accepts an optional saved bot ID. Skill bodies only travel with a turn.
    var bot: UUID?
    var documents: [String: String]?
    // archivechat commits a directory to an existing chat identified by id.
    // startchat commits the selected destination and a single first conversation together.
    var destination: ChatDestination?
    var group: InitialGroup?
    // ProjectAction carries transient credentials and skill bodies only on dispatch.
    // Schema 8 approval options travel with the exact run revision.
    var dynamic: ProjectAction?
    var team: TeamAction?
}

package struct ToolRequest: Decodable, Equatable, Identifiable {
    package let id: UUID
    package let name: String
    package let detail: String
    package let options: [String]?
    package let isExtension: Bool
    package var sandboxed: Bool? = nil
    package var webTurn: Bool? = nil

    private enum CodingKeys: String, CodingKey {
        case id, name, detail, options, sandboxed, webTurn
        case isExtension = "extension"
    }
}

struct Response: Decodable {
    struct Update: Decodable {
        let chat: UUID
        let reply: UUID
        let text: String
        let interrupted: Bool
    }

    let approvals: [String: ToolRequest]?
    let groupUpdates: [GroupUpdate]?
    let tools: [String: ToolActivity]?
    let usage: [String: SessionUsage]?
    // Replace per-chat totals, preserving separate currency and legacy rows.
    let meters: [String: [ModelUsage]]?
    let verified: Bool?
    // Step snapshots include cumulative UTF-8 textOffset. Updates only append text.
    let library: Library?
    let order: [UUID]?
    let selected: UUID?
    let fullAccess: Set<UUID>?
    let fastAvailable: Bool?
    let active: Set<UUID>?
    let steering: Set<UUID>?
    let updates: [Update]?
    let failures: [String: String]?
    let storageError: String?
    let error: String?
    let fatal: String?
}

@MainActor
final class Bridge {
    private let handle = mowen_new()

    func selectRuntime(_ runtime: PiRuntime) -> Bool {
        runtime.destination.path.withCString { mowen_select_pi_runtime($0) == 1 }
    }

    func call(_ command: Command) throws -> Response {
        if command.dynamic?.targets.contains(where: { $0.service.oauth }) == true || command.team?.targets.contains(where: { $0.service.oauth }) == true || command.key == "oauth" || command.action?.targets?.contains(where: { $0.service.oauth }) == true {
            let routing = try execute(Command(op: "openairoutes", routes: OpenAINetwork.routes()))
            if routing.fatal != nil || routing.error != nil { return routing }
        }
        return try execute(command)
    }

    private func execute(_ command: Command) throws -> Response {
        let data = try JSONEncoder().encode(command)
        let reply = String(decoding: data, as: UTF8.self).withCString { mowen_call(handle, $0) }
        guard let reply else { throw CocoaError(.coderReadCorrupt) }
        defer { mowen_free(reply) }
        let bytes = Data(bytes: reply, count: strlen(reply))
        return try JSONDecoder().decode(Response.self, from: bytes)
    }

    deinit { mowen_close(handle) }
}
