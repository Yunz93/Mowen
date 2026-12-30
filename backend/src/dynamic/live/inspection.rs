// SPDX-License-Identifier: MPL-2.0
//! A read-only review may run alongside the author's next request. Results
//! remain drafts until the review clears or a concrete question is resolved.
use super::*;

#[derive(Clone, Serialize, Deserialize)]
pub(super) struct Inspection {
    pub version: u32,
    pub snapshot: String,
    reviewer: Uuid,
    pub(super) attempt: Option<Uuid>,
    pub(super) feedback: Option<Feedback>,
}
#[derive(Clone, Deserialize, Serialize)]
#[serde(tag = "kind", rename_all = "camelCase", deny_unknown_fields)]
pub(in crate::groups::dynamic) enum Feedback {
    Clear,
    Ask { excerpt: String, text: String },
    Unavailable,
}
impl ProjectRun {
    // Recover persisted pre-v0.10 questions which quoted the approved interface
    // rather than the draft. Never promote a draft to a delivery.
    pub(in crate::groups::dynamic) fn resume_review(&mut self) -> Result<()> {
        for i in 0..self.tasks.len() {
            let task = &self.tasks[i];
            if !matches!(task.state.as_str(), "failed" | "held")
                || task.error.as_deref() != Some(BAD_ACTION)
            {
                continue;
            }
            if self
                .live
                .coordination
                .inspections
                .get(&task.spec.id)
                .is_some_and(|x| {
                    x.version == task.version && matches!(x.feedback, Some(Feedback::Ask { .. }))
                })
            {
                self.stage_inspection(i, "")?;
                self.tasks[i].error = None;
            }
        }
        Ok(())
    }
    pub(in crate::groups::dynamic) fn reset_inspections(&mut self) {
        for x in self.live.coordination.inspections.values_mut() {
            if x.feedback.is_none() {
                x.attempt = None;
            }
        }
    }
    pub(super) fn publish(
        &mut self,
        i: usize,
        actor: Uuid,
        draft: String,
        reason: String,
        handoff: bool,
        inspect: Option<String>,
    ) -> Result<()> {
        let t = &self.tasks[i];
        let review = if let Some(name) = inspect {
            let reviewer = self
                .bots
                .iter()
                .find(|b| {
                    b.name == name
                        && b.id != actor
                        && b.capacity() > 0
                        && !self.away.contains(&b.id)
                })
                .ok_or(BAD_ACTION)?;
            if handoff
                || self.requests + 5 > 30
                || !self.tasks.iter().any(|x| {
                    x.owner == Some(reviewer.id)
                        && x.spec.independent
                        && x.spec.deps.contains(&t.spec.id)
                })
            {
                return Err(BAD_ACTION);
            }
            Some((
                t.spec.id.clone(),
                Inspection {
                    version: t.version,
                    snapshot: draft.clone(),
                    reviewer: reviewer.id,
                    attempt: None,
                    feedback: None,
                },
            ))
        } else {
            None
        };
        self.record_checkpoint(i, actor, draft, reason, handoff)?;
        if let Some((id, review)) = review {
            self.note(
                Some(actor),
                format!(
                    "{id} · 已邀请 {} 提前核对接口，开发继续",
                    self.bot(review.reviewer)?.name
                ),
            );
            self.live.coordination.inspections.insert(id, review);
        }
        Ok(())
    }
    pub(super) fn inspect_queue(
        &mut self,
        access: &Access,
        loads: &mut HashMap<Uuid, usize>,
        count: &mut usize,
        jobs: &mut Vec<Option<Uuid>>,
    ) -> Result<()> {
        for key in self
            .live
            .coordination
            .inspections
            .keys()
            .cloned()
            .collect::<Vec<_>>()
        {
            if *count >= 2 {
                break;
            }
            let entry = &self.live.coordination.inspections[&key];
            if entry.attempt.is_some() || entry.feedback.is_some() {
                continue;
            }
            let Some(i) = self.tasks.iter().position(|t| {
                t.spec.id == key
                    && t.version == entry.version
                    && matches!(t.state.as_str(), "waiting" | "active" | "screening")
            }) else {
                continue;
            };
            let actor = entry.reviewer;
            if !access.keys.contains_key(&actor) || self.away.contains(&actor) {
                self.live
                    .coordination
                    .inspections
                    .get_mut(&key)
                    .unwrap()
                    .feedback = Some(Feedback::Unavailable);
                self.tasks[i].state = "held".into();
                self.tasks[i].error = Some("复核人不可用，请恢复接单后重试。".into());
                continue;
            }
            if loads.get(&actor).copied().unwrap_or(0) >= self.bot(actor)?.capacity() {
                continue;
            }
            self.charge(1, 0)?;
            let id = Uuid::new_v4();
            self.live
                .coordination
                .inspections
                .get_mut(&key)
                .unwrap()
                .attempt = Some(id);
            self.attempts.push(Attempt {
                id,
                task: key,
                kind: "inspect".into(),
                owner: actor,
                version: self.tasks[i].version,
                plan: self.plan,
                start: model::now(),
                end: None,
                error: None,
                folder: None,
            });
            jobs.push(Some(id));
            *count += 1;
            *loads.entry(actor).or_default() += 1;
        }
        Ok(())
    }
    pub(super) async fn inspect_draft(
        &self,
        c: &Context,
        i: usize,
        actor: &Bot,
    ) -> Result<Outcome> {
        let t = &self.tasks[i];
        let item = self
            .live
            .coordination
            .inspections
            .get(&t.spec.id)
            .filter(|q| q.reviewer == actor.id && q.version == t.version)
            .ok_or(STALE)?;
        let data =
            json!({"acceptance":t.spec.check,"interface":t.spec.instruction,"draft":item.snapshot});
        let request=c.ask(actor,"project-inspect",r#"独立只读核对接口草稿与验收约定。若无实质冲突只返回 {"kind":"clear"}。发现反例才向作者提问，返回 {"kind":"ask","excerpt":"draft、interface 或 acceptance 中逐字连续的最小片段，不超过 600 个字符","text":"具体反例、预期和你的问题"}，不得复述无关内容。"#,data.to_string());
        let body = tokio::time::timeout(std::time::Duration::from_secs(90), request)
            .await
            .map_err(|_| OFFLINE)??;
        Ok(Outcome::Inspection(
            serde_json::from_str(&body).map_err(|_| BAD_ACTION)?,
        ))
    }
    pub(super) fn finish_inspection(&mut self, a: &Attempt, out: Result<Outcome>) {
        let Some(i) = self
            .tasks
            .iter()
            .position(|t| t.spec.id == a.task && t.version == a.version)
        else {
            return;
        };
        let Some(x) = self
            .live
            .coordination
            .inspections
            .get_mut(&a.task)
            .filter(|x| x.attempt == Some(a.id))
        else {
            return;
        };
        let task = &self.tasks[i];
        let bad_proof = matches!(&out,Ok(Outcome::Inspection(Feedback::Ask{excerpt,text})) if
            !valid_text(excerpt,600) || !valid_text(text,1200) || !(x.snapshot.contains(excerpt) || task.spec.instruction.contains(excerpt) || task.spec.check.contains(excerpt)));
        if bad_proof || matches!(out, Err(BAD_ACTION)) {
            let retried = self.attempts.iter().any(|old| {
                old.kind == "inspect"
                    && old.task == a.task
                    && old.version == a.version
                    && old.error.as_deref() == Some(recovery::FORMAT)
            });
            if let Some(entry) = self.attempts.iter_mut().find(|x| x.id == a.id) {
                entry.error = Some(recovery::FORMAT.into())
            }
            if !retried && self.requests + 4 < 30 {
                x.attempt = None;
                self.note(
                    Some(a.owner),
                    format!("{} · 复核引用无效，请复核人重新核对一次。", a.task),
                );
                return;
            }
            x.feedback = Some(Feedback::Unavailable);
        } else {
            x.feedback = Some(match out {
                Ok(Outcome::Inspection(feedback)) => feedback,
                _ => Feedback::Unavailable,
            });
        }
        if self.tasks[i].state == "screening" {
            self.tasks[i].state = "waiting".into();
            if let Err(e) = self.stage_inspection(i, "") {
                self.tasks[i].state = "held".into();
                self.tasks[i].error = Some(e.into());
            }
        }
    }
    pub(super) fn stage_inspection(&mut self, i: usize, body: &str) -> Result<bool> {
        let t = &self.tasks[i];
        let key = t.spec.id.clone();
        let Some(x) = self
            .live
            .coordination
            .inspections
            .get(&key)
            .filter(|x| x.version == t.version)
        else {
            return Ok(false);
        };
        if !body.is_empty() && !matches!(x.feedback, Some(Feedback::Clear)) {
            let draft = self.live.coordination.drafts.get_mut(&key).ok_or(STALE)?;
            draft.draft = body.into();
        }
        match x.feedback.clone() {
            None => {
                self.tasks[i].state = "screening".into();
                Ok(true)
            }
            Some(Feedback::Clear) => {
                self.live.coordination.inspections.remove(&key);
                self.note(None, format!("{key} · 草稿复核未发现分歧"));
                Ok(false)
            }
            Some(Feedback::Unavailable) => {
                self.tasks[i].state = "held".into();
                self.tasks[i].error = Some("复核中断，请重新评估。".into());
                Ok(true)
            }
            Some(Feedback::Ask { excerpt, text }) => {
                let author = self.bot(t.owner.ok_or(STALE)?)?.name.clone();
                let attempt = self
                    .attempts
                    .iter()
                    .find(|a| Some(a.id) == x.attempt)
                    .ok_or(STALE)?
                    .clone();
                let source = if x.snapshot.contains(&excerpt) {
                    "draft"
                } else if t.spec.instruction.contains(&excerpt) {
                    "instruction"
                } else {
                    "acceptance"
                };
                self.apply_live(
                    i,
                    &attempt,
                    Outcome::Consult(author, text, source.into(), excerpt, false),
                )?;
                self.live.coordination.inspections.remove(&key);
                Ok(true)
            }
        }
    }
}
