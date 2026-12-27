// SPDX-License-Identifier: MPL-2.0
mod changes;
mod model;
mod storage;
mod transport;

use model::{Library, Message, Result, Service};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet},
    ffi::{c_char, CStr, CString},
    path::PathBuf,
};
use tokio::{
    runtime::Runtime,
    sync::mpsc::{self, error::TryRecvError, Receiver},
    task::JoinHandle,
};
use transport::Event;
use uuid::Uuid;

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "lowercase")]
enum Command {
    Open {
        directory: PathBuf,
        initial: Library,
    },
    Verify {
        id: Uuid,
        service: Service,
        key: String,
    },
    Verification {
        id: Uuid,
    },
    CancelVerification {
        id: Uuid,
    },
    Create,
    ImportHistory {
        origin: String,
        name: String,
        updated: f64,
        turns: Vec<[String; 2]>,
    },
    Append {
        text: String,
        images: Vec<String>,
        files: Vec<model::Attachment>,
        steer: bool,
    },
    Steer {
        id: Uuid,
        reply: Uuid,
    },
    Unqueue {
        id: Uuid,
    },
    Resume {
        key: String,
    },
    Delegate {
        text: String,
        key: String,
    },
    Project,
    AddProject {
        directory: PathBuf,
        trusted: bool,
    },
    Worktree {
        id: Uuid,
        request: Uuid,
    },
    ProjectChat {
        id: Uuid,
    },
    TrustProject {
        id: Uuid,
        trusted: bool,
    },
    RemoveProject {
        id: Uuid,
    },
    Fork {
        id: Uuid,
    },
    Workspace {
        directory: Option<PathBuf>,
    },
    Mode {
        mode: model::ToolMode,
    },
    Compact {
        key: String,
    },
    Save,
    Poll,
    Language {
        english: bool,
    },
    Select {
        id: Uuid,
    },
    Delete {
        id: Uuid,
    },
    Stop {
        id: Uuid,
    },
    Rename {
        id: Uuid,
        name: String,
    },
    Pin {
        id: Uuid,
    },
    Configure {
        service: Service,
    },
    Send {
        text: String,
        images: Vec<String>,
        #[serde(default)]
        files: Vec<model::Attachment>,
        key: String,
    },
    Fast {
        enabled: bool,
    },
    Thinking {
        thinking: model::Thinking,
    },
    FullAccess {
        id: Uuid,
    },
    Policy {
        policy: model::ApprovalPolicy,
    },
    Decide {
        id: Uuid,
        request: Uuid,
        allow: bool,
        choice: Option<usize>,
    },
    Shutdown,
    Retry {
        key: String,
    },
}

struct Flow {
    key: String,
    control: mpsc::Sender<Value>,
    steering: Option<Uuid>,
    drain: bool,
}

impl Flow {
    fn steer(&mut self, compact: bool, reply: Uuid, item: &Message) -> Result<()> {
        if compact || !item.images.is_empty() || !item.files.is_empty() || self.steering.is_some() {
            return Err("当前仅支持排队发送。");
        }
        self.control
            .try_send(json!({"steer":true,"reply":reply,"id":item.id,"text":item.text}))
            .map_err(|_| "暂时无法引导，请稍后重试。")?;
        self.steering = Some(item.id);
        Ok(())
    }
}

struct Run {
    flow: Option<Flow>,
    task: JoinHandle<()>,
    rx: Receiver<Event>,
    pending: Option<(
        transport::Approval,
        tokio::sync::oneshot::Sender<transport::Decision>,
    )>,
    compact: bool,
    tool: String,
}
impl Drop for Run {
    fn drop(&mut self) {
        self.task.abort();
    }
}

struct Backend {
    reply_in_english: bool,
    file: PathBuf,
    library: Library,
    persisted: bool,
    changed: Option<HashSet<Uuid>>,
    // Never part of Library, so saving, forking and delegating cannot copy a grant.
    full_access: HashSet<Uuid>,
    runs: HashMap<Uuid, Run>,
    slots: HashMap<Uuid, transport::Slot>,
    probe: Option<(Uuid, Run)>,
    failures: HashMap<Uuid, &'static str>,

    runtime: Runtime,
    storage_error: Option<&'static str>,
}

impl Backend {
    fn open(directory: PathBuf, initial: Library) -> Result<Self> {
        let file = directory.join("chats.sqlite");
        let (mut library, persisted) = storage::load(&file, initial)?;
        for chat in &mut library.chats {
            let levels = chat.service.thinking_levels();
            if !levels.contains(&chat.thinking) {
                chat.thinking = levels[0].clone();
            }
        }
        for project in &mut library.projects {
            if project.identity.is_some()
                && (directory
                    .join(format!("revoked-{}", project.id))
                    .try_exists()
                    .unwrap_or(true)
                    || model::Project::fingerprint(&project.directory).ok() != project.identity)
            {
                project.identity = None;
            }
        }
        // Even a fresh, empty conversation owns drafts keyed by its UUID.
        // Preserve that identity before the first message or clean shutdown.
        let migration_error = if !persisted {
            storage::save(&file, &mut library, None, None).err()
        } else {
            None
        };
        let persisted = migration_error.is_none();
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .map_err(|_| "无法启动后端。")?;
        Ok(Self {
            reply_in_english: false,
            file,
            library,
            persisted,
            changed: None,
            full_access: HashSet::new(),
            runs: HashMap::new(),
            slots: HashMap::new(),
            probe: None,
            failures: HashMap::new(),

            runtime,
            storage_error: migration_error,
        })
    }

