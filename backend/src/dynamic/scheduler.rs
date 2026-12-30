// SPDX-License-Identifier: MPL-2.0
use super::*;

impl Backend {
    pub(super) fn loads(&self, id: Uuid) -> HashMap<Uuid, usize> {
        let mut busy = HashMap::new();
        for r in self
            .library
            .chats
            .iter()
            .filter(|c| c.id != id)
            .filter_map(|c| c.group.as_ref()?.projects.last())
        {
            for a in r.attempts.iter().filter(|a| a.end.is_none()) {
                *busy.entry(a.owner).or_default() += 1
            }
        }
        busy
    }
}
impl ProjectRun {
    pub(super) fn charge(&mut self, calls: u32, tools: u32) -> Result<()> {
        if self.requests + calls > 30 || self.tools + tools > 60 {
            return Err(LIMIT);
        }
        self.requests += calls;
        self.tools += tools;
        Ok(())
    }
    pub(super) fn reserve(&mut self, keys: &Keys, mut busy: HashMap<Uuid, usize>) -> Result<()> {
        if !matches!(self.phase.as_str(), "prepare" | "planning")
            && self.approved != Some(self.plan)
        {
            return Err(STALE);
        }
        match self.phase.as_str() {
            "prepare" | "testing" | "checking" | "assemble" => self.charge(0, 1),
            "planning" | "reviewing" | "diagnosing" => {
                let speaker = if self.phase == "planning" {
                    self.speaker()
                } else {
                    self.lead
                };
                if self.schema == 6
                    && (self.speeches.values().map(|x| *x as usize).sum::<usize>() >= 12
                        || self.speeches.get(&speaker).copied().unwrap_or(0) >= 3)
                    || self.requests >= 30
                {
                    if self.phase == "reviewing" {
                        self.note(None, "发言额度已用完，保留证据并转人工审查。");
                        self.phase = "ready".into();
                        return Ok(());
                    }
                    return Err(LIMIT);
                }
                if !keys.contains_key(&speaker) {
                    return Err(MISSING);
                }
                self.charge(1, 0)?;
                if self.schema == 6 {
                    *self.speeches.entry(speaker).or_default() += 1;
                } else if !self.questions.is_empty() {
                    self.speak(speaker)?
                }
                Ok(())
            }
            "working" => {
                self.validate_graph()?;
                if self.tasks.iter().all(|t| t.state == "done") {
                    self.phase = "assemble".into();
                    return self.charge(0, 1);
                }
                let mut picks = vec![];
                for i in 0..self.tasks.len() {
                    let t = &self.tasks[i];
                    if t.state != "waiting"
                        || !t.spec.deps.iter().all(|d| {
                            self.tasks
                                .iter()
                                .any(|a| &a.spec.id == d && a.state == "done")
                        })
                    {
                        continue;
                    }
                    let mut id = t.owner.ok_or(INVALID_PLAN)?;
                    let b = self.bot(id)?;
                    let free = |b: &Bot| {
                        !self.away.contains(&b.id)
                            && keys.contains_key(&b.id)
                            && busy.get(&b.id).copied().unwrap_or_default() < b.capacity()
                    };
                    if !free(b) {
                        let Some(other) = t.backup else { continue };
                        let candidate = self.bot(other)?;
                        if !self.auto
                            || self.moves >= 2
                            || t.moved
                            || t.locked
                            || !free(candidate)
                            || b.service.endpoint != candidate.service.endpoint
                            || b.service.catalog.as_ref().map(|c| &c.provider)
                                != candidate.service.catalog.as_ref().map(|c| &c.provider)
                        {
                            continue;
                        }
                        let msg = format!(
                            "{} · {} 暂不可用，已由获准候补 {} 接手。",
                            t.spec.id, b.name, candidate.name
                        );
                        self.history.push(Revision {
                            materials: None,
                            plan: self.plan,
                            goal: self.goal.clone(),
                            tasks: self.tasks.clone(),
                            summary: self.summary.clone(),
                        });
                        self.moves += 1;
                        self.plan += 1;
                        self.approved = Some(self.plan);
                        let t = &mut self.tasks[i];
                        t.owner = Some(other);
                        t.moved = true;
                        t.backup = None;
                        t.version += 1;
                        t.reason = "获准的同范围候补接手".into();
                        self.note(None, msg);
                        id = other;
                    }
                    *busy.entry(id).or_default() += 1;
                    picks.push((i, id));
                    if picks.len() == 2 {
                        break;
                    }
                }
                if picks.is_empty() {
                    return Err(if self.tasks.iter().any(|t| t.state == "failed") {
                        "部分任务失败。请查看原因，改派或返工。"
                    } else {
                        "负责人忙碌或模型未连接，请调整负责人或稍后继续。"
                    });
                }
                let calls = picks
                    .iter()
                    .filter(|(i, _)| matches!(self.tasks[*i].spec.op.as_str(), "write" | "content"))
                    .count();
                let tools = picks
                    .iter()
                    .filter(|(i, _)| self.tasks[*i].spec.op != "content")
                    .count();
                self.charge(calls as u32, tools as u32)?;
                for (i, owner) in picks {
                    let t = &mut self.tasks[i];
                    let id = Uuid::new_v4();
                    t.attempt = Some(id);
                    t.state = "active".into();
                    self.attempts.push(Attempt {
                        kind: String::new(),
                        id,
                        owner,
                        version: t.version,
                        task: t.spec.id.clone(),
                        plan: self.plan,
                        start: model::now(),
                        end: None,
                        folder: None,
                        error: None,
                    });
                }
                Ok(())
            }
            _ => Err(STALE),
        }
    }
    pub(super) async fn execute_one(
        &self,
        ctx: &Context,
        i: usize,
    ) -> Result<(String, Option<String>)> {
        let t = &self.tasks[i];
        let s = &t.spec;
        let b = self.bot(t.owner.ok_or(INVALID_PLAN)?)?;
        let text = match s.op.as_str() {
            "delete" => String::new(),
            "rename" => self.input.files.get(&s.source).ok_or(STALE)?.clone(),
            _ => {
                let deps = self
                    .tasks
                    .iter()
                    .filter(|d| s.deps.contains(&d.spec.id))
                    .map(|d| json!({"title":d.spec.title,"path":d.spec.path,"result":d.result}))
                    .collect::<Vec<_>>();
                let feedback = if self.repair {
                    self.candidates
                        .last()
                        .filter(|c| c.passed == Some(false))
                        .map(|c| c.log.chars().take(1600).collect::<String>())
                } else {
                    None
                };
                let previous = self
                    .history
                    .iter()
                    .rev()
                    .flat_map(|h| &h.tasks)
                    .find(|old| old.spec == *s && old.owner == t.owner && old.result.is_some())
                    .and_then(|old| old.result.as_ref());
                let prompt = json!({"goal":self.goal,"contract":self.summary,"task":s,"inputs":self.input.files,"dependencies":deps,"failure":feedback,"previous":previous});
                let rule = if s.op == "content" {
                    "只交付本任务要求的最终内容。使用中文，明确不能验证的事项。"
                } else {
                    "只返回这个文件的完整可用新正文，保留必要的原始内容。不要解释或 Markdown 围栏。不要请求外部资源。"
                };
                let answer = ctx.ask(b, "project-work", rule, prompt.to_string()).await?;
                if answer.trim().is_empty() || answer.contains('\0') {
                    return Err(INVALID_PLAN);
                }
                answer
            }
        };
        if s.op == "content" {
            return Ok((text, None));
        }
        let mut files = BTreeMap::new();
        let mut deleted = vec![];
        if s.op != "delete" {
            files.insert(s.path.clone(), text.clone());
        }
        if s.op == "delete" {
            deleted.push(s.path.clone())
        }
        if s.op == "rename" {
            deleted.push(s.source.clone())
        }
        let folder = self
            .deliver(&ctx.root, &files, &deleted, "Attempts")
            .await?;
        Ok((text, Some(folder)))
    }
    pub(super) async fn step(&mut self, ctx: &Context) -> Result<()> {
        if self.phase != "prepare" {
            self.input.check().await?
        }
        match self.phase.as_str() {
            "prepare" => {
                self.input.capture().await?;
                if self.schema == 8 {
                    self.live.environment = Some(recovery::environment().await);
                }
                self.phase = "planning".into();
            }
            "planning" => self.plan_step(ctx).await?,
            "working" => {
                let picks = self
                    .tasks
                    .iter()
                    .enumerate()
                    .filter(|(_, t)| t.state == "active")
                    .map(|(i, _)| i)
                    .collect::<Vec<_>>();
                let results = match picks.as_slice() {
                    [i] => vec![self.execute_one(ctx, *i).await],
                    [i, j] => {
                        let (a, b) =
                            tokio::join!(self.execute_one(ctx, *i), self.execute_one(ctx, *j));
                        vec![a, b]
                    }
                    _ => return Err(STALE),
                };
                for (i, result) in picks.into_iter().zip(results) {
                    let t = &mut self.tasks[i];
                    let a = self
                        .attempts
                        .iter_mut()
                        .find(|a| {
                            Some(a.id) == t.attempt && a.version == t.version && a.end.is_none()
                        })
                        .ok_or(STALE)?;
                    a.end = Some(model::now());
                    let msg = match result {
                        Ok((text, folder)) => {
                            t.result = Some(text);
                            t.folder = folder.clone();
                            a.folder = folder;
                            t.state = "done".into();
                            format!("{} · 已交付 {}", t.spec.id, t.spec.title)
                        }
                        Err(e) => {
                            t.error = Some(e.into());
                            a.error = t.error.clone();
                            t.state = "failed".into();
                            format!("{} · {e}", t.spec.id)
                        }
                    };
                    let owner = t.owner;
                    self.note(owner, msg);
                }
            }
            "assemble" if self.schema >= 7 => {
                self.assemble(&ctx.root).await?;
                self.start_checks()?
            }
            "testing" if self.schema >= 7 => self.test_live().await?,
            "diagnosing" => self.diagnose(ctx).await?,
            "assemble" => self.assemble(&ctx.root).await?,
            "testing" => self.run_test().await?,
            "reviewing" => {
                self.verify().await?;
                let c = self.candidates.last().ok_or(STALE)?;
                let data = self.review_data(c);
                let mut rules = String::from("只根据本候选证据给出中文审查结论、风险、待人工确认项。按 bytes 核对完整文件字节数，truncated 表示正文仅摘录。协作只附定向沟通的参与者和状态，区分已答复、已落实和已验证，不推断答复内容。未执行的验证须明示，不能代用户验收。限 300 字。");
                if self.schema == 8 {
                    rules.push_str(r#"只返回 JSON {"verdict":"review","summary":"中文结论"}。存在已确认的未达标项时 verdict 必须为 "changes"，指出任务编号、证据与要求；仅有人工待核项用 "review"。"#);
                }
                let answer = ctx
                    .ask(
                        self.bot(self.lead)?,
                        "project-review",
                        &rules,
                        data.to_string(),
                    )
                    .await?;
                self.verify().await?;
                self.finish_review(answer);
            }
            "checking" => {
                self.verify().await?;
                if self
                    .candidates
                    .last()
                    .is_none_or(|c| c.passed == Some(false))
                {
                    return Err(STALE);
                }
                self.phase = "accepted".into();
                self.note(None, "已人工验收本版，未写回或发布。")
            }
            _ => return Err(STALE),
        }
        Ok(())
    }
}
