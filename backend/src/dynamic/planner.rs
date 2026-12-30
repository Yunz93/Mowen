// SPDX-License-Identifier: MPL-2.0
use super::*;

const RULES: &str = r#"你是本次项目主理人。按真实目标和成员专长自主拆解，禁止固定团队规模、技术栈和文件。只返回一个严格 JSON 对象。
{"kind":"proposePlan","summary":"中文说明目标、假设、执行次序和验收覆盖","test":"","tasks":[{"id":"T1","title":"简短任务名称","skill":"需要的能力","owner":"成员原名","backup":null,"reason":"具体匹配理由","instruction":"明确交付内容与接口","deps":[],"op":"content","path":"","source":"","independent":false,"check":"可核验的完成条件"}]}
小任务一项即可。每项一个责任人，允许一人多项或主理人亲自负责。无需全员参与。owner 和 backup 只能是名单中的完整名字，缺少胜任者填 null，说明缺口。按能力、避免领域、负载和是否可接单选择。优先推荐有同等能力且同服务的候补。independent 仅在需要不同负责人独立审查直接依赖时为 true。任务编号 T 加正整数，依赖写编号数组，禁止环或自依赖。成员只能获得直接依赖的产物和获准输入，因此使用已有产物必须声明依赖。尽量少而完整。
op 可为 content 直接交付正文（path 和 source 均为空），write 写入一个完整 UTF-8 文件（path 为相对路径），delete 删除已提供的输入（path），rename 移动已提供的输入（source 为旧路径、path 为新路径）。每个路径只允许一项操作。不得修改未提供的旧文件。需要编写代码时按文件拆分、提供可运行用例。测试任务编写测试文件，不得自称已执行。test 仅填要运行的一个测试文件相对路径（Python unittest 的 test_*.py、Node *.test.mjs 或 *.test.js、Swift *.swift 仅语法检查），无匹配项留空，不填命令。报告方案等纯内容无需测试文件。
修订时返回完整计划，保留无关任务原编号、标题、说明、依赖、路径、负责人、验收条件和锁定项，修改受影响部分。不要在说明中虚构状态。必要时可在计划前向一个不同成员请教一个具体问题，返回 {"kind":"ask","to":"成员原名","text":"问题"}。必须由用户决定时返回 {"kind":"reportBlocker","text":"需要用户回答的问题"}。"#;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Proposed {
    kind: String,
    summary: String,
    #[serde(default)]
    test: String,
    tasks: Vec<ProposedTask>,
}
#[derive(Deserialize)]
struct ProposedTask {
    #[serde(flatten)]
    spec: Spec,
    owner: Option<String>,
    backup: Option<String>,
    reason: String,
}