    // The probe never borrows a chat or touches the durable library.
    fn verify(&mut self, id: Uuid, service: Service, key: String) -> Result<Value> {
        service.validate()?;
        if key.is_empty() || !key.bytes().all(|b| b.is_ascii_graphic()) {
            return Err("请检查 API 密钥，不能包含空格或换行。");
        }
        let body = json!({"endpoint":service.endpoint,"model":service.model,"probe":true,"catalog":service.catalog});
        let (tx, rx) = mpsc::channel(16);
        let task = self.runtime.spawn(transport::run(
            transport::Slot::default(),
            self.file.parent().unwrap().to_owned(),
            Uuid::nil(),
            key,
            body,
            tx,
            mpsc::channel(1).1,
        ));
        self.probe = Some((
            id,
            Run {
                flow: None,
                task,
                rx,
                pending: None,
                compact: false,
                tool: String::new(),
            },
        ));
        Ok(json!({"verified":false}))
    }

    fn verification(&mut self, id: Uuid) -> Result<Value> {
        let (_, run) = self
            .probe
            .as_mut()
            .filter(|(token, _)| *token == id)
            .ok_or("连接验证已取消。")?;
        let result = loop {
            match run.rx.try_recv() {
                Ok(Event::Delta(s)) if !s.trim().is_empty() => break Ok(json!({"verified":true})),
                Ok(Event::Delta(_)) => continue,
                Ok(
                    Event::Stats(_)
                    | Event::Request(..)
                    | Event::Dismiss(_)
                    | Event::Tool(_)
                    | Event::Step(_)
                    | Event::Steered(_),
                ) => break Err("验证不能调用工具。"),
                Ok(Event::End(Err(error))) => break Err(error),
                Ok(Event::End(Ok(()))) => break Err("模型未返回文字，请更换模型后重试。"),
                Err(TryRecvError::Empty) => return Ok(json!({"verified":false})),
                Err(TryRecvError::Disconnected) => break Err("验证连接中断，请重试。"),
            }
        };
        self.probe = None;
        result
    }

    fn start(
        &mut self,
        id: Uuid,
        prompt: Option<Message>,
        key: String,
        compact: bool,
    ) -> Result<()> {
        if self.runs.contains_key(&id) {
            return Err("正在生成，请先停止。");
        }
        if key.trim().is_empty() || !key.bytes().all(|b| b.is_ascii_graphic()) {
            return Err("请检查 API 密钥。");
        }
        let chat = self.library.chat(id)?;
        let tree_identity = if let Some(tree) = &chat.worktree {
            let path = chat
                .workspace
                .as_deref()
                .ok_or("工作目录已失效，请重新选择。")?;
            if model::Project::fingerprint(path)? != tree.identity {
                return Err("工作树已被替换，请检查目录。");
            }
            Some(tree.identity.clone())
        } else {
            None
        };
        let mut trusted_folder = None;
        if let Some(project_id) = self.library.chat(id)?.project {
            let project = self
                .library
                .projects
                .iter()
                .find(|p| p.id == project_id)
                .ok_or("项目不存在。")?;
            if let Some(identity) = &project.identity {
                if model::Project::fingerprint(&project.directory)?.as_str() != identity {
                    return Err("文件夹已被替换。请撤销原信任，核对目录后再操作。");
                }
                trusted_folder = Some(tree_identity.unwrap_or_else(|| identity.clone()));
            }
        }
        let chat = self.library.chat(id)?;
        chat.service.validate()?;
        if let Some(path) = chat.workspace.as_deref().map(std::path::Path::new) {
            if !path.is_dir() || path.canonicalize().ok().as_deref() != Some(path) {
                return Err("工作目录已失效，请重新选择。");
            }
        }
        if compact {
            if !chat
                .messages
                .iter()
                .any(|m| m.role == model::Role::Assistant && !m.interrupted)
            {
                return Err("暂无可压缩的上下文。");
            }
        } else {
            if let Some(prompt) = prompt {
                chat.messages.push(prompt);
            } else {
                chat.messages.pop().ok_or("没有可重新生成的消息。")?;
            }
            chat.messages
                .push(Message::reply(chat.service.model.clone()));
            chat.updated = model::now();
        }
        let mut body = transport::body(chat, compact);
        if self.full_access.contains(&id) {
            body["policy"] = json!("unrestricted");
        }
        body["language"] = json!(if self.reply_in_english {
            "en"
        } else {
            "zh-Hans"
        });
        body["trustedFolder"] = json!(trusted_folder);
        self.failures.remove(&id);
        let (tx, rx) = mpsc::channel(128);
        let (control, controls) = mpsc::channel(1);
        let flow = Flow {
            key: key.clone(),
            control,
            steering: None,
            drain: false,
        };
        let task = self.runtime.spawn(transport::run(
            self.slots.entry(id).or_default().clone(),
            self.file.parent().unwrap().to_owned(),
            id,
            key,
            body,
            tx,
            controls,
        ));
        self.runs.insert(
            id,
            Run {
                flow: Some(flow),
                task,
                rx,
                pending: None,
                compact,
                tool: if compact {
                    "压缩上下文".into()
                } else {
                    String::new()
                },
            },
        );
        Ok(())
    }

