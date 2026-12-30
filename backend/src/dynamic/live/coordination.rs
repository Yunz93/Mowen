// SPDX-License-Identifier: MPL-2.0
use super::*;
pub(super) const RULES: &str = r#"先对照任务验收条件检查直接依赖、决议和失败记录。存在新反例或跨模块歧义时自行选择责任人，优先单独返回 {"kind":"consult","to":"成员原名","source":"直接依赖任务编号或 failure","excerpt":"原文中的最小连续片段","text":"预期与实际、你的建议和待核实问题","review":false}。无需问题时不聊天。没有新证据不要重复咨询。对需跨人复核的接口，可在交付前返回一次 {"kind":"checkpoint","draft":"当前文件草稿","reason":"已完成接口与剩余工作","handoff":false}；遇到本人无法继续的实施问题可将 handoff 设为 true 请求交接。若 inspectors 有独立下游测试负责人且需提前核对，checkpoint 可加 inspect 为该成员原名，授权其只读复核草稿；交接时不可并用。收到 checkpoint 后接续，不重复发布。落实 decisions 时首行用 {"kind":"deliver","receipts":[{"id":"决议 UUID","excerpt":"本次交付中落实该决议的精确连续片段","test":"可选，实际断言中打印的用例名称"}]}，次行起完整文件。不得捏造测试结果。"#;

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub(in crate::groups::dynamic) struct Coordination {
    pub(super) inspections: BTreeMap<String, super::inspection::Inspection>,
    pub(super) risks: BTreeMap<String, Risk>,
    pub(super) drafts: BTreeMap<String, Draft>,
}
#[derive(Clone, Serialize, Deserialize)]
pub(super) struct Risk {
    owner: Uuid,
    version: u32,
    pub recovered: bool,
    candidates: Vec<Uuid>,
    selected: Option<Uuid>,
    reason: String,
    at: f64,
    evaluated: bool,
}
#[derive(Clone, Serialize, Deserialize)]
pub(super) struct Draft {
    pub version: u32,
    author: Uuid,
    pub draft: String,
    pub reason: String,
}
#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(in crate::groups::dynamic) struct Receipt {
    id: Uuid,
    excerpt: String,
    test: Option<String>,
    #[serde(default)]
    task: String,
    #[serde(default)]
    version: u32,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Header {
    kind: String,
    receipts: Vec<Receipt>,
}

pub(super) fn envelope(raw: &str, schema: u8) -> Result<(String, Vec<Receipt>)> {
    if let (8, Some((head, body))) = (schema, raw.split_once('\n')) {
        if let Ok(h) = serde_json::from_str::<Header>(head) {
            if h.kind != "deliver" || h.receipts.len() > 12 {
                return Err(BAD_ACTION);
            }
            return Ok((format!("{{\"kind\":\"deliver\"}}\n{body}"), h.receipts));
        }
    }
    Ok((raw.into(), vec![]))
}
impl ProjectRun {
    pub(super) fn checkpoint(&self, t: &Task) -> Option<&Draft> {
        self.live
            .coordination
            .drafts
            .get(&t.spec.id)
            .filter(|d| d.version == t.version)
    }
    pub(super) fn record_checkpoint(
        &mut self,
        i: usize,
        author: Uuid,
        draft: String,
        reason: String,
        handoff: bool,
    ) -> Result<()> {
        let t = &self.tasks[i];
        if self.schema != 8
            || self.checkpoint(t).is_some()
            || !valid_text(&draft, 32000)
            || draft.contains('\0')
            || !valid_text(&reason, 600)
            || self.requests >= 29
        {
            return Err(BAD_ACTION);
        }
        let id = t.spec.id.clone();
        self.live.coordination.drafts.insert(
            id.clone(),
            Draft {
                version: t.version,
                author,
                draft,
                reason: reason.clone(),
            },
        );
        let t = &mut self.tasks[i];
        t.state = if handoff { "routing" } else { "waiting" }.into();
        if handoff {
            t.error = Some(reason.clone());
        }
        self.note(
            Some(author),
            format!(
                "{id} · {} · {reason}",
                if handoff {
                    "请求交接，已保留草稿"
                } else {
                    "已保存检查点"
                }
            ),
        );
        Ok(())
    }
    pub(super) fn proof(&self, i: usize, source: &str, excerpt: &str) -> Result<(String, String)> {
        if !valid_text(excerpt, 600) {
            return Err(BAD_ACTION);
        }
        let t = &self.tasks[i];
        let text = if source == "draft" {
            self.live
                .coordination
                .inspections
                .get(&t.spec.id)
                .filter(|x| x.version == t.version)
                .map(|x| &x.snapshot)
        } else if source == "instruction" || source == "acceptance" {
            Some(if source == "instruction" {
                &t.spec.instruction
            } else {
                &t.spec.check
            })
        } else if source == "failure" && self.repair {
            self.candidates.last().and_then(Candidate::feedback)
        } else {
            self.tasks
                .iter()
                .find(|d| {
                    d.spec.id == source && t.spec.deps.contains(&d.spec.id) && d.state == "done"
                })
                .and_then(|d| d.result.as_ref())
        }
        .ok_or(BAD_ACTION)?;
        if !text.contains(excerpt) {
            return Err(BAD_ACTION);
        }
        Ok((
            workspace::digest(&(source, excerpt.split_whitespace().collect::<String>()))?,
            format!(
                "{} · {excerpt}",
                match source {
                    "instruction" => "任务说明",
                    "acceptance" => "验收条件",
                    "draft" => "接口草稿",
                    _ => source,
                }
            ),
        ))
    }
    // The lead may audit delivery without receiving private peer messages.
    pub(in crate::groups::dynamic) fn review_threads(&self, candidate: &Candidate) -> Vec<Value> {
        let current = |id: &str, version| {
            self.tasks
                .iter()
                .any(|t| t.spec.id == id && t.version == version && t.state == "done")
        };
        let name = |id| self.bot(id).map(|b| b.name.as_str()).unwrap_or("未知成员");
        self.live
            .threads
            .iter()
            .filter(|q| current(&q.task, q.version))
            .map(|q| {
                let applied = q
                    .receipts
                    .iter()
                    .chain(q.applied.iter())
                    .filter(|r| current(&r.task, r.version))
                    .map(|r| r.task.as_str())
                    .collect::<std::collections::BTreeSet<_>>();
                let verified = candidate.passed == Some(true)
                    && q.verified.as_ref() == Some(&candidate.digest)
                    && q.applied
                        .as_ref()
                        .is_some_and(|r| current(&r.task, r.version));
                json!({"task":q.task,"from":name(q.from),"to":name(q.to),
                    "answered":q.answer.is_some(),"appliedTasks":applied,"verified":verified})
            })
            .collect()
    }

