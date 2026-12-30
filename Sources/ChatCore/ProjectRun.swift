// SPDX-License-Identifier: MPL-2.0
import Foundation
import CryptoKit

package struct SkillBinding: Codable, Equatable, Identifiable {
    package var id: String { name }
    package let name, summary, digest: String
    package init(skill: AgentSkill, text: String) throws {
        guard text.utf8.count <= 32768 else { throw SetupError("协作技能正文上限为 32 KB。") }
        name = skill.name
        summary = String((skill.summary.isEmpty ? skill.name : skill.summary).unicodeScalars.prefix(480))
        digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

package struct ProjectOptions: Codable, Equatable {
    package var contacts: [UUID] = []
    package var confirm_changes: Bool?
    package var preflight: Bool?
    package var peer_review: Bool?
    package var materials: [String:[String]]?
    package var edits: [String:EditWindow]?
    package var verify = false
    package var repair = false
    package var ios = false
    package var device: Bool?
    package init() {}
}


package struct BotCapability: Codable, Equatable {
    package var bindings: [SkillBinding]?
    package var skills = ""
    package var outputs = ""
    package var avoid = ""
    package var files = true
    package var available = true
    package var capacity = 1
    package init() {}
}

package struct ProjectRun: Identifiable, Codable, Equatable {
    package struct Spec: Codable, Equatable, Identifiable {
        package let id, title, skill, instruction, check, op, path, source: String
        package let use_skills: [String]?
        package let max_bytes: UInt?
        package let deps: [String]
        package let independent: Bool
        package let cases: [String]?
        package struct Step: Codable, Equatable {
            package let op, target, value: String
        }
        package let steps: [Step]?
    }

    package struct Work: Codable, Equatable, Identifiable {
        package var id: String { spec.id }
        package let spec: Spec
        package let owner, backup, attempt: UUID?
        package let version: Int
        package let reason, state: String
        package let locked, moved: Bool
        package let result, error, folder: String?
        package var requested_file: String?
    }

    package struct Log: Identifiable, Codable, Equatable {
        package let id: UUID
        package let plan: Int
        package let author: UUID?
        package let text: String
        package let at: Date
    }

    package struct Candidate: Identifiable, Codable, Equatable {
        package let id: UUID
        package let plan: Int
        package let folder, digest, command, log, identity: String
        package struct Review: Codable, Equatable {
            package let verdict, summary: String
        }
        package let review: Review?
        package let passed: Bool?
        package let exit: Int?
        package let files: [String:String]
    }

    package struct Input: Codable, Equatable {
        package let directory, identity, base: String
        package let paths: [String]
        package let files: [String:String]
    }

    package struct Revision: Codable, Equatable {
        package var materials: [String:[String]]?
        package let plan: Int
        package let tasks: [Work]
        package let goal, summary: String
    }

    package struct Attempt: Identifiable, Codable, Equatable {
        package let id, owner: UUID
        package let kind: String?
        package let task: String
        package let plan, version: Int
        package let start: Date
        package let end: Date?
        package let folder, error: String?
    }

    struct Question: Codable, Equatable {
        let id, from, to: UUID
        let text: String
    }

    package struct Live: Codable, Equatable {
        package struct Receipt: Codable, Equatable {
            package let id: UUID
            package let excerpt, task: String
            package let version: Int
            package let test: String?
        }
        package struct Risk: Codable, Equatable {
            package let owner: UUID
            package let version: Int
            package let recovered, evaluated: Bool
            package let candidates: [UUID]
            package let selected: UUID?
            package let reason: String
            package let at: Date
        }
        package struct Draft: Codable, Equatable {
            package let author: UUID
            package let draft, reason: String
            package let version: Int
        }
        package struct PendingInspection: Codable, Equatable {
            package struct Feedback: Codable, Equatable {
                package let kind: String
                package let excerpt: String?
            }
            package let version: Int
            package let feedback: Feedback?
        }
        package struct Coordination: Codable, Equatable {
            package var inspections: [String:PendingInspection]?
            package let risks: [String:Risk]
            package let drafts: [String:Draft]
        }
        package let coordination: Coordination?
        package struct Thread: Codable, Equatable, Identifiable {
            package let id, from, to: UUID
            package let task, question: String
            package let version: Int
            package let review, adopted, escalated: Bool
            package let answer: String?
            package let shared: [String]
            package let evidence, verified: String?
            package let applied: Receipt?
            package let receipts: [Receipt]?
            package let delivered: Bool?
            package var locations: [Receipt] {
                if let receipts, !receipts.isEmpty { return receipts }
                return applied.map { [$0] } ?? []
            }
            package func progress(in run: ProjectRun) -> String {
                guard answer != nil else { return "待回应" }
                guard run.schema >= 8 else { return adopted ? "已送达" : "已答复" }
                guard run.tasks.contains(where: { $0.id == task && $0.version == version }) else { return "须重核" }
                guard let applied else { return (delivered ?? adopted) ? "已送达" : "已答复" }
                guard run.tasks.contains(where: { $0.id == applied.task && $0.version == applied.version }) else { return "须重核" }
                return verified != nil && verified == run.candidate?.digest && run.candidate?.passed == true ? "已验证" : "已落实"
            }
        }
        package struct Proposal: Codable, Equatable, Identifiable {
            package var id: String { task }
            package let task, reason: String
            package let version: Int
            package let owner, to: UUID
        }
        package struct Check: Codable, Equatable, Identifiable {
            package let id, digest, contract, title, state, detail: String
            package let names: [String]?
            package let started, finished: Date?
            package let exit: Int?
            package let plan: Int
        }
        package let threads: [Thread]
        package let proposals: [Proposal]
        package let checks: [Check]
        package let options: ProjectOptions
        package let changes: [String]?
        package let frozen: [String:String]
        package let diagnosis, repair_task: String?
        package var environment_failure: Bool?
        package var environment: String?
        package let contract: String
    }
    package let live: Live?
    package let id, lead: UUID
    package let project: UUID?
    package let schema, revision, plan, requests, tools, moves: Int
    package let goal, phase, summary, test: String
    package let issue, amendment: String?
    package let paused, auto, repair, corrected: Bool
    package let approved: Int?
    package let bots: [BotProfile]
    package let away: [UUID]
    package let tasks: [Work]
    package let history: [Revision]
    package let events: [Log]
    package let attempts: [Attempt]
    package let candidates: [Candidate]
    package let input: Input
    package let speeches: [String:Int]
    let questions: [Question]
    let brief: [String]
    package var speaker: UUID { questions.last?.to ?? lead }
    package var open: Bool { phase != "accepted" && phase != "stopped" }
    package var candidate: Candidate? { candidates.last.flatMap { $0.plan == plan ? $0 : nil } }
    package func bot(_ id: UUID?) -> BotProfile? { bots.first { $0.id == id } }
    package func sizeFailure(_ work: Work) -> Live.Check? {
        guard phase == "failed", work.spec.max_bytes != nil, let candidate else { return nil }
        return live?.checks.last {
            $0.plan == plan && $0.digest == candidate.digest && $0.id == "bytes-" + work.id && $0.state == "failed"
        }
    }
    package var completedCount: Int { tasks.filter { lane($0) == .done }.count }
    package func lane(_ work: Work) -> TeamRun.Lane {
        if sizeFailure(work) != nil { return .pending }
        if work.state == "done" { return .done }
        if work.state == "active" { return .active }
        if ["failed","decision","held","asking","routing","screening"].contains(work.state) || work.owner == nil || away.contains(where: { $0 == work.owner }) { return .pending }
        if paused || phase == "stopped" { return .pending }
        return .waiting
    }
}

struct ProjectAction: Encodable {
    let schema: Int
    let options: ProjectOptions
    let documents: [String:String]
    let chat, run: UUID
    var event = UUID()
    let revision, plan: Int
    let kind: String
    let text, task: String?
    let owner: UUID?
    let auto: Bool
    let paths: [String]
    let targets: [GroupTarget]
}

extension ChatStore {
    @discardableResult
    package func projectRun(_ kind: String, chat: UUID, run: ProjectRun?, text: String? = nil,
                            paths: [String] = [], task: String? = nil, owner: UUID? = nil,
                            auto: Bool = false, options: ProjectOptions = ProjectOptions(), credential: (Service) throws -> String = { _ in "" }) throws -> Bool {
        guard library.selected == chat, let group = library.current.group else { return false }
        let pool = run?.bots ?? (library.bots ?? []).filter { group.config.members.contains($0.id) }
        let lead = run?.lead ?? group.config.lead
        var ids = Set<UUID>()
        let schema = run?.schema ?? 8
        if ["propose","amend","approve","test","manual","resume","away","handoff","reconsider","allowMove"].contains(kind) {
            ids.insert(lead)
            if schema >= 7 || run == nil || kind == "amend" || ["planning","prepare"].contains(run?.phase ?? "") {
                ids.formUnion(pool.filter { $0.capability?.available != false }.map(\.id))
            } else if !["test","manual"].contains(kind) {
                for work in run?.tasks ?? [] where work.state != "done" {
                    if let id = work.owner { ids.insert(id) }
                    if auto || run?.auto == true, let id = work.backup { ids.insert(id) }
                }
            }
        }
        var targets = [GroupTarget]()
        var credentials = RequestCredentials()
        for bot in pool where ids.contains(bot.id) {
            let key = credentials.key(for: bot.service) { (try? credential($0)) ?? "" }
            if key.isEmpty {
                if kind == "propose" && bot.id == lead { throw SetupError("请先连接主理人的模型。") }
                continue
            }
            targets.append(GroupTarget(id: bot.id, service: bot.service, key: key))
        }
        var documents = [String:String]()
        if let run, schema >= 7, ["approve","resume","allowMove","reconsider","away","test","handoff"].contains(kind),
           !(kind == "away" && run.phase == "approval") {
            let selected = run.tasks.filter { $0.state != "done" || run.live?.options.repair == true }
            if selected.contains(where: { !($0.spec.use_skills ?? []).isEmpty }) {
                let catalog = try installer.agentSkills(project: run.project)
                for work in selected {
                    for name in work.spec.use_skills ?? [] {
                        guard let pin = run.bot(work.owner)?.capability?.bindings?.first(where: { $0.name == name }),
                              let skill = catalog.first(where: { $0.name == name }) else {
                            throw SetupError("技能「\(name)」不在当前项目的可用范围内。")
                        }
                        let body = try installer.skillReference(skill, project: run.project).text
                        guard try SkillBinding(skill: skill, text: body).digest == pin.digest else {
                            throw SetupError("技能「\(name)」已有变化，请重新绑定后再发起协作。")
                        }
                        documents[pin.digest] = body
                    }
                }
            }
        }
        let a = ProjectAction(schema: schema, options: options, documents: documents, chat: chat, run: run?.id ?? UUID(), revision: run?.revision ?? 0, plan: run?.plan ?? 0,
                              kind: kind, text: text, task: task, owner: owner, auto: auto, paths: paths, targets: targets)
        return dispatch(Command(op: "dynamic", dynamic: a)) && storageError == nil
    }
}