    fn resume(&mut self, id: Uuid, key: String) -> Result<()> {
        let prompt = self
            .library
            .chat(id)?
            .queued
            .first()
            .cloned()
            .ok_or("队列已空。")?;
        self.start(id, Some(prompt), key, false)?;
        self.library.chat(id)?.queued.remove(0);
        self.runs.get_mut(&id).unwrap().flow.as_mut().unwrap().drain = true;
        Ok(())
    }

    fn save(&mut self, deleted: Option<Uuid>) {
        let incremental = self.persisted && self.storage_error.is_none();
        let ids = if incremental {
            self.changed.as_ref()
        } else {
            None
        };
        self.storage_error = storage::save(&self.file, &mut self.library, ids, deleted).err();
        if self.storage_error.is_none() {
            self.persisted = true;
        }
    }

    // Each run owns its receiver. Stop/delete drops it, so delayed chunks cannot reach a retry.
    fn poll(&mut self) -> Result<Value> {
        let mut updates = vec![];
        let mut finished = vec![];
        self.changed = Some(self.runs.keys().copied().collect());
        let mut snapshot = false;
        for (&id, run) in &mut self.runs {
            let chat = self.library.chat(id)?;
            let message = chat.messages.last_mut().ok_or("找不到回复。")?;
            let mut delta = String::new();
            let mut supplement = None;
            let mut done = false;
            for _ in 0..128 {
                let result = match run.rx.try_recv() {
                    Ok(Event::Delta(text)) => {
                        if !run.compact {
                            delta.push_str(&text);
                        }
                        continue;
                    }
                    Ok(Event::Request(request, send)) => {
                        run.pending = Some((request, send));
                        break;
                    }
                    Ok(Event::Dismiss(request)) => {
                        if run.pending.as_ref().is_some_and(|(a, _)| a.id == request) {
                            run.pending = None;
                        }
                        continue;
                    }
                    Ok(Event::Stats(usage)) => {
                        chat.usage = Some(usage);
                        continue;
                    }
                    Ok(Event::Step(step)) => {
                        if !run.compact && message.steps.len() < 512 {
                            message.steps.push(step);
                            snapshot = true;
                        }
                        continue;
                    }
                    Ok(Event::Steered(item)) => {
                        if let Some(flow) = &mut run.flow {
                            if flow.steering == Some(item) {
                                if let Some(i) = chat.queued.iter().position(|q| q.id == item) {
                                    supplement = Some(chat.queued.remove(i).text);
                                    snapshot = true;
                                }
                                flow.steering = None;
                            }
                        }
                        continue;
                    }
                    Ok(Event::Tool(name)) => {
                        run.tool = name;
                        continue;
                    }
                    Ok(Event::End(r)) => r,
                    Err(TryRecvError::Empty) => break,
                    Err(TryRecvError::Disconnected) => Err("连接意外中断。"),
                };
                if let Err(error) = result {
                    self.failures.insert(id, error);
                } else if run.compact {
                    // Compaction completed without adding a chat message.
                } else if message.text.trim().is_empty() && delta.trim().is_empty() {
                    self.failures
                        .insert(id, "模型未返回文字，请重试或更换模型。");
                } else {
                    message.interrupted = false;
                }
                done = true;
                finished.push(id);
                break;
            }
            if done || !delta.is_empty() {
                message.text.push_str(&delta);
                updates.push(json!({"chat":id,"reply":message.id,"text":delta,"interrupted":message.interrupted}));
            }
            if let Some(text) = supplement {
                let i = chat.messages.len() - 2;
                let prefix = if self.reply_in_english {
                    "Additional instructions: "
                } else {
                    "补充要求："
                };
                chat.messages[i]
                    .text
                    .push_str(&format!("\n\n{prefix}{text}"));
            }
        }
        let save = !finished.is_empty() || snapshot;
        for id in finished {
            let flow = self
                .runs
                .remove(&id)
                .and_then(|r| r.flow.as_ref().filter(|f| f.drain).map(|f| f.key.clone()));
            if let Some(key) = flow {
                if !self.failures.contains_key(&id) && !self.library.chat(id)?.queued.is_empty() {
                    if let Err(err) = self.resume(id, key) {
                        self.failures.insert(id, err);
                    }
                    snapshot = true;
                }
            }
        }
        if save {
            let mut idle: Vec<_> = self
                .slots
                .iter()
                .filter(|(id, _)| !self.runs.contains_key(id))
                .filter_map(|(id, s)| Some((s.idle()?, *id)))
                .collect();
            idle.sort_unstable();
            for (_, id) in idle.into_iter().rev().skip(3) {
                self.slots.remove(&id);
            }
            self.save(None);
        }
        Ok(self.response(snapshot, if snapshot { vec![] } else { updates }))
    }

