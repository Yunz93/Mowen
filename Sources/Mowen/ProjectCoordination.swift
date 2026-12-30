// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct ProjectRisks: View {
    let run: ProjectRun
    @Environment(\.inkPalette) private var p

    var body: some View {
        ForEach(run.tasks) { task in
            if let risk = run.live?.coordination?.risks[task.id],
               !risk.recovered, risk.version == task.version, risk.owner == task.owner {
                let owner = run.bot(risk.owner)?.name ?? "原负责人"
                VStack(alignment: .leading, spacing: 8) {
                    Label(task.id + " · " + owner + " 暂不可接单", systemImage: "person.crop.circle.badge.clock")
                        .fontWeight(.semibold).foregroundStyle(p.warning)
                    if let next = run.bot(risk.selected) {
                        HStack {
                            BotAvatar(bot: next, size: 30, status: run.status(next.id))
                            Text("预选 " + next.name + " · 尚未改派").fontWeight(.medium)
                        }
                    }
                    Text(risk.reason).textSelection(.enabled)
                    if !risk.candidates.isEmpty {
                        DisclosureGroup("查看候选与负载") {
                            ForEach(risk.candidates, id: \.self) { id in
                                if let bot = run.bot(id) {
                                    HStack {
                                        Text(bot.name)
                                        Spacer()
                                        Text(run.status(id).rawValue).foregroundStyle(p.muted)
                                    }
                                }
                            }
                            Text("执行前再次核对任务依赖、技能、权限和接单状态。").font(.caption)
                        }
                    }
                }.padding(14).inkSurface(12)
            }
        }
    }
}

struct ProjectCheckPlan: View {
    let run: ProjectRun
    let ios: Bool
    private var suites: [ProjectRun.Work] {
        run.tasks.filter { $0.spec.op == "write" && $0.spec.path.hasSuffix("Checks.swift") }
    }
    private var steps: [ProjectRun.Spec.Step] {
        run.tasks.first { $0.spec.path == run.test }?.spec.steps ?? []
    }
    var body: some View {
        if suites.isEmpty { Label("缺少独立业务测试，需补充计划", systemImage: "exclamationmark.triangle") }
        ForEach(suites) { t in
            let cases = t.spec.cases ?? []
            DisclosureGroup(t.spec.path + " · \(cases.count) 项断言") {
                ForEach(cases, id: \.self) { Text($0) }
                if cases.isEmpty { Text("未指定用例名称，无法自动通过。") }
            }
        }
        if ios {
            if steps.isEmpty {
                Label("未提供设备动作，交互检查将被阻塞", systemImage: "exclamationmark.triangle")
            } else {
                DisclosureGroup("核对设备操作 · \(steps.count) 步") {
                    ForEach(steps.indices, id: \.self) { index in
                        let step = steps[index]
                        let verb = ["tap":"点击","type":"输入","restart":"重启","expect":"核对"][step.op] ?? ""
                        Text("\(index + 1). " + verb + " " + step.target + " " + step.value)
                    }
                }
            }
        }
    }
}

struct ProjectDecisionProgress: View {
    let thread: ProjectRun.Live.Thread
    let run: ProjectRun
    @Environment(\.inkPalette) private var p

    var body: some View {
        let stage = thread.progress(in: run)
        if stage == "须重核" {
            Label("引用的任务已改版，需重新核对", systemImage: "arrow.triangle.2.circlepath")
                .font(.callout).foregroundStyle(p.warning)
        } else {
            let complete = [thread.answer != nil, thread.applied != nil, stage == "已验证"]
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { index in
                    if index > 0 {
                        Capsule().fill(complete[index] ? p.accent : p.rule).frame(height: 2)
                    }
                    let text = ["答复", "落实", "验证"][index]
                    HStack(spacing: 4) {
                        Image(systemName: complete[index] ? "checkmark.circle.fill" : "circle")
                        Text((complete[index] ? "已" : "待") + text)
                    }.foregroundStyle(complete[index] ? p.accent : p.muted)
                }
            }.font(.caption.weight(.medium))
        }
    }
}

struct ProjectComparison: View {
    let run: ProjectRun
    let current: ProjectRun.Candidate
    @Environment(\.inkPalette) private var p

    var body: some View {
        if let prior = run.candidates.dropLast().last, prior.passed == false, run.repair {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("返工前后", systemImage: "arrow.triangle.2.circlepath")
                        .fontWeight(.semibold)
                    Spacer()
                    Text("返工 1 / 1").foregroundStyle(p.muted).font(.caption)
                }
                HStack(spacing: 10) {
                    version(prior, text: "首轮失败")
                    Image(systemName: "arrow.right").foregroundStyle(p.muted)
                    version(current, text: current.passed == true ? "复验通过" : current.passed == false ? "复验失败" : "等待复验")
                }
                if let reason = run.live?.diagnosis {
                    Text(reason).font(.callout).foregroundStyle(p.muted)
                }
                let locked = (run.live?.frozen.keys.sorted() ?? []).filter {
                    prior.files[$0] != nil && prior.files[$0] == current.files[$0]
                }
                if !locked.isEmpty {
                    Label("测试未变更 · " + locked.joined(separator: "、"), systemImage: "lock")
                        .font(.caption).foregroundStyle(p.muted)
                }
                if current.passed == false {
                    Text("已达自动返工上限，保留两个候选供人工排查。").foregroundStyle(p.warning)
                }
            }.padding(14).inkSurface(12)
        }
    }

    private func version(_ c: ProjectRun.Candidate, text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(text).fontWeight(.medium).foregroundStyle(c.passed == false ? p.warning : p.accent)
            Text("v\(c.plan) · " + c.digest.prefix(8)).font(.caption.monospaced()).foregroundStyle(p.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
