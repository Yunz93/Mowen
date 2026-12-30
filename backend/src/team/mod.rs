// SPDX-License-Identifier: MPL-2.0
use super::*;
use tokio::sync::oneshot;
mod stage;
pub(super) mod workspace;
use std::time::Duration;
use workspace::{Evidence, Tree};

#[derive(Clone, Copy, PartialEq, Serialize, Deserialize, Debug)]
#[serde(rename_all = "lowercase")]
enum Phase {
    Prepare,
    Discuss,
    Approval,
    Build,
    Qa,
    Assemble,
    Authorize,
    Test,
    Failed,
    Repair,
    Review,
    Accept,
    Check,
    Accepted,
    Stopped,
}
use Phase::*;

#[derive(Clone, Serialize, Deserialize)]
struct Entry {
    id: Uuid,
    phase: Phase,
    kind: String,
    text: String,
    speaker: Option<usize>,
    to: Option<usize>,
    parent: Option<Uuid>,
}
#[derive(Clone, Serialize, Deserialize)]
struct Artifact {
    id: Uuid,
    owner: usize,
    text: String,
    tree: Tree,
}
#[derive(Clone, Serialize, Deserialize)]
struct Candidate {
    id: Uuid,
    digest: String,
    tree: Tree,
    artifacts: Vec<Uuid>,
    evidence: Option<Evidence>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Team {
    id: Uuid,
    revision: u32,
    goal: String,
    bots: Vec<Bot>,
    project: Uuid,
    directory: String,
    identity: String,
    base: String,
    phase: Phase,
    paused: bool,
    reason: Option<String>,
    auto: bool,
    repaired: bool,
    requests: u32,
    tools: u32,
    speeches: [u32; 4],
    next: usize,
    entries: Vec<Entry>,
    questions: Vec<Uuid>,
    artifacts: Vec<Artifact>,
    candidates: Vec<Candidate>,
    previous: Option<Phase>,
}
#[derive(Deserialize)]
pub struct Action {
    chat: Uuid,
    run: Uuid,
    event: Uuid,
    revision: u32,
    kind: String,
    targets: Vec<Target>,
    text: Option<String>,
    auto: Option<bool>,
}
const STALE: &str = "协作已更新，请查看当前进度。";
const LIMIT: &str = "已达协作预算，已停止派发。请查看已有记录。";
const TRUST: &str = "请在已信任的本地 Git 主项目中发起协作。";

impl Team {
    pub(super) fn id(&self) -> Uuid {
        self.id
    }
    pub(super) fn valid(&self, project: Option<Uuid>) -> bool {
        self.bots.len() == 4
            && self.next < 4
            && (Some(self.project) == project || (project.is_none() && !self.open()))
            && self.requests <= 30
            && self.tools <= 60
            && self.speeches.iter().all(|n| *n <= 3)
            && self.questions.len() <= 3
            && self.candidates.len() <= 2
            && self
                .entries
                .iter()
                .all(|e| e.speaker.into_iter().chain(e.to).all(|i| i < 4))
            && self.artifacts.iter().all(|a| (1..=3).contains(&a.owner))
            && self.candidates.iter().all(|c| {
                c.artifacts.len() == 3
                    && c.artifacts.iter().enumerate().all(|(i, id)| {
                        self.artifacts
                            .iter()
                            .any(|a| a.id == *id && a.owner == i + 1)
                    })
            })
    }
    pub fn open(&self) -> bool {
        !matches!(self.phase, Stopped | Accepted)
    }
    fn runnable(&self) -> bool {
        matches!(
            self.phase,
            Prepare | Discuss | Build | Qa | Assemble | Test | Repair | Review | Check
        )
    }
    pub fn interrupt(&mut self) {
        if self.runnable() && !self.paused {
            self.block("上次执行中断，请核对范围后继续。");
            self.revision += 1;
        }
    }
    fn note(&mut self, text: &str) {
        self.entries.push(Entry {
            id: Uuid::new_v4(),
            phase: self.phase,
            kind: "status".into(),
            speaker: None,
            to: None,
            parent: None,
            text: text.into(),
        });
    }
    fn block(&mut self, text: &str) {
        self.paused = true;
        self.reason = Some(text.into());
        self.note(text);
    }
    fn reserve(&mut self) -> Result<()> {
        let (requests, tools, speaker) = match self.phase {
            Prepare => (0, 1, None),
            Discuss => (1, 0, Some(self.next)),
            Build => {
                let count = (1..=2)
                    .filter(|i| !self.artifacts.iter().any(|a| a.owner == *i))
                    .count() as u32;
                (count, count, None)
            }
            Qa | Repair => (1, 1, None),
            Assemble => (0, 1, None),
            Test => (0, 1, None),
            Review => (1, 0, Some(0)),
            Check => (0, 1, None),
            _ => return Err(STALE),
        };
        if self.requests + requests > 30
            || self.tools + tools > 60
            || speaker
                .is_some_and(|i| self.speeches[i] >= 3 || self.speeches.iter().sum::<u32>() >= 12)
        {
            return Err(LIMIT);
        }
        self.requests += requests;
        self.tools += tools;
        if let Some(i) = speaker {
            self.speeches[i] += 1
        }
        Ok(())
    }
    fn change(&mut self, a: &Action, active: bool) -> Result<()> {
        if !self.open() || self.id != a.run || self.revision != a.revision {
            return Err(STALE);
        }
        let before = self.phase;
        let label = match a.kind.as_str() {
            "stop" => {
                self.previous = Some(self.phase);
                self.phase = Stopped;
                self.paused = false;
                "已停止，保留工作树和记录"
            }
            "pause" if active && !self.paused => {
                self.paused = true;
                "本步结束后暂停"
            }
            "resume" if self.paused && !active => {
                self.paused = false;
                self.reason = None;
                "继续协作"
            }
            _ if active || self.paused => return Err(STALE),
            "approve" if self.phase == Approval => {
                self.auto = a.auto.unwrap_or(false);
                self.phase = Build;
                if self.auto {
                    "确认分工并允许候选测试"
                } else {
                    "确认分工，运行前单独审批"
                }
            }
            "authorize" if self.phase == Authorize => {
                self.phase = Test;
                "批准本次测试"
            }
            "repair" if self.phase == Failed && !self.repaired => {
                self.repaired = true;
                self.phase = Repair;
                "批准逻辑返工一次，沿用原测试"
            }
            "accept" if self.phase == Accept => {
                self.phase = Check;
                "申请验收当前候选，重新检查内容"
            }
            "reject" if self.phase == Accept => {
                self.previous = Some(self.phase);
                self.phase = Stopped;
                "已退回，保留候选与证据"
            }
            "amend" if self.phase == Approval => {
                let text = a
                    .text
                    .as_deref()
                    .filter(|s| valid_text(s, 1000))
                    .ok_or(INVALID)?;
                self.goal.push_str(&format!("\n补充：{text}"));
                self.note(&format!("用户补充：{text}"));
                self.phase = Discuss;
                self.next = 0;
                "重新拟定分工"
            }
            _ => return Err(STALE),
        };
        self.entries.push(Entry {
            id: a.event,
            phase: before,
            kind: a.kind.clone(),
            text: label.into(),
            speaker: None,
            to: None,
            parent: None,
        });
        Ok(())
    }
}

type Keys = HashMap<Uuid, String>;
struct Context {
    root: PathBuf,
    parts: mpsc::Sender<Artifact>,
    keys: Keys,
    routes: HashMap<String, String>,
    usage: std::sync::Mutex<Vec<(Service, meter::Sample)>>,
}
pub struct Batch {
    task: JoinHandle<()>,
    parts: Receiver<Artifact>,
    rx: oneshot::Receiver<(Team, Context)>,
}
impl Drop for Batch {
    fn drop(&mut self) {
        self.task.abort();
    }
}

impl Backend {
    pub fn has_team(&self, id: Uuid) -> bool {
        self.library
            .chats
            .iter()
            .find(|c| c.id == id)
            .and_then(|c| c.group.as_ref()?.teams.last())
            .is_some_and(Team::open)
    }
    fn abort_team(&mut self, id: Uuid) {
        if let Some(mut job) = self.teams.remove(&id) {
            job.task.abort();
            let _ = self.runtime.block_on(&mut job.task);
        }
    }
    pub fn interrupt_team(&mut self, id: Uuid) {
        self.abort_team(id);
        if let Some(t) = self.group_mut(id).ok().and_then(|g| g.teams.last_mut()) {
            t.interrupt();
        }
    }
    fn project_for_team(&self, id: Uuid) -> Result<&model::Project> {
        let project = self
            .library
            .chats
            .iter()
            .find(|c| c.id == id)
            .and_then(|c| c.project)
            .ok_or(TRUST)?;
        self.library
            .projects
            .iter()
            .find(|p| p.id == project && p.identity.is_some())
            .ok_or(TRUST)
    }
    fn scope(&self, id: Uuid, t: &Team) -> Result<()> {
        let p = self.project_for_team(id)?;
        if p.id != t.project
            || p.directory != t.directory
            || p.identity.as_ref() != Some(&t.identity)
            || t.bots
                .iter()
                .any(|b| member(&self.library.bots, b.id).ok() != Some(b))
        {
            return Err(INVALID);
        }
        Ok(())
    }
    fn start_team(&mut self, a: &Action) -> Result<Team> {
        let g = self.group_mut(a.chat)?;
        let config = g.config.clone();
        if a.revision != 0
            || g.teams.iter().any(|t| t.id == a.run)
            || g.plan.is_some()
            || g.teams.last().is_some_and(Team::open)
        {
            return Err(STALE);
        }
        let p = self.project_for_team(a.chat)?;
        let bots = a
            .targets
            .iter()
            .map(|x| member(&self.library.bots, x.id).cloned())
            .collect::<Result<Vec<_>>>()?;
        if bots.len() != 4
            || bots[0].id != config.lead
            || bots.iter().any(|b| !config.members.contains(&b.id))
            || bots.iter().map(|b| b.id).collect::<HashSet<_>>().len() != 4
        {
            return Err(INVALID);
        }
        let goal = a
            .text
            .clone()
            .filter(|s| valid_text(s, 4000))
            .ok_or("请填写项目目标。")?;
        let mut t = Team {
            id: a.run,
            revision: 0,
            goal,
            bots,
            project: p.id,
            directory: p.directory.clone(),
            identity: p.identity.clone().ok_or(TRUST)?,
            base: String::new(),
            phase: Prepare,
            paused: false,
            reason: None,
            auto: false,
            repaired: false,
            requests: 0,
            tools: 0,
            speeches: [0; 4],
            next: 0,
            entries: vec![],
            questions: vec![],
            artifacts: vec![],
            candidates: vec![],
            previous: None,
        };
        t.note("发起协作，检查主仓库");
        t.entries[0].id = a.event;
        Ok(t)
    }
    pub fn team_command(&mut self, a: Action) -> Result<Value> {
        let id = a.chat;
        if self.has_dynamic(id)
            || id != self.library.selected
            || self.group_jobs.iter().any(|j| j.chat == id)
        {
            return Err(STALE);
        }
        if self
            .group_mut(id)?
            .teams
            .iter()
            .any(|t| t.entries.iter().any(|e| e.id == a.event))
        {
            return Ok(self.response(true, vec![]));
        }
        let mut t = if a.kind == "propose" {
            self.start_team(&a)?
        } else {
            let mut t = self.group_mut(id)?.teams.last().ok_or(STALE)?.clone();
            t.change(&a, self.teams.contains_key(&id))?;
            t
        };
        let mut keys = Keys::new();
        if t.runnable() && !t.paused {
            self.scope(id, &t)?;
            if t.phase != Check {
                for b in &t.bots {
                    let target = a
                        .targets
                        .iter()
                        .find(|x| x.id == b.id && b.service == x.service)
                        .ok_or(INVALID)?;
                    if target.key.is_empty() || !target.key.bytes().all(|c| c.is_ascii_graphic()) {
                        return Err(INVALID);
                    }
                    keys.insert(b.id, target.key.clone());
                }
            }
        }
        if t.phase == Stopped {
            self.abort_team(id);
            t.reason = None
        }
        self.changed = Some(HashSet::from([id]));
        self.commit_team(id, t, keys)?;
        Ok(self.response(true, vec![]))
    }
    // The persisted reservation precedes both the Pi process and file tool.
    fn commit_team(&mut self, id: Uuid, mut t: Team, keys: Keys) -> Result<()> {
        t.revision += 1;
        if t.phase == Review && (t.speeches[0] >= 3 || t.requests >= 30) {
            t.note("已用完发言或请求预算，自动测试通过。请直接核对变更和证据。");
            t.phase = Accept;
        }
        if t.runnable() && !t.paused {
            if let Err(e) = self.scope(id, &t).and_then(|_| t.reserve()) {
                t.block(e)
            }
        }
        self.changed.get_or_insert_default().insert(id);
        self.library.chat(id)?.updated = model::now();
        let list = &mut self.group_mut(id)?.teams;
        let old = if list.last().is_some_and(|x| x.id == t.id) {
            list.pop()
        } else {
            None
        };
        list.push(t.clone());
        self.save(&[]);
        if let Some(e) = self.storage_error {
            let idle = !self.teams.contains_key(&id);
            let list = &mut self.group_mut(id)?.teams;
            list.pop();
            if let Some(mut prev) = old {
                if idle {
                    prev.interrupt()
                }
                list.push(prev)
            }
            return Err(e);
        }
        if !t.runnable() || t.paused {
            return Ok(());
        }
        let (parts, partial) = mpsc::channel(2);
        let ctx = Context {
            parts,
            root: self.file.parent().unwrap().to_owned(),
            keys,
            routes: self.openai_routes.clone(),
            usage: Default::default(),
        };
        let (tx, rx) = oneshot::channel();
        let task = self.runtime.spawn(async move {
            let result = tokio::time::timeout(Duration::from_secs(600), t.step(&ctx))
                .await
                .unwrap_or(Err("执行超过十分钟，已中断。"));
            if let Err(e) = result {
                t.block(e)
            }
            let _ = tx.send((t, ctx));
        });
        self.teams.insert(
            id,
            Batch {
                task,
                rx,
                parts: partial,
            },
        );
        Ok(())
    }
    pub fn poll_teams(&mut self) -> Result<bool> {
        let mut changed = false;
        for id in self.teams.keys().copied().collect::<Vec<_>>() {
            let result = self.teams.get_mut(&id).unwrap().rx.try_recv();
            if matches!(result, Err(oneshot::error::TryRecvError::Empty)) {
                // Deliver an independent worker's result without waiting for its sibling.
                // Only this batch can publish partials and they do not dispatch new work.
                while let Ok(a) = self.teams.get_mut(&id).unwrap().parts.try_recv() {
                    let t = self.group_mut(id)?.teams.last_mut().ok_or(STALE)?;
                    if t.phase == Build && !t.artifacts.iter().any(|old| old.id == a.id) {
                        t.artifacts.push(a);
                        self.changed.get_or_insert_default().insert(id);
                        changed = true;
                    }
                }
                continue;
            }
            self.teams.remove(&id);
            changed = true;
            let current = self.group_mut(id)?.teams.last().ok_or(STALE)?.clone();
            let Ok((mut t, ctx)) = result else {
                self.interrupt_team(id);
                self.changed.get_or_insert_default().insert(id);
                continue;
            };
            if t.id != current.id || (t.revision != current.revision && !current.paused) {
                continue;
            }
            for a in current.artifacts {
                if !t.artifacts.iter().any(|old| old.id == a.id) {
                    t.artifacts.push(a)
                }
            }
            if current.paused {
                let new = t.entries.split_off(current.entries.len() - 1);
                t.entries = current.entries;
                t.entries.extend(new);
                t.revision = current.revision;
                t.paused = t.paused || t.runnable();
            }
            for (service, sample) in ctx.usage.into_inner().unwrap_or_default() {
                meter::record(&mut self.library.chat(id)?.meter, &service, sample)
            }
            self.commit_team(id, t, ctx.keys)?;
        }
        Ok(changed)
    }
}