    fn response(&self, snapshot: bool, updates: Vec<Value>) -> Value {
        let mut value = json!({"active":self.runs.keys().collect::<Vec<_>>(),"updates":updates,
            "failures":self.failures,"storageError":self.storage_error});
        value["steering"] = json!(self
            .runs
            .values()
            .filter_map(|r| r.flow.as_ref()?.steering)
            .collect::<Vec<_>>());
        value["usage"] = json!(self
            .library
            .chats
            .iter()
            .filter(|c| !snapshot && self.changed.as_ref().is_some_and(|ids| ids.contains(&c.id)))
            .filter_map(|c| c.usage.as_ref().map(|usage| (c.id, usage)))
            .collect::<HashMap<_, _>>());
        value["approvals"] = json!(self
            .runs
            .iter()
            .filter_map(|(id, r)| r.pending.as_ref().map(|(a, _)| (id, a)))
            .collect::<HashMap<_, _>>());
        value["tools"] = json!(self
            .runs
            .iter()
            .filter(|(_, r)| !r.tool.is_empty())
            .map(|(id, r)| (id, &r.tool))
            .collect::<HashMap<_, _>>());
        if snapshot {
            value["fastAvailable"] = json!(self
                .library
                .chats
                .iter()
                .find(|chat| chat.id == self.library.selected)
                .is_some_and(|chat| chat.service.supports_fast()));
            if let Some(ids) = &self.changed {
                value["order"] = json!(self.library.chats.iter().map(|c| c.id).collect::<Vec<_>>());
                value["library"] = json!({"selected":self.library.selected,"projects":self.library.projects,
                  "services":self.library.services,"chats":self.library.chats.iter().filter(|c|ids.contains(&c.id)).collect::<Vec<_>>()});
            } else {
                value["library"] = json!(self.library);
            }
            value["fullAccess"] = json!(self.full_access);
        }
        value
    }

    fn cancel(&mut self, id: Uuid) {
        if let Some(mut run) = self.runs.remove(&id) {
            run.task.abort();
            // Do not report idle or permit a retry until Worker::drop ran.
            let _ = self.runtime.block_on(&mut run.task);
        }
        self.slots.remove(&id);
    }

    fn project_chat(&mut self, id: Uuid) -> Result<()> {
        let directory = self
            .library
            .projects
            .iter()
            .find(|p| p.id == id)
            .ok_or("项目不存在。")?
            .directory
            .clone();
        let current = self.library.chat(self.library.selected)?;
        let mut next = model::Chat::new(current.service.clone());
        next.project = Some(id);
        next.workspace = Some(directory);
        next.policy = model::ApprovalPolicy::Ai;
        self.library.selected = next.id;
        self.library.chats.insert(0, next);
        Ok(())
    }

