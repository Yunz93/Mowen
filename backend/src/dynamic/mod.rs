// SPDX-License-Identifier: MPL-2.0
//! Versioned project runs. A persistent snapshot authorizes one bounded wave.
//! Credentials, cancellation and transport state belong to the live worker.
use super::*;
mod recovery;
mod request;
pub(in crate::groups) use request::request;
mod device;
mod evidence;
mod live;
mod planner;
use live::{Access, Live, Outcome};
mod scheduler;
mod workspace;
use std::collections::BTreeMap;
use std::sync::Mutex;
use tokio::sync::oneshot;
use workspace::Input;
const STALE: &str = "协作或计划已更新，请查看当前版本。";
const LIMIT: &str = "本次协作额度已用完，保留已有成果。";
const SCOPE: &str = "成员、授权或项目已变化，不能沿用原计划。";
const MISSING: &str = "负责人没有可用的模型连接，请检查连接或改派。";
const INVALID_PLAN: &str = "计划中存在无效任务、依赖或分工，请补充要求后重新规划。";
type Keys = HashMap<Uuid, String>;
#[derive(Clone, Serialize, Deserialize, PartialEq)]
pub struct Capability {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    bindings: Vec<live::Binding>,
    skills: String,
    outputs: String,
    avoid: String,
    files: bool,
    available: bool,
    capacity: u8,
}
impl Capability {
    pub fn valid(&self) -> bool {
        (1..=2).contains(&self.capacity)
            && self.bindings.len() <= 12
            && live::valid_bindings(&self.bindings)
            && [&self.skills, &self.outputs, &self.avoid]
                .iter()
                .all(|s| s.chars().count() <= 1000)
    }
}
impl Bot {
    fn capacity(&self) -> usize {
        self.capability
            .as_ref()
            .map_or(1, |c| if c.available { c.capacity as usize } else { 0 })
    }
    fn allows(&self, s: &Spec) -> bool {
        self.capacity() > 0
            && (s.op == "content" || self.capability.as_ref().is_none_or(|c| c.files))
    }
}
#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
struct Spec {
    id: String,
    title: String,
    skill: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    cases: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    steps: Vec<device::Step>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    use_skills: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    max_bytes: Option<usize>,
    instruction: String,
    check: String,
    deps: Vec<String>,
    op: String,
    #[serde(default)]
    path: String,
    #[serde(default)]
    source: String,
    #[serde(default)]
    independent: bool,
}
#[derive(Clone, Serialize, Deserialize)]
struct Task {
    spec: Spec,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    requested_file: Option<String>,
    owner: Option<Uuid>,
    backup: Option<Uuid>,
    reason: String,
    locked: bool,
    moved: bool,
    version: u32,
    state: String,
    attempt: Option<Uuid>,
    result: Option<String>,
    error: Option<String>,
    folder: Option<String>,
}
impl Task {
    fn reset(&mut self) {
        self.version += 1;
        self.requested_file = None;
        self.state = "waiting".into();
        self.attempt = None;
        self.result = None;
        self.error = None;
        self.folder = None;
    }
}
#[derive(Clone, Serialize, Deserialize)]
struct Log {
    id: Uuid,
    plan: u32,
    author: Option<Uuid>,
    text: String,
    at: f64,
}
#[derive(Clone, Serialize, Deserialize)]
struct Attempt {
    #[serde(default, skip_serializing_if = "String::is_empty")]
    kind: String,
    id: Uuid,
    task: String,
    owner: Uuid,
    version: u32,
    plan: u32,
    start: f64,
    end: Option<f64>,
    folder: Option<String>,
    error: Option<String>,
}
#[derive(Clone, Serialize, Deserialize)]
struct Candidate {
    id: Uuid,
    plan: u32,
    folder: String,
    digest: String,
    command: String,
    exit: Option<i32>,
    log: String,
    passed: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    review: Option<evidence::Review>,
    files: BTreeMap<String, String>,
    identity: String,
}
#[derive(Clone, Serialize, Deserialize)]
struct Question {
    id: Uuid,
    from: Uuid,
    to: Uuid,
    text: String,
}
#[derive(Clone, Serialize, Deserialize)]
struct Revision {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    materials: Option<BTreeMap<String, Vec<String>>>,
    plan: u32,
    goal: String,
    tasks: Vec<Task>,
    summary: String,
}
#[derive(Clone, Serialize, Deserialize)]
pub struct ProjectRun {
    pub id: Uuid,
    schema: u8,
    #[serde(default)]
    live: Live,
    revision: u32,
    plan: u32,
    project: Option<Uuid>,
    lead: Uuid,
    goal: String,
    bots: Vec<Bot>,
    phase: String,
    paused: bool,
    issue: Option<String>,
    summary: String,
    tasks: Vec<Task>,
    events: Vec<Log>,
    attempts: Vec<Attempt>,
    history: Vec<Revision>,
    input: Input,
    candidates: Vec<Candidate>,
    test: String,
    auto: bool,
    away: Vec<Uuid>,
    approved: Option<u32>,
    moves: u8,
    requests: u32,
    tools: u32,
    speeches: HashMap<Uuid, u8>,
    questions: Vec<Question>,
    brief: Vec<String>,
    corrected: bool,
    amendment: Option<String>,
    repair: bool,
}
#[derive(Deserialize)]
pub struct Action {
    chat: Uuid,
    run: Uuid,
    event: Uuid,
    revision: u32,
    plan: u32,
    kind: String,
    text: Option<String>,
    task: Option<String>,
    owner: Option<Uuid>,
    auto: Option<bool>,
    #[serde(default)]
    paths: Vec<String>,
    targets: Vec<Target>,
    schema: Option<u8>,
    #[serde(default)]
    options: live::Options,
    #[serde(default)]
    documents: HashMap<String, String>,
}
struct Context {
    root: PathBuf,
    keys: Keys,
    documents: HashMap<String, String>,
    routes: HashMap<String, String>,
    usage: Mutex<Vec<(Service, meter::Sample)>>,
}
impl Context {
    async fn ask(&self, b: &Bot, tag: &str, rules: &str, data: String) -> Result<String> {
        request(
            &self.root,
            &self.keys,
            &self.routes,
            &self.usage,
            b,
            tag,
            rules,
            data,
        )
        .await
    }
}
pub struct Worker {
    slots: Vec<Slot>,
    access: Access,
}
struct Slot {
    id: Option<Uuid>,
    task: JoinHandle<()>,
    rx: oneshot::Receiver<(Completion, Context)>,
}
enum Completion {
    Step(Box<ProjectRun>),
    Attempt(Uuid, Result<Outcome>),
}
impl Drop for Slot {
    fn drop(&mut self) {
        self.task.abort()
    }
}
impl ProjectRun {
    pub fn open(&self) -> bool {
        !matches!(self.phase.as_str(), "accepted" | "stopped")
    }
    fn runnable(&self) -> bool {
        !self.paused
            && matches!(
                self.phase.as_str(),
                "prepare"
                    | "planning"
                    | "working"
                    | "assemble"
                    | "testing"
                    | "diagnosing"
                    | "reviewing"
                    | "checking"
            )
    }
    pub fn valid(&self, p: Option<Uuid>) -> bool {
        matches!(self.schema, 6..=8)
            && (self.project == p || (p.is_none() && !self.open()))
            && self.bot(self.lead).is_ok()
            && self.bots.iter().map(|b| b.id).collect::<HashSet<_>>().len() == self.bots.len()
            && self.requests <= 30
            && self.tools <= 60
            && self.questions.len() <= 3
            && self
                .tasks
                .iter()
                .all(|t| t.owner.is_none_or(|id| self.bot(id).is_ok()))
            && self
                .tasks
                .iter()
                .map(|t| &t.spec.id)
                .collect::<HashSet<_>>()
                .len()
                == self.tasks.len()
    }
    fn bot(&self, id: Uuid) -> Result<&Bot> {
        member(&self.bots, id)
    }
    fn note(&mut self, author: Option<Uuid>, text: impl Into<String>) {
        self.events.push(Log {
            id: Uuid::new_v4(),
            plan: self.plan,
            author,
            text: text.into(),
            at: model::now(),
        })
    }
    fn block(&mut self, msg: &str) {
        self.pause_clock();
        self.paused = true;
        self.issue = Some(msg.into());
        self.reset_inspections();
        self.note(None, msg);
        for t in &mut self.tasks {
            if t.state == "active" {
                t.state = match self
                    .attempts
                    .iter()
                    .find(|a| Some(a.id) == t.attempt)
                    .map(|a| a.kind.as_str())
                {
                    Some("reply" | "mediate") => "asking",
                    Some("route") => "routing",
                    _ => "waiting",
                }
                .into();
                t.attempt = None
            }
        }
        for a in self.attempts.iter_mut().filter(|a| a.end.is_none()) {
            a.end = Some(model::now());
            a.error = Some(msg.into())
        }
    }
    pub fn interrupt(&mut self) {
        if self.runnable()
            || self.attempts.iter().any(|a| a.end.is_none())
            || self.tasks.iter().any(|t| t.state == "active")
        {
            self.block("上次执行已中断，请核对后继续。");
            self.revision += 1
        }
    }
    fn archive(&mut self) {
        self.history.push(Revision {
            materials: self.live.options.materials.clone(),
            plan: self.plan,
            goal: self.goal.clone(),
            tasks: self.tasks.clone(),
            summary: self.summary.clone(),
        });
        self.plan += 1;
        self.approved = None;
        self.auto = false
    }
    fn impacted(&self, id: &str) -> HashSet<String> {
        let mut affected = HashSet::from([id.to_owned()]);
        loop {
            let n = affected.len();
            for t in &self.tasks {
                if t.spec.deps.iter().any(|d| affected.contains(d)) {
                    affected.insert(t.spec.id.clone());
                }
            }
            if n == affected.len() {
                break;
            }
        }
        affected
    }
    fn invalidate(&mut self, id: &str) {
        let affected = self.impacted(id);
        for t in &mut self.tasks {
            if affected.contains(&t.spec.id) && !self.live.frozen.contains_key(&t.spec.path) {
                t.reset()
            }
        }
    }
    fn change(&mut self, a: &Action, live: bool) -> Result<()> {
        if !self.open() || self.id != a.run || self.revision != a.revision || self.plan != a.plan {
            return Err(STALE);
        }
        if self.schema >= 7 && self.live_change(a, live)? {
            return Ok(());
        }
        let label = match a.kind.as_str() {
            "stop" => {
                self.block("用户停止了协作，已保存现有产物。");
                self.paused = false;
                self.phase = "stopped".into();
                "终止本轮"
            }
            "pause" if live && !self.paused => {
                self.pause_clock();
                self.paused = true;
                "当前步骤结束后暂停"
            }
            "amend"
                if self.amendment.is_none()
                    && !(live && self.phase == "planning")
                    && !matches!(self.phase.as_str(), "checking" | "testing" | "prepare") =>
            {
                let text = a
                    .text
                    .as_ref()
                    .filter(|s| valid_text(s, 2000))
                    .ok_or(INVALID)?;
                self.amendment = Some(text.clone());
                self.note(None, format!("用户补充 · {text}"));
                if !live {
                    self.replan()
                }
                "在下一调度点修订计划"
            }
            _ if live => return Err(STALE),
            "resume" if self.paused => {
                if self.schema == 8 && self.phase == "working" {
                    self.resume_review()?;
                }
                self.issue = None;
                self.paused = false;
                "恢复调度"
            }
            "approve" if self.phase == "approval" => {
                self.validate_graph()?;
                if self.tasks.iter().any(|t| {
                    t.owner.is_none()
                        || (self.schema == 6
                            && t.state != "done"
                            && t.owner.is_some_and(|id| self.away.contains(&id))
                            && (!a.auto.unwrap_or(false) || t.locked || t.backup.is_none()))
                }) {
                    return Err("请先解决缺少负责人或成员忙碌的问题。");
                }
                if self.schema >= 7 {
                    self.authorize(a)?;
                }
                self.approved = Some(self.plan);
                self.auto = a.auto.unwrap_or(false);
                self.phase = "working".into();
                self.paused = false;
                self.issue = None;
                if self.auto {
                    "确认计划与同范围候补"
                } else {
                    "确认计划与执行范围"
                }
            }
            "toggleSkill" if self.schema >= 7 && self.phase == "approval" => {
                let i = self
                    .tasks
                    .iter()
                    .position(|t| Some(&t.spec.id) == a.task.as_ref() && t.state == "waiting")
                    .ok_or(STALE)?;
                let name = a.text.as_ref().ok_or(INVALID)?;
                self.archive();
                let skills = &mut self.tasks[i].spec.use_skills;
                if skills.contains(name) {
                    skills.retain(|v| v != name)
                } else {
                    skills.push(name.clone())
                }
                self.validate_skills(&self.tasks[i])?;
                self.tasks[i].reset();
                self.note(
                    None,
                    format!("{} · 已调整本次使用的技能", self.tasks[i].spec.id),
                );
                "等待确认修订后的技能范围"
            }
            "assign" | "unlock" | "retry" if !self.tasks.is_empty() => {
                let id = a.task.as_deref().ok_or(STALE)?;
                let i = self
                    .tasks
                    .iter()
                    .position(|t| t.spec.id == id)
                    .ok_or(STALE)?;
                let old = &self.tasks[i];
                if self.schema >= 7 && self.live.frozen.contains_key(&old.spec.path) {
                    return Err("测试已锁定，请补充要求后重新核对计划。");
                }
                if a.kind == "retry" {
                    if self.repair || !matches!(old.state.as_str(), "done" | "failed") {
                        return Err("本轮只有一次返工机会。");
                    }
                    self.repair = true;
                } else if a.kind == "assign" {
                    let owner = a.owner.ok_or(INVALID)?;
                    if !self.bot(owner)?.allows(&old.spec) || self.away.contains(&owner) {
                        return Err(SCOPE);
                    }
                }
                let changed = a.kind == "retry" || (a.kind == "assign" && old.owner != a.owner);
                self.archive();
                if changed {
                    self.invalidate(id)
                }
                let t = &mut self.tasks[i];
                t.locked = a.kind != "unlock";
                if a.kind == "assign" {
                    t.owner = a.owner;
                    if changed {
                        t.spec.use_skills.clear();
                    }
                    t.backup = None;
                    t.reason = "用户指定负责人".into()
                }
                self.validate_graph()?;
                self.phase = "approval".into();
                self.paused = false;
                self.issue = None;
                self.note(None, format!("已更新 {id} 的分工与依赖状态"));
                "等待确认修订后的计划"
            }
            "away" if self.phase == "approval" || self.phase == "working" => {
                let id = a.owner.ok_or(STALE)?;
                let name = self.bot(id)?.name.clone();
                if self.away.contains(&id) {
                    self.away.retain(|x| *x != id);
                    self.note(None, format!("{name} 恢复接单"))
                } else {
                    self.away.push(id);
                    self.note(None, format!("{name} 暂停接单"))
                }
                self.paused = false;
                self.issue = None;
                "可用成员已更新"
            }
            "test" if self.phase == "verify" && !self.test.is_empty() => {
                self.phase = "testing".into();
                "批准隔离验证"
            }
            "manual" if self.phase == "verify" => {
                if self.schema == 8
                    && self.live.checks.iter().any(|x| {
                        x.plan == self.plan
                            && (x.state == "blocked"
                                || self.live.options.verify && x.state == "pending")
                    })
                {
                    return Err("必测项仍被阻塞，补齐环境或修订计划后重试。");
                }
                if self.schema >= 7 {
                    for c in self
                        .live
                        .checks
                        .iter_mut()
                        .filter(|c| c.plan == self.plan && c.state == "pending")
                    {
                        c.state = "manual".into()
                    }
                }
                self.phase = "reviewing".into();
                "保留未验证标记，转人工审查"
            }
            "accept" if self.phase == "ready" && self.approved == Some(self.plan) => {
                self.phase = "checking".into();
                "请求验收当前候选"
            }
            _ => return Err(STALE),
        };
        self.note(None, label);
        self.events.last_mut().unwrap().id = a.event;
        Ok(())
    }
    fn replan(&mut self) {
        self.phase = "planning".into();
        self.corrected = false;
        self.questions.clear();
        self.paused = false;
        self.issue = None;
    }
}
impl Backend {
    pub fn has_dynamic(&self, id: Uuid) -> bool {
        self.library
            .chats
            .iter()
            .find(|c| c.id == id)
            .and_then(|c| c.group.as_ref()?.projects.last())
            .is_some_and(ProjectRun::open)
    }
    fn abort_dynamic(&mut self, id: Uuid) {
        if let Some(mut w) = self.dynamic.remove(&id) {
            for slot in &w.slots {
                slot.task.abort();
            }
            for slot in &mut w.slots {
                let _ = self.runtime.block_on(&mut slot.task);
            }
        }
    }
    pub fn interrupt_dynamic(&mut self, id: Uuid) {
        self.abort_dynamic(id);
        if let Some(t) = self.group_mut(id).ok().and_then(|g| g.projects.last_mut()) {
            t.interrupt()
        }
    }
    fn project_scope(&self, id: Uuid) -> Result<(Option<Uuid>, String, String)> {
        let chat = self
            .library
            .chats
            .iter()
            .find(|c| c.id == id)
            .ok_or(STALE)?;
        if let Some(pid) = chat.project {
            let p = self
                .library
                .projects
                .iter()
                .find(|p| p.id == pid)
                .ok_or(SCOPE)?;
            Ok((
                Some(pid),
                p.directory.clone(),
                p.identity
                    .clone()
                    .ok_or("请先信任项目目录，或从独立群开始协作。")?,
            ))
        } else {
            Ok((None, String::new(), String::new()))
        }
    }
    fn new_project_run(&mut self, a: &Action) -> Result<ProjectRun> {
        let g = self.group_mut(a.chat)?;
        if a.revision != 0
            || a.plan != 0
            || g.projects.iter().any(|r| r.id == a.run || r.open())
            || g.plan.is_some()
        {
            return Err(STALE);
        }
        let config = g.config.clone();
        let bots = config
            .members
            .iter()
            .map(|id| member(&self.library.bots, *id).cloned())
            .collect::<Result<Vec<_>>>()?;
        let (project, directory, identity) = self.project_scope(a.chat)?;
        let goal = a
            .text
            .clone()
            .filter(|s| valid_text(s, 6000))
            .ok_or("请描述需要交付的结果。")?;
        let input = Input::new(directory, identity, &a.paths)?;
        let mut r = ProjectRun {
            id: a.run,
            schema: a.schema.unwrap_or(6),
            live: Default::default(),
            revision: 0,
            plan: 0,
            project,
            lead: config.lead,
            goal,
            bots,
            input,
            phase: "prepare".into(),
            paused: false,
            issue: None,
            summary: String::new(),
            tasks: vec![],
            events: vec![],
            attempts: vec![],
            history: vec![],
            candidates: vec![],
            test: String::new(),
            auto: false,
            away: vec![],
            approved: None,
            moves: 0,
            requests: 0,
            tools: 0,
            speeches: HashMap::new(),
            questions: vec![],
            brief: vec![],
            corrected: false,
            amendment: None,
            repair: false,
        };
        r.note(None, "发起自主协作");
        r.events[0].id = a.event;
        Ok(r)
    }
    pub fn dynamic_command(&mut self, a: Action) -> Result<Value> {
        if a.schema.is_some_and(|s| !matches!(s, 6..=8)) {
            return Err(INVALID);
        }
        let id = a.chat;
        if self.library.selected != id
            || self.has_team(id)
            || self.group_jobs.iter().any(|j| j.chat == id)
        {
            return Err(STALE);
        }
        if self
            .group_mut(id)?
            .projects
            .iter()
            .any(|t| t.events.iter().any(|e| e.id == a.event))
        {
            return Ok(self.response(true, vec![]));
        }
        let mut r = if a.kind == "propose" {
            self.new_project_run(&a)?
        } else {
            let mut r = self.group_mut(id)?.projects.last().ok_or(STALE)?.clone();
            r.change(&a, self.dynamic.contains_key(&id))?;
            r
        };
        let mut keys = Keys::new();
        for x in a.targets {
            if x.service != r.bot(x.id)?.service
                || x.key.is_empty()
                || !x.key.bytes().all(|b| b.is_ascii_graphic())
            {
                return Err(INVALID);
            }
            keys.insert(x.id, x.key);
        }
        if a.kind == "propose" && !keys.contains_key(&r.lead) {
            return Err(MISSING);
        }
        if a.schema.is_some_and(|s| s != r.schema) {
            return Err(STALE);
        }
        if r.phase == "stopped" {
            self.abort_dynamic(id);
            r.issue = None
        }
        let mut access = self
            .dynamic
            .get(&id)
            .map(|w| w.access.clone())
            .unwrap_or_default();
        access.keys.extend(keys);
        access.load(&r, a.documents)?;
        if a.kind == "handoff" {
            let worker = self.dynamic.get_mut(&id).ok_or(STALE)?;
            let index = worker
                .slots
                .iter()
                .position(|s| {
                    r.attempts.iter().any(|x| {
                        Some(x.id) == s.id && Some(&x.task) == a.task.as_ref() && x.end.is_some()
                    })
                })
                .ok_or(STALE)?;
            let mut slot = worker.slots.swap_remove(index);
            slot.task.abort();
            let _ = self.runtime.block_on(&mut slot.task);
            if worker.slots.is_empty() {
                self.dynamic.remove(&id);
            }
        }
        self.changed = Some(HashSet::from([id]));
        self.commit_dynamic(id, r, access)?;
        Ok(self.response(true, vec![]))
    }
    fn commit_dynamic(&mut self, id: Uuid, mut r: ProjectRun, access: Access) -> Result<()> {
        r.revision += 1;
        let mut launches = vec![];
        let idle = !self.dynamic.contains_key(&id);
        if r.schema >= 7 && r.phase == "working" && idle && r.amendment.is_some() && !r.paused {
            r.replan()
        }
        if r.runnable()
            && (idle || (r.schema >= 7 && r.phase == "working" && r.amendment.is_none()))
        {
            let scope = self.project_scope(id);
            if scope.as_ref().ok()
                != Some(&(
                    r.project,
                    r.input.directory.clone(),
                    r.input.identity.clone(),
                ))
                || r.bots
                    .iter()
                    .any(|b| member(&self.library.bots, b.id).ok() != Some(b))
            {
                self.abort_dynamic(id);
                r.block(SCOPE);
            } else if r.schema >= 7 && r.phase == "working" {
                let mut next = r.clone();
                match next.reserve_live(&access, self.loads(id)) {
                    Ok(ids) => {
                        launches = ids;
                        r = next;
                    }
                    Err(e) => {
                        if idle {
                            r.block(e)
                        } else {
                            r.paused = true;
                            r.issue = Some(e.into());
                            r.note(None, e)
                        }
                    }
                }
            } else if let Err(e) = r.reserve(&access.keys, self.loads(id)) {
                r.block(e)
            } else if r.runnable() {
                launches.push(None)
            }
        }
        let c = self.library.chat(id)?;
        c.updated = model::now();
        let list = &mut c.group.as_mut().ok_or(STALE)?.projects;
        let old = if list.last().is_some_and(|t| t.id == r.id) {
            list.pop()
        } else {
            None
        };
        list.push(r.clone());
        self.changed.get_or_insert_default().insert(id);
        self.save(&[]);
        if let Some(e) = self.storage_error {
            let idle = !self.dynamic.contains_key(&id);
            let list = &mut self.group_mut(id)?.projects;
            list.pop();
            if let Some(mut t) = old {
                if idle {
                    t.interrupt()
                }
                list.push(t)
            }
            return Err(e);
        }
        for job in launches {
            let ctx = Context {
                root: self.file.parent().unwrap().to_owned(),
                keys: access.keys.clone(),
                documents: access.documents.clone(),
                routes: self.openai_routes.clone(),
                usage: Default::default(),
            };
            let (tx, rx) = oneshot::channel();
            let mut run = r.clone();
            let task = self.runtime.spawn(async move {
                let timeout = std::time::Duration::from_secs(600);
                let msg = "本次执行超过十分钟。";
                let result = if let Some(attempt) = job {
                    Completion::Attempt(
                        attempt,
                        tokio::time::timeout(timeout, run.live_step(&ctx, attempt))
                            .await
                            .unwrap_or(Err(msg)),
                    )
                } else {
                    if let Err(e) = tokio::time::timeout(timeout, run.step(&ctx))
                        .await
                        .unwrap_or(Err(msg))
                    {
                        run.block(e)
                    }
                    Completion::Step(Box::new(run))
                };
                let _ = tx.send((result, ctx));
            });
            self.dynamic
                .entry(id)
                .or_insert_with(|| Worker {
                    slots: vec![],
                    access: access.clone(),
                })
                .slots
                .push(Slot { id: job, task, rx });
        }
        if let Some(w) = self.dynamic.get_mut(&id) {
            w.access = access
        }
        Ok(())
    }
    pub fn poll_dynamic(&mut self) -> Result<bool> {
        let mut changed = false;
        for id in self.dynamic.keys().copied().collect::<Vec<_>>() {
            let worker = self.dynamic.get_mut(&id).unwrap();
            let ready =
                worker
                    .slots
                    .iter_mut()
                    .enumerate()
                    .find_map(|(i, s)| match s.rx.try_recv() {
                        Err(oneshot::error::TryRecvError::Empty) => None,
                        other => Some((i, other)),
                    });
            let Some((index, result)) = ready else {
                continue;
            };
            worker.slots.swap_remove(index);
            let access = worker.access.clone();
            if worker.slots.is_empty() {
                self.dynamic.remove(&id);
            }
            changed = true;
            let mut current = self.group_mut(id)?.projects.last().ok_or(STALE)?.clone();
            let Ok((output, ctx)) = result else {
                self.interrupt_dynamic(id);
                self.changed.get_or_insert_default().insert(id);
                continue;
            };
            for (service, sample) in ctx.usage.into_inner().unwrap_or_default() {
                meter::record(&mut self.library.chat(id)?.meter, &service, sample)
            }
            if !current.open() {
                continue;
            }
            let r = match output {
                Completion::Attempt(a, result) => {
                    current.finish_live(a, result);
                    current
                }
                Completion::Step(step) => {
                    let mut r = *step;
                    if current.id != r.id {
                        continue;
                    }
                    if r.revision != current.revision {
                        if !current.paused && current.amendment.is_none() {
                            continue;
                        }
                        for e in current.events {
                            if !r.events.iter().any(|old| old.id == e.id) {
                                r.events.push(e)
                            }
                        }
                        r.revision = current.revision;
                        if current.phase != "planning"
                            && current.amendment.is_some()
                            && current.amendment != r.amendment
                        {
                            r.amendment = current.amendment;
                            r.replan()
                        }
                        if current.paused && r.runnable() {
                            r.pause_clock();
                            r.paused = true
                        }
                    }
                    r
                }
            };
            self.commit_dynamic(id, r, access)?;
        }
        Ok(changed)
    }
}