impl ProjectRun {
    pub(super) fn validate_graph(&self) -> Result<()> {
        let mut ids = HashSet::new();
        let mut files = HashSet::new();
        if self.tasks.is_empty() {
            return Err(INVALID_PLAN);
        }
        for t in &self.tasks {
            let s = &t.spec;
            self.validate_skills(t)?;
            if s.max_bytes
                .is_some_and(|n| self.schema != 8 || s.op != "write" || n == 0)
            {
                return Err(INVALID_PLAN);
            }
            if (!s.steps.is_empty()
                && (self.schema != 8
                    || s.path != self.test
                    || !s.path.ends_with(".swift")
                    || !device::valid(&s.steps)))
                || (!s.cases.is_empty()
                    && (self.schema != 8
                        || !s.path.ends_with("Checks.swift")
                        || s.cases.len() > 64
                        || s.cases
                            .iter()
                            .any(|x| !valid_text(x, 120) || x.chars().any(char::is_control))
                        || s.cases.iter().collect::<HashSet<_>>().len() != s.cases.len()))
            {
                return Err(INVALID_PLAN);
            }
            if !s
                .id
                .strip_prefix('T')
                .and_then(|n| n.parse::<u32>().ok())
                .is_some_and(|n| n > 0)
                || !ids.insert(&s.id)
                || !valid_text(&s.title, 150)
                || !valid_text(&s.skill, 240)
                || !valid_text(&s.check, 1000)
                || !valid_text(&s.instruction, 4000)
                || !valid_text(&t.reason, 1000)
                || s.deps.iter().collect::<HashSet<_>>().len() != s.deps.len()
            {
                return Err(INVALID_PLAN);
            }
            for id in t.owner.into_iter().chain(t.backup) {
                if !self.bot(id)?.allows(s)
                    || s.independent
                        && self
                            .tasks
                            .iter()
                            .any(|d| s.deps.contains(&d.spec.id) && d.owner == Some(id))
                {
                    return Err("负责人不符合能力开关或独立复核要求。");
                }
            }
            if t.owner.is_some() && t.owner == t.backup {
                return Err(INVALID_PLAN);
            }
            self.input.validate_spec(s, &mut files)?;
        }
        // Topological removal also rejects references to unknown nodes.
        let mut done = HashSet::new();
        while done.len() < self.tasks.len() {
            let count = done.len();
            for t in &self.tasks {
                if t.spec.deps.iter().all(|id| done.contains(id)) {
                    done.insert(t.spec.id.clone());
                }
            }
            if done.len() == count {
                return Err("计划存在循环依赖或引用了不存在的任务。");
            }
        }
        if !self.test.is_empty() {
            workspace::command(&self.test)?;
            if !self.tasks.iter().any(|t| {
                t.spec.path == self.test && matches!(t.spec.op.as_str(), "write" | "rename")
            }) && !self.input.files.contains_key(&self.test)
            {
                return Err(INVALID_PLAN);
            }
            if self.tasks.iter().any(|t| {
                t.spec.op == "delete" && t.spec.path == self.test || t.spec.source == self.test
            }) {
                return Err(INVALID_PLAN);
            }
        }
        Ok(())
    }
    fn by_name(&self, n: &str) -> Result<Uuid> {
        self.bots
            .iter()
            .find(|b| b.name == n)
            .map(|b| b.id)
            .ok_or("计划使用了非本群成员。")
    }
    fn install(&mut self, p: Proposed) -> Result<()> {
        if !matches!(p.kind.as_str(), "proposePlan" | "proposeChange")
            || !valid_text(&p.summary, 3000)
        {
            return Err(INVALID_PLAN);
        }
        let mut next = self.clone();
        next.archive();
        next.tasks.clear();
        // An explicit user amendment starts a new approval contract.
        if next.amendment.is_some() {
            next.live.frozen.clear();
        }
        next.summary = p.summary;
        next.test = p.test;
        if let Some(text) = next.amendment.take() {
            next.goal.push_str(&format!("\n补充要求：{text}"))
        }
        let mut modified = HashSet::new();
        for row in p.tasks {
            let owner = row.owner.as_deref().map(|s| self.by_name(s)).transpose()?;
            let backup = row.backup.as_deref().map(|s| self.by_name(s)).transpose()?;
            let mut task = Task {
                spec: row.spec,
                requested_file: None,
                owner,
                backup,
                reason: row.reason,
                version: 1,
                locked: false,
                moved: false,
                state: "waiting".into(),
                attempt: None,
                result: None,
                error: None,
                folder: None,
            };
            if let Some(old) = self.tasks.iter().find(|t| t.spec.id == task.spec.id) {
                if old.locked && old.owner != owner {
                    return Err("计划试图改派已锁定的负责人。");
                }
                task.locked = old.locked;
                task.moved = old.moved;
                if old.spec == task.spec
                    && old.owner == owner
                    && old.size_failure().is_none()
                    && !matches!(
                        old.state.as_str(),
                        "held" | "decision" | "failed" | "routing"
                    )
                {
                    let backup = task.backup;
                    task = old.clone();
                    task.backup = backup;
                } else {
                    task.version = old.version;
                    modified.insert(task.spec.id.clone());
                }
            }
            next.tasks.push(task)
        }
        if self
            .tasks
            .iter()
            .any(|old| old.locked && !next.tasks.iter().any(|t| t.spec.id == old.spec.id))
        {
            return Err("计划遗漏了已锁定的任务。");
        }
        next.validate_graph()?;
        if self.schema == 8 && (self.approved.is_some() || !self.live.changes.is_empty()) {
            let mut changes = self.live.changes.clone();
            if self.test != next.test {
                changes.push(format!("测试入口「{}」→「{}」", self.test, next.test));
            }
            for old in &self.tasks {
                let s = &old.spec;
                let Some(new) = next.tasks.iter().find(|x| x.spec.id == s.id) else {
                    changes.push(format!("移除 {} · {}", s.id, s.title));
                    continue;
                };
                let n = &new.spec;
                if n.path != s.path || n.op != s.op || n.source != s.source {
                    changes.push(format!(
                        "{} 交付路径或操作变更：{} {} → {} {}",
                        s.id, s.op, s.path, n.op, n.path
                    ));
                }
                if n.max_bytes != s.max_bytes {
                    let limit = |x: Option<usize>| {
                        x.map_or("未设置".to_string(), |v| format!("{v} 字节"))
                    };
                    changes.push(format!(
                        "{} 上限 {} → {}",
                        s.id,
                        limit(s.max_bytes),
                        limit(n.max_bytes)
                    ));
                }
                if n.check != s.check {
                    changes.push(format!("{} 验收要求「{}」→「{}」", s.id, s.check, n.check));
                }
                if s.cases != n.cases
                    || n.steps != s.steps
                    || s.independent != n.independent
                    || (s.independent && s.deps != n.deps)
                {
                    changes.push(format!(
                        "{} 独立性、测试用例或交互步骤发生变化，请核对测试计划。",
                        s.id
                    ));
                }
            }
            next.live.changes = changes;
        }
        for id in modified {
            next.invalidate(&id)
        }
        next.phase = "approval".into();
        next.issue = None;
        next.corrected = false;
        let kept = next.tasks.iter().filter(|t| t.state == "done").count();
        next.note(
            Some(next.lead),
            format!(
                "计划 v{} · {} 项任务，保留 {} 项已完成交付。\n{}",
                next.plan,
                next.tasks.len(),
                kept,
                next.summary
            ),
        );
        *self = next;
        Ok(())
    }
    pub(super) fn speaker(&self) -> Uuid {
        self.questions.last().map_or(self.lead, |q| q.to)
    }
    fn receive(&mut self, answer: &str) -> Result<()> {
        let v: Value = serde_json::from_str(answer).map_err(|_| INVALID_PLAN)?;
        let actor = self.speaker();
        let text = v["text"].as_str().unwrap_or_default();
        match v["kind"].as_str() {
            Some("ask" | "requestReview") if valid_text(text, 800) => {
                let to = self.by_name(v["to"].as_str().ok_or(INVALID_PLAN)?)?;
                let normalize = |s: &str| {
                    s.chars()
                        .filter(|c| c.is_alphanumeric())
                        .collect::<String>()
                        .to_lowercase()
                };
                if to == actor
                    || self.bot(to)?.capacity() == 0
                    || self.away.contains(&to)
                    || self.questions.len() >= 3
                    || self.questions.iter().any(|q| q.from == to)
                    || self.events.iter().any(|e| {
                        e.author.is_some()
                            && normalize(&e.text)
                                == normalize(&format!("@{} {text}", self.bot(to).unwrap().name))
                    })
                {
                    return Err("重复或循环追问，已停止。");
                }
                if self.schema >= 7 && self.questions.is_empty() {
                    self.speak(actor)?;
                }
                let q = Question {
                    id: Uuid::new_v4(),
                    from: actor,
                    to,
                    text: text.into(),
                };
                self.note(Some(actor), format!("@{} {text}", self.bot(to)?.name));
                self.questions.push(q);
            }
            Some("reply") if valid_text(text, 1500) => {
                let q = self.questions.last().ok_or(INVALID_PLAN)?;
                if q.to != actor
                    || v["parent"].as_str().and_then(|x| Uuid::parse_str(x).ok()) != Some(q.id)
                    || v["to"] != self.bot(q.from)?.name
                {
                    return Err(INVALID_PLAN);
                }
                self.brief.push(format!("{}\n答：{text}", q.text));
                self.note(Some(actor), format!("@{} {text}", self.bot(q.from)?.name));
                self.questions.pop();
            }
            Some("reportBlocker") if valid_text(text, 1200) => {
                if let Some(text) = self.amendment.take() {
                    self.goal.push_str(&format!("\n补充要求：{text}"));
                }
                self.note(Some(actor), text);
                self.block(text)
            }
            Some("proposePlan" | "proposeChange") if actor == self.lead => {
                self.install(serde_json::from_value(v).map_err(|_| INVALID_PLAN)?)?
            }
            _ => return Err(INVALID_PLAN),
        }
        Ok(())
    }
    pub(super) async fn plan_step(&mut self, c: &Context) -> Result<()> {
        let speaker = self.bot(self.speaker())?;
        let roster=self.bots.iter().map(|b|json!({"name":b.name,"role":b.role,"capability":b.capability,"model":b.service.model,"available":b.capacity()>0&&!self.away.contains(&b.id)&&c.keys.contains_key(&b.id)})).collect::<Vec<_>>();
        let old=self.tasks.iter().map(|t|json!({"task":t.spec,"owner":t.owner.and_then(|id|self.bot(id).ok().map(|b|&b.name)),"locked":t.locked,"state":t.state,"size_failure":t.size_failure()})).collect::<Vec<_>>();
        let (tag, rules, data) = if let Some(q) = self.questions.last() {
            let name = &self.bot(q.from)?.name;
            (
                "project-peer",
                format!(
                    r#"只答复当前问题，返回 JSON {{"kind":"reply","to":"{name}","parent":"{}","text":"中文具体建议"}}。如必须请教尚未参与的专业成员，可改为 {{"kind":"ask","to":"成员原名","text":"具体问题"}}。"#,
                    q.id
                ),
                json!({"goal":self.goal,"question":q.text,"answers":self.brief,"members":roster}),
            )
        } else {
            (
                "project-plan",
                if self.schema >= 7 {
                    format!("{RULES}\n每项可选 use_skills 为从负责人 capability.bindings 中精确选择的技能名称数组，最多三项，无需要时省略。禁止猜测。技能不授予权限。iOS 项目如需自动验收，应提供独立完整 SwiftUI 应用源文件和名为 Checks.swift 的纯 Foundation 业务断言，明确列出断言需链接的业务文件。不要生成构建脚本。")
                } else {
                    RULES.into()
                },
                json!({"goal":self.goal,"lead":speaker.name,"members":roster,"inputs":self.input.files,"discussion":self.brief,"current":old,"amendment":self.amendment,"correction":self.issue,
                "toolsDetected":self.live.environment,"environment":recovery::LIMITS,"diagnosis":self.live.diagnosis}),
            )
        };
        let mut rules = rules;
        if self.schema == 8 && tag == "project-plan" {
            rules.push_str("严格遵守 environment 给出的隔离约束。修复时沿用同一任务编号、文件路径、依赖与负责人，以便接续已授权产物。");
            rules.push_str("当且仅当用户明确限定单个文件的最大字节数时，相关 write 任务附加 max_bytes 正整数（UTF-8 字节数），并让 check 与补充要求中的最新上限一致。不要自行设限。size_failure 表示旧文件已超限，修订时保留原限制和全部验收条件，安排原任务精简。");
            rules.push_str(r#"每项 check 写清具体输入和预期，跨模块的 instruction 说明接口、提供者和使用者。iOS 的 test 指向 App 入口 Swift。为独立测试编写 *Checks.swift，deps 直接列出所需的纯 Foundation 模块任务，cases 为计划中固定的用例名称数组，每条断言成功后逐一打印「通过：用例名」，失败打印原因并非零退出。App 入口任务可带 steps 数组，每项如 {"op":"tap","target":"控件标识"}、{"op":"type","target":"输入框标识","value":"文本"}、{"op":"expect","target":"控件标识","value":"期望的完整标签"}、{"op":"restart"}。至少一次重启并在最后断言，最多 32 步。固定虚构数据。"#)
        }
        let answer = c.ask(speaker, tag, &rules, data.to_string()).await?;
        if let Err(e) = self.receive(&answer) {
            if self.corrected || !self.questions.is_empty() || e.contains("循环追问") {
                return Err(e);
            }
            self.corrected = true;
            self.issue = Some(e.into());
            self.note(None, format!("{e} 仅允许修正一次。"));
        }
        Ok(())
    }
}