    fn execute(&mut self, command: Command) -> Result<Value> {
        let current = self.library.selected;
        let mut deleted = None;
        let mut dirty = HashSet::from([current]);
        let mut revoke = None;
        let mut grant = None;
        let mut added = None;
        let mut removed_reports = Vec::new();
        let mut removed_project = None;
        match &command {
            Command::Pin { id } | Command::Rename { id, .. } | Command::Stop { id } => {
                dirty.insert(*id);
            }
            Command::RemoveProject { id } | Command::TrustProject { id, .. } => {
                dirty.extend(
                    self.library
                        .chats
                        .iter()
                        .filter(|c| c.project == Some(*id))
                        .map(|c| c.id),
                );
            }
            Command::Shutdown | Command::Save => dirty.extend(self.runs.keys().copied()),
            _ => {}
        }
        match command {
            Command::Open { .. } => return Err("对话文件已打开。"),
            Command::Verify { id, service, key } => return self.verify(id, service, key),
            Command::Verification { id } => return self.verification(id),
            Command::CancelVerification { id } => {
                if self.probe.as_ref().is_some_and(|(token, _)| *token == id) {
                    self.probe = None;
                }
                return Ok(json!({}));
            }
            Command::Poll => return self.poll(),
            Command::Language { english } => {
                self.reply_in_english = english;
                return Ok(self.response(false, vec![]));
            }
            Command::Save => {}
            Command::Shutdown => {
                self.full_access.clear();
                for id in self.runs.keys().copied().collect::<Vec<_>>() {
                    self.cancel(id);
                }
                self.slots.clear();
                self.probe = None;
            }
            Command::Fast { enabled } => {
                if self.runs.contains_key(&current) {
                    return Err("请在本轮结束后调整速度。");
                }
                let chat = self.library.chat(current)?;
                if enabled && !chat.service.supports_fast() {
                    return Err("该模型不支持 Fast。");
                }
                chat.fast = enabled;
            }
            Command::Thinking { thinking } => {
                if self.runs.contains_key(&current) {
                    return Err("请在本轮结束后调整思考强度。");
                }
                let chat = self.library.chat(current)?;
                if !chat.service.thinking_levels().contains(&thinking) {
                    return Err("当前模型不支持此思考强度。");
                }
                chat.thinking = thinking;
            }
            Command::Workspace { directory } => {
                if self.runs.contains_key(&current) {
                    return Err("请在本轮结束后切换工作目录。");
                }
                let workspace = directory
                    .map(|path| {
                        if !path.is_absolute() || !path.is_dir() {
                            return Err("请选择可访问的文件夹。");
                        }
                        path.canonicalize()
                            .ok()
                            .and_then(|v| v.into_os_string().into_string().ok())
                            .ok_or("无法打开工作目录。")
                    })
                    .transpose()?;
                let chat = self.library.chat(current)?;
                if chat.project.is_some() {
                    return Err("项目对话的工作目录由项目管理。");
                }
                chat.worktree = None;
                chat.workspace = workspace;
                self.full_access.remove(&current);
                self.slots.remove(&current);
            }
            Command::Mode { mode } => {
                if self.library.chat(current)?.supervisor.is_some()
                    && !matches!(mode, model::ToolMode::Read | model::ToolMode::Chat)
                {
                    return Err("子任务仅支持只读或纯聊天。");
                }
                if self.runs.contains_key(&current) {
                    return Err("请在本轮结束后切换工具。");
                }
                self.library.chat(current)?.mode = mode;
                self.full_access.remove(&current);
                self.slots.remove(&current);
            }
            Command::Compact { key } => self.start(current, None, key, true)?,
            Command::Fork { id } => {
                let source = self.library.chat(current)?;
                let index = source
                    .messages
                    .iter()
                    .position(|m| m.id == id && m.role == model::Role::Assistant && !m.interrupted)
                    .ok_or("请选择已完成的回复。")?;
                let mut fork = model::Chat::new(source.service.clone());
                fork.parent = Some(current);
                let prefix = if self.reply_in_english {
                    "Branch · "
                } else {
                    "分支 · "
                };
                // Repeated forks should remain distinguishable in the tree and sidebar.
                let prompt = source.messages[index - 1].text.trim();
                let title = if prompt.is_empty() {
                    source.name.trim_start_matches(prefix)
                } else {
                    prompt.lines().next().unwrap_or_default()
                };
                fork.name = format!(
                    "{prefix}{} · {}",
                    (index + 1) / 2,
                    title.chars().take(24).collect::<String>()
                )
                .trim_end_matches(" · ")
                .to_owned();
                fork.messages = source.messages[..=index].to_vec();
                fork.fast = source.fast;
                fork.thinking = source.thinking.clone();
                fork.policy = source.policy.clone();
                fork.mode = source.mode.clone();
                fork.project = source.project;
                fork.worktree = source.worktree.clone();
                fork.workspace = source.workspace.clone();
                self.library.selected = fork.id;
                self.library.chats.insert(0, fork);
            }
            Command::FullAccess { id } => {
                if id != current || self.runs.contains_key(&id) {
                    return Err("请在当前对话空闲时确认完全访问。");
                }
                let chat = self.library.chat(id)?;
                if chat.supervisor.is_some()
                    || !matches!(chat.mode, model::ToolMode::Standard | model::ToolMode::Full)
                {
                    return Err("当前工具模式不支持完全访问。");
                }
                self.full_access.insert(id);
                self.slots.remove(&id);
            }
            Command::Policy { policy } => {
                if self.runs.contains_key(&current) {
                    return Err("请在本轮结束后调整工具审批。");
                }
                self.library.chat(current)?.policy = policy;
                self.full_access.remove(&current);
                self.slots.remove(&current);
            }
            Command::Decide {
                id,
                request,
                allow,
                choice,
            } => {
                if let Some(run) = self.runs.get_mut(&id) {
                    if run.pending.as_ref().is_some_and(|(a, _)| a.id == request) {
                        if let Some((_, tx)) = run.pending.take() {
                            let _ = tx.send(transport::Decision { allow, choice });
                        }
                    }
                }
                return Ok(self.response(false, vec![]));
            }
            Command::Select { id } => {
                self.library.chat(id)?;
                self.library.selected = id;
                if self.persisted && self.storage_error.is_none() {
                    self.storage_error = storage::select(&self.file, id).err();
                    let mut response = self.response(false, vec![]);
                    response["selected"] = json!(id);
                    response["fastAvailable"] =
                        json!(self.library.chat(id)?.service.supports_fast());
                    return Ok(response);
                }
            }
            Command::Append {
                text,
                images,
                files,
                steer,
            } => {
                let run = self
                    .runs
                    .get_mut(&current)
                    .ok_or("本轮已结束，请直接发送。")?;
                let flow = run.flow.as_mut().ok_or("请稍后重试。")?;
                let chat = self.library.chat(current)?;
                if chat.queued.len() >= 12 {
                    return Err("每个对话最多排队 12 条消息。");
                }
                let item = Message::prompt(text, images, files)?;
                if steer {
                    let reply = chat.messages.last().ok_or("本轮已结束，请直接发送。")?.id;
                    flow.steer(run.compact, reply, &item)?;
                    chat.queued.insert(0, item);
                } else {
                    chat.queued.push(item);
                }
                flow.drain = true;
            }
            Command::Steer { id, reply } => {
                let chat = self.library.chat(current)?;
                let run = self
                    .runs
                    .get_mut(&current)
                    .ok_or("本轮已结束，请直接发送。")?;
                if chat.messages.last().map(|m| m.id) != Some(reply) {
                    return Err("本轮已结束，请直接发送。");
                }
                let index = chat
                    .queued
                    .iter()
                    .position(|m| m.id == id)
                    .ok_or("此消息已发出。")?;
                let flow = run.flow.as_mut().ok_or("请稍后重试。")?;
                flow.steer(run.compact, reply, &chat.queued[index])?;
                // Keep the original message until Pi acknowledges it. If the turn
                // ends first, it is next in line, with the other messages in order.
                chat.queued[..=index].rotate_right(1);
                flow.drain = true;
            }
            Command::Unqueue { id } => {
                if self
                    .runs
                    .get(&current)
                    .and_then(|r| r.flow.as_ref()?.steering)
                    == Some(id)
                {
                    return Err("补充内容已交给 Pi。");
                }
                let chat = self.library.chat(current)?;
                let i = chat
                    .queued
                    .iter()
                    .position(|m| m.id == id)
                    .ok_or("此消息已发出。")?;
                chat.queued.remove(i);
            }
            Command::Resume { key } => self.resume(current, key)?,
            Command::AddProject { directory, trusted } => {
                if !directory.is_absolute() {
                    return Err("请选择本地文件夹。");
                }
                let directory = directory
                    .canonicalize()
                    .ok()
                    .and_then(|p| p.into_os_string().into_string().ok())
                    .ok_or("请选择可访问的文件夹。")?;
                let fingerprint = model::Project::fingerprint(&directory)?;
                if self
                    .library
                    .projects
                    .iter()
                    .any(|p| p.directory == directory)
                {
                    return Err("该文件夹已添加，请从左栏的项目中新建对话。");
                }
                let id = Uuid::new_v4();
                self.library.projects.insert(
                    0,
                    model::Project {
                        id,
                        directory,
                        identity: trusted.then_some(fingerprint),
                    },
                );
                added = Some(id);
                self.project_chat(id)?;
            }
            Command::Worktree { id, request } => {
                // Only bind an app-created checkout of this project's repository.
                // No arbitrary client-supplied paths may inherit folder trust.
                let invalid = "无法验证工作树与项目的关联。";
                let project = self
                    .library
                    .projects
                    .iter()
                    .find(|p| p.id == id)
                    .ok_or("项目不存在。")?;
                let base = self
                    .file
                    .parent()
                    .ok_or(invalid)?
                    .canonicalize()
                    .map_err(|_| invalid)?;
                let folder = base
                    .join("Worktrees")
                    .join(id.to_string())
                    .join(request.to_string());
                let directory = folder.to_str().ok_or(invalid)?.to_owned();
                let identity = model::Project::fingerprint(&directory)?;
                let link = folder.join(".git");
                let git_file = std::fs::read_to_string(&link).map_err(|_| invalid)?;
                let admin = PathBuf::from(
                    git_file
                        .trim_end()
                        .strip_prefix("gitdir: ")
                        .ok_or(invalid)?,
                );
                let registry = PathBuf::from(&project.directory).join(".git/worktrees");
                if admin.parent() != Some(registry.as_path())
                    || admin.canonicalize().ok().as_ref() != Some(&admin)
                    || std::fs::read_to_string(admin.join("gitdir"))
                        .map_err(|_| invalid)?
                        .trim_end()
                        != link.to_str().ok_or(invalid)?
                    || self
                        .library
                        .chats
                        .iter()
                        .any(|c| c.workspace.as_ref() == Some(&directory))
                {
                    return Err(invalid);
                }
                self.project_chat(id)?;
                let chat = self.library.chat(self.library.selected)?;
                chat.workspace = Some(directory);
                chat.worktree = Some(model::Worktree {
                    id: request,
                    identity,
                });
            }
            Command::ProjectChat { id } => self.project_chat(id)?,
            Command::TrustProject { id, trusted } => {
                let project = self
                    .library
                    .projects
                    .iter_mut()
                    .find(|p| p.id == id)
                    .ok_or("项目不存在。")?;
                let identity = if trusted {
                    Some(model::Project::fingerprint(&project.directory)?)
                } else {
                    None
                };
                if trusted {
                    grant = Some(id);
                } else {
                    revoke = Some(id);
                }
                project.identity = identity;
                let ids: Vec<_> = self
                    .library
                    .chats
                    .iter()
                    .filter(|c| c.project == Some(id))
                    .map(|c| c.id)
                    .collect();
                for chat in ids {
                    if !trusted {
                        self.cancel(chat);
                        self.full_access.remove(&chat);
                    } else {
                        self.slots.remove(&chat);
                    }
                }
            }
            Command::RemoveProject { id } => {
                if self
                    .library
                    .chats
                    .iter()
                    .any(|c| c.project == Some(id) && self.runs.contains_key(&c.id))
                {
                    return Err("请先停止该项目中运行的对话。");
                }
                if !self.library.projects.iter().any(|p| p.id == id) {
                    return Err("项目不存在。");
                }
                removed_project = Some(id);
                revoke = Some(id);
                self.library.projects.retain(|p| p.id != id);
                for chat in self
                    .library
                    .chats
                    .iter_mut()
                    .filter(|c| c.project == Some(id))
                {
                    self.slots.remove(&chat.id);
                    self.full_access.remove(&chat.id);
                    chat.project = None;
                }
            }
            Command::Project => {
                let chat = self.library.chat(current)?;
                let mut next = model::Chat::new(chat.service.clone());
                next.project = chat.project;
                next.worktree = chat.worktree.clone();
                next.workspace = chat.workspace.clone();
                next.policy = chat.policy.clone();
                next.mode = chat.mode.clone();
                next.thinking = chat.thinking.clone();
                self.library.selected = next.id;
                self.library.chats.insert(0, next);
            }
            Command::Delegate { text, key } => {
                let item = Message::prompt(text, vec![], vec![])?;
                let parent = self.library.chat(current)?;
                if parent.mode == model::ToolMode::Chat
                    || parent.policy == model::ApprovalPolicy::Disabled
                    || parent.supervisor.is_some()
                {
                    return Err("请在允许工具的主对话中启动子任务。");
                }
                let mut child = model::Chat::new(parent.service.clone());
                child.name = format!(
                    "{} · {}",
                    if self.reply_in_english {
                        "Subtask"
                    } else {
                        "子任务"
                    },
                    item.text.chars().take(22).collect::<String>()
                );
                child.supervisor = Some(current);
                child.project = parent.project;
                child.worktree = parent.worktree.clone();
                child.workspace = if let Some(path) = &parent.workspace {
                    Some(path.clone())
                } else {
                    let dir = self
                        .file
                        .parent()
                        .unwrap()
                        .join("Sessions")
                        .join(current.to_string());
                    std::fs::create_dir_all(&dir).map_err(|_| "无法创建会话工作目录。")?;
                    Some(
                        dir.canonicalize()
                            .map_err(|_| "无法读取会话工作目录。")?
                            .to_string_lossy()
                            .into_owned(),
                    )
                };
                child.fast = parent.fast;
                child.thinking = parent.thinking.clone();
                child.policy = parent.policy.clone();
                child.mode = model::ToolMode::Read;
                let id = child.id;
                self.library.chats.insert(0, child);
                if let Err(e) = self.start(id, Some(item), key, false) {
                    self.library.chats.remove(0);
                    return Err(e);
                }
                self.library.selected = id;
            }
            Command::ImportHistory {
                origin,
                name,
                updated,
                turns,
            } => {
                if origin.is_empty()
                    || origin.len() > 128
                    || !updated.is_finite()
                    || turns.is_empty()
                {
                    return Err("无法读取 Pi 会话，已保留原文件。");
                }
                let mut messages = Vec::new();
                for [question, answer] in turns {
                    if answer.trim().is_empty() {
                        return Err("无法读取 Pi 会话，已保留原文件。");
                    }
                    messages.push(Message::prompt(question, vec![], vec![])?);
                    let mut reply = Message::reply("Pi".into());
                    reply.text = answer;
                    reply.interrupted = false;
                    messages.push(reply);
                }
                // Source data can never supply an app UUID, workspace, tool call or grant.
                let service = self.library.chat(current)?.service.clone();
                let existing = self
                    .library
                    .chats
                    .iter_mut()
                    .find(|c| c.pi_origin.as_ref() == Some(&origin));
                let mut new_chat = model::Chat::new(service);
                let is_new = existing.is_none();
                let chat = if let Some(chat) = existing {
                    if self.runs.contains_key(&chat.id)
                        || !chat.queued.is_empty()
                        || chat.messages.len() > messages.len()
                        || chat.messages.iter().zip(&messages).any(|(a, b)| {
                            a.text != b.text
                                || a.interrupted
                                || !a.files.is_empty()
                                || !a.images.is_empty()
                        })
                    {
                        return Err("会话已变动，保留墨问中的版本。");
                    }
                    chat
                } else {
                    new_chat.pi_origin = Some(origin);
                    new_chat.name = name;
                    &mut new_chat
                };
                let old = (chat.messages.len(), chat.updated);
                chat.messages.extend(messages.into_iter().skip(old.0));
                chat.updated = updated.min(model::now());
                let id = chat.id;
                dirty.insert(id);
                if is_new {
                    self.library.chats.push(new_chat);
                }
                self.changed = Some(dirty);
                self.save(None);
                if let Some(error) = self.storage_error {
                    if is_new {
                        self.library.chats.retain(|c| c.id != id);
                    } else {
                        let chat = self.library.chat(id)?;
                        chat.messages.truncate(old.0);
                        chat.updated = old.1;
                    }
                    return Err(error);
                }
                return Ok(self.response(true, vec![]));
            }
            Command::Create => {
                let service = self.library.chat(current)?.service.clone();
                self.library.create(service);
            }
            Command::Rename { id, name } => self.library.chat(id)?.name = name.trim().to_owned(),
            Command::Pin { id } => {
                let chat = self.library.chat(id)?;
                chat.pinned = !chat.pinned;
            }
            Command::Configure { service } => {
                if self.runs.contains_key(&current) {
                    return Err("请在本轮结束后切换模型。");
                }
                service.validate()?;
                let chat = self.library.chat(current)?;
                let levels = service.thinking_levels();
                if !levels.contains(&chat.thinking) {
                    chat.thinking = levels[0].clone();
                }
                if chat.service != service {
                    chat.fast = false;
                    self.full_access.remove(&current);
                }
                chat.service = service.clone();
                self.slots.remove(&current);
                if !self.library.services.contains(&service) {
                    self.library.services.push(service);
                }
            }
            Command::Delete { id } => {
                deleted = Some(id);
                self.full_access.remove(&id);
                let chat = self.library.chat(id)?;
                let service = chat.service.clone();
                if let Some(project) = chat.project {
                    removed_reports.extend(chat.messages.iter().map(|m| (project, m.id)));
                }
                self.cancel(id);
                self.failures.remove(&id);
                self.library.chats.retain(|c| c.id != id);
                if self.library.chats.is_empty() {
                    self.library.create(service);
                } else if current == id {
                    self.library.selected = self.library.chats[0].id;
                }
            }
            Command::Stop { id } => {
                self.cancel(id);
            }
            Command::Send {
                text,
                images,
                files,
                key,
            } => self.start(
                current,
                Some(Message::prompt(text, images, files)?),
                key,
                false,
            )?,
            Command::Retry { key } => self.start(current, None, key, false)?,
        }
        dirty.insert(self.library.selected);
        self.changed = Some(dirty);
        // A failed database commit must not resurrect a revoked grant on restart.
        if let Some(id) = revoke {
            let marker = self.file.with_file_name(format!("revoked-{id}"));
            let _ = std::fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(marker)
                .and_then(|f| f.sync_all());
        }
        self.save(deleted);
        if let Some(id) = added.filter(|_| self.storage_error.is_some()) {
            self.library.projects.retain(|p| p.id != id);
            self.library.chats.retain(|c| c.project != Some(id));
            self.library.selected = current;
        }
        if let Some(id) = removed_project.filter(|_| self.storage_error.is_none()) {
            if changes::remove_project(self.file.parent().unwrap(), id).is_err() {
                self.storage_error = Some("项目已移除，部分本地检查点未能清除。");
            }
        }
        if self.storage_error.is_none() && !removed_reports.is_empty() {
            let retained: HashSet<_> = self
                .library
                .chats
                .iter()
                .flat_map(|c| c.messages.iter().map(|m| m.id))
                .collect();
            for (project, reply) in removed_reports {
                if !retained.contains(&reply) {
                    changes::remove(self.file.parent().unwrap(), project, reply);
                }
            }
        }
        if let Some(id) = grant {
            let marker = self.file.with_file_name(format!("revoked-{id}"));
            if self.storage_error.is_none()
                && marker.exists()
                && std::fs::remove_file(marker).is_err()
            {
                self.storage_error = Some(model::WRITE);
            }
            if self.storage_error.is_some() {
                if let Some(p) = self.library.projects.iter_mut().find(|p| p.id == id) {
                    p.identity = None;
                }
            }
        }
        if let Some(id) = deleted.filter(|_| self.storage_error.is_none()) {
            let mut folder = self.file.parent().unwrap().to_path_buf();
            for name in ["Agent", "sessions", &id.to_string()] {
                folder.push(name);
                if !folder.symlink_metadata().is_ok_and(|m| m.is_dir()) {
                    return Ok(self.response(true, vec![]));
                }
            }
            let suffix = format!("_{id}.jsonl");
            for entry in std::fs::read_dir(&folder).into_iter().flatten().flatten() {
                if entry.file_name().to_string_lossy().ends_with(&suffix)
                    && entry.file_type().is_ok_and(|t| t.is_file())
                    && std::fs::remove_file(entry.path()).is_err()
                {
                    self.storage_error = Some("无法清理此对话的 Pi 历史。");
                }
            }
        }
        Ok(self.response(true, vec![]))
    }
}

