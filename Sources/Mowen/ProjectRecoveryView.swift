// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

private struct StandardProjectKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}
extension EnvironmentValues {
    var openStandardProject: @MainActor () -> Void {
        get { self[StandardProjectKey.self] }
        set { self[StandardProjectKey.self] = newValue }
    }
}

struct FirstChatChoice: View {
    let start, team: () -> Void
    @Environment(\.inkPalette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("模型已连接", systemImage: "checkmark.circle.fill").foregroundStyle(p.accent)
            Text("想怎样开始？").font(.inkTitle(23))
            Text("可以直接提问，也可以组建团队，让主理人按需求安排分工。")
                .foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("创建协作团队", action: team).buttonStyle(DialogButtonStyle(kind: .cancel))
                Spacer()
                Button("开始普通对话", action: start).keyboardShortcut(.defaultAction)
                    .buttonStyle(DialogButtonStyle(kind: .primary))
            }
        }.padding(24).frame(width: 428)
    }
}

extension ProjectRun {
    enum Recovery: Equatable {
        case task(String), materials(String), approveChange, amend, resume, resumeReview
    }

    var recovery: Recovery? {
        guard open else { return nil }
        if paused {
            if phase == "working", let blocked = tasks.first(where: { ["failed","held","decision"].contains($0.state) }) {
                if schema == 8, let path = blocked.requested_file {
                    return input.paths.contains(path) ? .materials(blocked.id) : .amend
                }
                if let review = live?.coordination?.inspections?[blocked.id], review.version == blocked.version,
                   review.feedback?.kind == "ask", let quote = review.feedback?.excerpt,
                   blocked.spec.check.contains(quote) || blocked.spec.instruction.contains(quote) {
                    return .resumeReview
                }
                return .task(blocked.id)
            }
            return .resume
        }
        if phase == "verify", live?.checks.contains(where: {
            $0.plan == plan && $0.state == "blocked" &&
                ($0.id == "missing" || ($0.id == "device" && (live?.options.device != true ||
                    !tasks.contains { $0.spec.path == test && $0.spec.steps?.isEmpty == false })))
        }) == true { return .amend }
        guard phase == "failed" else { return nil }
        let available = tasks.filter { !isFrozen($0) && ["failed","done"].contains($0.state) }
        if lockedSizeFailure || live?.environment_failure == true ||
            (available.isEmpty && tasks.contains(where: isFrozen)) { return .approveChange }
        if repair || available.isEmpty { return .amend }
        return .task(available.first(where: { $0.id == live?.repair_task })?.id ?? available[0].id)
    }

    func editRules(_ ranges: [String:String], options: ProjectOptions) -> [String:EditWindow]? {
        var result = [String:EditWindow]()
        for (id, text) in ranges where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let task = tasks.first(where: { $0.id == id }),
                  let source = editableFile(task, options: options),
                  let rule = EditWindow(source: source, ranges: text) else { return nil }
            result[id] = rule
        }
        return result
    }
}

struct ProjectEditScope: View {
    let source: String
    @Binding var ranges: String
    @Environment(\.inkPalette) private var p
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(ranges.isEmpty ? "限制可修改的行（可选）" : "可修改行 · " + ranges, isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: 7) {
                    Text("按原文行号填写，例如 5, 46-78。其余内容由本地保留，限行任务不会自动改派。留空允许整份交付。")
                        .font(.caption).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true)
                    TextField("允许修改的行", text: $ranges).inkField()
                    if !ranges.isEmpty && EditWindow(source: source, ranges: ranges) == nil {
                        Text("请按顺序填写有效行号，最多 32 段，不能重叠。").foregroundStyle(p.warning)
                    }
                    ScrollView([.horizontal, .vertical]) {
                        Text(numbered).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .fixedSize().padding(8)
                    }.frame(height: 140).background(p.bubble, in: RoundedRectangle(cornerRadius: 8))
                }.padding(.vertical, 6)
            }
        }.font(.callout)
    }

    private var numbered: String {
        var rows = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if rows.last == "" { rows.removeLast() }
        return rows.enumerated().map { "\($0.offset + 1)   \($0.element)" }.joined(separator: "\n")
    }
}

struct MiniProjectStatus: View {
    let run: ProjectRun
    @Environment(\.inkPalette) private var p
    @Environment(\.openStandardProject) private var expand

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer(minLength: 0)
            HStack(spacing: -5) {
                ForEach(run.bots.prefix(5)) { bot in
                    BotAvatar(bot: bot, size: 30).overlay(Circle().stroke(p.canvas, lineWidth: 2))
                }
                Spacer()
                Text("\(run.completedCount) / \(run.tasks.count) 项").font(.callout.monospacedDigit()).foregroundStyle(p.muted)
            }
            Text(run.headline).font(.inkTitle(18))
            if !run.tasks.isEmpty {
                ProgressView(value: Double(run.completedCount), total: Double(run.tasks.count)).tint(p.accent)
            }
            Text(run.issue ?? run.tasks.first(where: { $0.state == "active" })?.spec.title ?? run.goal)
                .foregroundStyle(p.muted).lineLimit(3)
            Button("在主窗口查看详情", action: expand).buttonStyle(.link)
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8)
    }
}

struct ProjectRunSummary: View {
    let run: ProjectRun
    let candidate: ProjectRun.Candidate
    @Environment(\.inkPalette) private var p

    var body: some View {
        let current = (run.live?.threads ?? []).filter { q in run.tasks.contains { $0.id == q.task && $0.version == q.version } }
        let verified = current.filter { $0.progress(in: run) == "已验证" }.count
        let answered = current.filter { $0.answer != nil }.count
        VStack(alignment: .leading, spacing: 6) {
            Text("\(run.completedCount) / \(run.tasks.count) 项任务完成　\(candidate.files.count) 份文件　\(run.moves) 次改派")
                .fontWeight(.medium)
            if !current.isEmpty {
                Text("当前任务共 \(current.count) 次咨询，已答复 \(answered) 次，验证落实 \(verified) 次")
            }
            if run.phase == "accepted" {
                Label("已验收", systemImage: "checkmark.circle")
            } else if let review = candidate.review {
                Label(review.verdict == "review" ? "主理人已复审，人工验收单独确认" : "主理人要求修改", systemImage: "person.crop.circle")
            } else if run.phase == "ready" {
                Label("缺少主理人复审结论", systemImage: "exclamationmark.circle").foregroundStyle(p.warning)
            }
        }.font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(p.bubble, in: RoundedRectangle(cornerRadius: 10))
    }
}