    pub(super) fn apply_receipts(&mut self, i: usize, body: &str, list: &[Receipt]) -> Result<()> {
        let t = &self.tasks[i];
        let mut used = HashSet::new();
        for r in list {
            if !used.insert(r.id)
                || !valid_text(&r.excerpt, 400)
                || !body.contains(&r.excerpt)
                || r.test
                    .as_ref()
                    .is_some_and(|v| !valid_text(v, 128) || v.contains('\n'))
            {
                return Err(BAD_ACTION);
            }
            if !self.live.threads.iter().any(|q| {
                q.id == r.id
                    && q.answer.is_some()
                    && (q.task == t.spec.id && q.version == t.version
                        || q.shared.contains(&t.spec.id)
                            && self
                                .tasks
                                .iter()
                                .any(|d| d.spec.id == q.task && d.version == q.version))
            }) {
                return Err(STALE);
            }
        }
        for r in list {
            let q = self
                .live
                .threads
                .iter_mut()
                .find(|q| q.id == r.id)
                .ok_or(STALE)?;
            let mut record = r.clone();
            record.task = t.spec.id.clone();
            record.version = t.version;
            q.adopted = true;
            q.receipts.retain(|other| other.task != record.task);
            q.receipts.push(record.clone());
            if q.applied
                .as_ref()
                .is_none_or(|a| a.task == record.task || a.test.is_none())
                || record.test.is_some()
            {
                q.applied = Some(record);
                q.verified = None;
            }
        }
        Ok(())
    }
    pub(in crate::groups::dynamic) fn verify_receipts(&mut self, names: &HashSet<String>) {
        let Some(c) = self
            .candidates
            .last()
            .filter(|c| c.plan == self.plan && c.passed == Some(true))
        else {
            return;
        };
        for q in &mut self.live.threads {
            if let Some(r) = &q.applied {
                if r.test.as_ref().is_some_and(|n| names.contains(n))
                    && self.tasks.iter().any(|t| {
                        t.spec.id == r.task
                            && t.version == r.version
                            && self.live.frozen.contains_key(&t.spec.path)
                            && t.result.as_ref().is_some_and(|b| {
                                b.contains(&r.excerpt)
                                    && r.test.as_ref().is_some_and(|name| b.contains(name))
                            })
                    })
                    && self
                        .tasks
                        .iter()
                        .any(|t| t.spec.id == q.task && t.version == q.version)
                {
                    q.verified = Some(c.digest.clone())
                }
            }
        }
    }
    // Risk discovery must also run when both worker slots are occupied.
    pub(super) fn forecast(
        &mut self,
        access: &Access,
        loads: &mut HashMap<Uuid, usize>,
        count: &mut usize,
        jobs: &mut Vec<Option<Uuid>>,
    ) -> Result<()> {
        let mut messages = vec![];
        for t in &self.tasks {
            let owner = t.owner.ok_or(STALE)?;
            let id = &t.spec.id;
            if t.state == "done" {
                self.live.coordination.risks.remove(id);
                continue;
            }
            if !self.away.contains(&owner) && access.keys.contains_key(&owner) {
                if let Some(r) = self.live.coordination.risks.get_mut(id) {
                    if !r.recovered {
                        r.recovered = true;
                        r.selected = None;
                        r.reason = "负责人已恢复，预选已撤回".into();
                        messages.push(format!("{id} · {}", r.reason));
                    }
                }
                continue;
            }
            let candidates = self
                .bots
                .iter()
                .filter(|b| self.eligible(t, b) && access.keys.contains_key(&b.id))
                .map(|b| b.id)
                .collect::<Vec<_>>();
            let active = t.state == "active";
            let risk = self
                .live
                .coordination
                .risks
                .entry(id.clone())
                .or_insert_with(|| Risk {
                    owner,
                    version: 0,
                    recovered: true,
                    candidates: vec![],
                    selected: None,
                    reason: String::new(),
                    at: 0.,
                    evaluated: false,
                });
            if risk.recovered
                || risk.owner != owner
                || risk.version != t.version
                || risk.candidates != candidates
            {
                let reason = if active {
                    "当前步骤继续，下一安全点重新评估"
                } else if t.locked {
                    "负责人已锁定"
                } else if candidates.is_empty() {
                    "暂无合格候选"
                } else {
                    "主理人排队评估，原分工保持不变"
                };
                *risk = Risk {
                    owner,
                    version: t.version,
                    recovered: false,
                    candidates,
                    selected: None,
                    reason: reason.into(),
                    at: model::now(),
                    evaluated: false,
                };
                messages.push(format!("{id} · 发现接单风险，{reason}"));
            }
        }
        for m in messages {
            self.note(None, m)
        }
        if *count >= 2
            || self.requests + 4 >= 30
            || self.away.contains(&self.lead)
            || !access.keys.contains_key(&self.lead)
            || loads.get(&self.lead).copied().unwrap_or(0) >= self.bot(self.lead)?.capacity()
            || self.tasks.iter().any(|t| t.state == "asking")
        {
            return Ok(());
        }
        let Some(t) = self.tasks.iter().find(|t| {
            t.state == "waiting"
                && !t.locked
                && !t.moved
                && self.moves < 2
                && self
                    .live
                    .coordination
                    .risks
                    .get(&t.spec.id)
                    .is_some_and(|r| !r.recovered && !r.evaluated && !r.candidates.is_empty())
                && t.spec.deps.iter().any(|id| {
                    self.tasks
                        .iter()
                        .any(|d| &d.spec.id == id && d.state != "done")
                })
        }) else {
            return Ok(());
        };
        let id = Uuid::new_v4();
        let task = t.spec.id.clone();
        let version = t.version;
        self.live
            .coordination
            .risks
            .get_mut(&task)
            .ok_or(STALE)?
            .evaluated = true;
        self.charge(1, 0)?;
        self.attempts.push(Attempt {
            id,
            task,
            kind: "forecast".into(),
            owner: self.lead,
            version,
            plan: self.plan,
            start: model::now(),
            end: None,
            error: None,
            folder: None,
        });
        jobs.push(Some(id));
        *count += 1;
        *loads.entry(self.lead).or_default() += 1;
        Ok(())
    }
    pub(super) fn finish_forecast(&mut self, a: &Attempt, result: Result<Outcome>) {
        let Some(r) = self.live.coordination.risks.get_mut(&a.task) else {
            return;
        };
        if r.recovered || r.version != a.version || r.at > a.start {
            return;
        }
        if let Ok(Outcome::Decision(kind, name, reason)) = result {
            if kind == "reassign" {
                r.selected = self
                    .bots
                    .iter()
                    .find(|b| Some(&b.name) == name.as_ref() && r.candidates.contains(&b.id))
                    .map(|b| b.id);
            }
            r.reason = reason;
        } else {
            r.reason = "预评估未返回有效建议，就绪后重新核对".into();
        }
        let msg = format!(
            "{} · {}，尚未改派。{}",
            a.task,
            r.selected
                .and_then(|id| self.bots.iter().find(|b| b.id == id))
                .map_or("等待依赖".into(), |b| format!("预选 {}", b.name)),
            r.reason
        );
        self.note(Some(self.lead), msg);
    }
}
