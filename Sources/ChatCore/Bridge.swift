import Foundation
import CMowen

struct Command: Encodable {
    let op: String
    var id: UUID?
    var directory: String?
    var initial: Library?
    var service: Service?
    var name: String?
    var text: String?
    var images: [Data]?
    var key: String?
}

struct Response: Decodable {
    struct Update: Decodable {
        let chat: UUID
        let reply: UUID
        let text: String
        let interrupted: Bool
    }

    let verified: Bool?
    let library: Library?
    let active: Set<UUID>?
    let updates: [Update]?
    let failures: [String: String]?
    let storageError: String?
    let error: String?
    let fatal: String?
}

@MainActor
final class Bridge {
    private let handle = mowen_new()

    func call(_ command: Command) throws -> Response {
        let data = try JSONEncoder().encode(command)
        let reply = String(decoding: data, as: UTF8.self).withCString { mowen_call(handle, $0) }
        guard let reply else { throw CocoaError(.coderReadCorrupt) }
        defer { mowen_free(reply) }
        let bytes = Data(bytes: reply, count: strlen(reply))
        return try JSONDecoder().decode(Response.self, from: bytes)
    }

    deinit { mowen_close(handle) }
}