struct Handle(Option<Backend>);

impl Handle {
    fn dispatch(&mut self, data: &[u8]) -> Result<Value> {
        let command = serde_json::from_slice(data).map_err(|_| "无法解析对话指令。")?;
        match (&mut self.0, command) {
            (Some(engine), cmd) => engine.execute(cmd),
            (None, Command::Open { directory, initial }) => {
                let engine = Backend::open(directory, initial)?;
                let snapshot = engine.response(true, vec![]);
                self.0 = Some(engine);
                Ok(snapshot)
            }
            _ => Err("请先打开对话文件。"),
        }
    }
}

#[no_mangle]
unsafe extern "C" fn mowen_select_pi_runtime(directory: *const c_char) -> i32 {
    if directory.is_null() {
        return 0;
    }
    match CStr::from_ptr(directory).to_str() {
        Ok(path) => i32::from(transport::select_runtime(PathBuf::from(path))),
        Err(_) => 0,
    }
}

// Only the Swift main actor owns the opaque handle. Worker tasks never borrow it.
#[no_mangle]
extern "C" fn mowen_new() -> *mut Handle {
    Box::into_raw(Box::new(Handle(None)))
}

#[no_mangle]
unsafe extern "C" fn mowen_call(handle: *mut Handle, request: *const c_char) -> *mut c_char {
    if handle.is_null() || request.is_null() {
        return std::ptr::null_mut();
    }
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        (*handle).dispatch(CStr::from_ptr(request).to_bytes())
    }));
    let reply = match result {
        Ok(Ok(value)) => value,
        Ok(Err(error)) => json!({"error":error}),
        Err(_) => json!({"fatal":"后端异常，请重新打开墨问。"}),
    };
    CString::new(reply.to_string()).map_or(std::ptr::null_mut(), CString::into_raw)
}

#[no_mangle]
unsafe extern "C" fn mowen_free(value: *mut c_char) {
    if !value.is_null() {
        drop(CString::from_raw(value));
    }
}

#[no_mangle]
unsafe extern "C" fn mowen_close(handle: *mut Handle) {
    if !handle.is_null() {
        drop(Box::from_raw(handle));
    }
}

#[cfg(test)]
mod tests;
