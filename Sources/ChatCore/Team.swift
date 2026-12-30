// SPDX-License-Identifier: MPL-2.0
import Foundation

package struct TeamRun: Identifiable, Codable, Equatable {
    package enum Phase: String, Codable {
        case prepare, discuss, approval, build, qa, assemble, authorize, test, failed, repair, review, accept, check, accepted, stopped
    }
    package struct Entry: Identifiable, Codable, Equatable {
        package let id: UUID
        package let phase: Phase
        package let kind, text: String
        package let speaker, to: Int?
        package let parent: UUID?
    }
    package struct Tree: Codable, Equatable {
        package let directory, branch, identity: String
    }
    package struct Artifact: Identifiable, Codable, Equatable {
        package let id: UUID
        package let owner: Int
        package let text: String
        package let tree: Tree
    }
    package struct Evidence: Codable, Equatable {
        package let command, version, log: String
        package let exit: Int
        package let passed: Bool
    }
    package struct Candidate: Identifiable, Codable, Equatable {
        package let id: UUID
        package let digest: String
        package let tree: Tree
        package let artifacts: [UUID]
        package let evidence: Evidence?
    }

    package let id, project: UUID
    package let revision, requests, tools, next: Int
    package let speeches: [Int]
    package let goal, directory, base, identity: String
    package let bots: [BotProfile]
    package let phase: Phase
    package let previous: Phase?
    package let paused, auto, repaired: Bool
    package let reason: String?
    package let entries: [Entry]
    package let artifacts: [Artifact]
    package let candidates: [Candidate]
    package let questions: [UUID]
    package var open: Bool { phase != .accepted && phase != .stopped }

    package enum Lane: Int, CaseIterable { case waiting, active, pending, done }

    // Each index is T1…T5. Attestations come only from the Rust phase.
    package var lanes: [Lane] {
        var values: [Lane] = switch previous ?? phase {
        case .prepare, .discuss: [.active,.waiting,.waiting,.waiting,.waiting]
        case .approval: [.pending,.waiting,.waiting,.waiting,.waiting]
        case .build: [.done,.active,.active,.waiting,.waiting]
        case .qa, .assemble, .test: [.done,.done,.done,.active,.waiting]
        case .authorize, .failed: [.done,.done,.done,.pending,.waiting]
        case .repair: [.done,.done,.active,.pending,.waiting]
        case .review, .check: [.done,.done,.done,.done,.active]
        case .accept: [.done,.done,.done,.done,.pending]
        case .accepted: [.done,.done,.done,.done,.done]
        case .stopped: Array(repeating: .waiting, count: 5)
        }
        if (previous ?? phase) == .build {
            for a in artifacts where a.owner == 1 || a.owner == 2 { values[a.owner] = .done }
        }
        if paused || phase == .stopped {
            for i in values.indices where values[i] == .active { values[i] = .pending }
        }
        return values
    }
}

struct TeamAction: Encodable {
    let chat, run: UUID
    var event = UUID()
    let revision: Int
    let kind: String
    let text: String?
    let auto: Bool
    let targets: [GroupTarget]
}

extension ChatStore {
    @discardableResult
    package func team(_ kind: String, chat: UUID, run: TeamRun?, members: [BotProfile] = [],
                      text: String? = nil, auto: Bool = false,
                      credential: (Service) throws -> String = { _ in "" }) throws -> Bool {
        guard library.selected == chat, library.current.group != nil else { return false }
        var targets = [GroupTarget]()
        if ["propose","approve","authorize","repair","resume","amend"].contains(kind) {
            var credentials = RequestCredentials()
            for bot in run?.bots ?? members {
                let key = try credentials.key(for: bot.service, read: credential)
                guard !key.isEmpty else { throw SetupError("请先连接「\(bot.name)」的模型。") }
                targets.append(GroupTarget(id: bot.id, service: bot.service, key: key))
            }
        }
        let action = TeamAction(chat: chat, run: run?.id ?? UUID(), revision: run?.revision ?? 0,
                                kind: kind, text: text, auto: auto, targets: targets)
        return dispatch(Command(op: "team", team: action)) && storageError == nil
    }
}
