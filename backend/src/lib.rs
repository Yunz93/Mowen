mod model;
mod transport;

use model::{Library, Message, Result, Service};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::HashMap,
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
    Append {
        text: String,
        images: Vec<String>,
        files: Vec<model::Attachment>,
        steer: bool,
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
    runs: HashMap<Uuid, Run>,
    slots: HashMap<Uuid, transport::Slot>,
    probe: Option<(Uuid, Run)>,
    failures: HashMap<Uuid, &'static str>,

    runtime: Runtime,
    storage_error: Option<&'static str>,
}

impl Backend {
    fn open(directory: PathBuf, initial: Library) -> Result<Self> {
        let file = directory.join("chats.json");
        let mut library = Library::load(&file, initial)?;
        for chat in &mut library.chats {
            let levels = chat.service.thinking_levels();
            if !levels.contains(&chat.thinking) {
                chat.thinking = levels[0].clone();
            }
        }
        for project in &mut library.projects {
            if project.identity.is_some()
                && model::Project::fingerprint(&project.directory).ok() != project.identity
            {
                project.identity = None;
            }
        }
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .map_err(|_| "无法启动后端。")?;
        Ok(Self {
            reply_in_english: false,
            file,
            library,
            runs: HashMap::new(),
            slots: HashMap::new(),
            probe: None,
            failures: HashMap::new(),

            runtime,
            storage_error: None,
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
                trusted_folder = Some(identity.clone());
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

    fn save(&mut self) {
        self.storage_error = self.library.save(&self.file).err();
    }

    // Each run owns its receiver. Stop/delete drops it, so delayed chunks cannot reach a retry.
    fn poll(&mut self) -> Result<Value> {
        let mut updates = vec![];
        let mut finished = vec![];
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
            self.save();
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
            value["library"] = json!(self.library);
        }
        value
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
                self.runs.clear();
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
                chat.workspace = workspace;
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
                fork.name = prefix.to_owned() + &source.name;
                if source.name.is_empty() {
                    fork.name += &source.messages[0].text.chars().take(18).collect::<String>();
                }
                fork.messages = source.messages[..=index].to_vec();
                fork.fast = source.fast;
                fork.thinking = source.thinking.clone();
                fork.policy = source.policy.clone();
                fork.mode = source.mode.clone();
                fork.project = source.project;
                fork.workspace = source.workspace.clone();
                self.library.selected = fork.id;
                self.library.chats.insert(0, fork);
            }
            Command::Policy { policy } => {
                if self.runs.contains_key(&current) {
                    return Err("请在本轮结束后调整工具审批。");
                }
                self.library.chat(current)?.policy = policy;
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
                    if run.compact
                        || !item.images.is_empty()
                        || !item.files.is_empty()
                        || flow.steering.is_some()
                    {
                        return Err("当前仅支持排队发送。");
                    }
                    let reply = chat.messages.last().unwrap().id;
                    if flow
                        .control
                        .try_send(json!({"steer":true,"reply":reply,"id":item.id,"text":item.text}))
                        .is_ok()
                    {
                        flow.steering = Some(item.id);
                    }
                    chat.queued.insert(0, item);
                } else {
                    chat.queued.push(item);
                }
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
                self.project_chat(id)?;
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
                for chat in self.library.chats.iter().filter(|c| c.project == Some(id)) {
                    // Revocation also cancels queued approvals in an active worker.
                    if !trusted {
                        self.runs.remove(&chat.id);
                    }
                    self.slots.remove(&chat.id);
                }
                project.identity = identity;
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
                self.library.projects.retain(|p| p.id != id);
                for chat in self
                    .library
                    .chats
                    .iter_mut()
                    .filter(|c| c.project == Some(id))
                {
                    self.slots.remove(&chat.id);
                    chat.project = None;
                }
            }
            Command::Project => {
                let chat = self.library.chat(current)?;
                let mut next = model::Chat::new(chat.service.clone());
                next.project = chat.project;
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
                }
                chat.service = service.clone();
                self.slots.remove(&current);
                if !self.library.services.contains(&service) {
                    self.library.services.push(service);
                }
            }
            Command::Delete { id } => {
                deleted = Some(id);
                let service = self.library.chat(id)?.service.clone();
                self.runs.remove(&id);
                self.slots.remove(&id);
                self.failures.remove(&id);
                self.library.chats.retain(|c| c.id != id);
                if self.library.chats.is_empty() {
                    self.library.create(service);
                } else if current == id {
                    self.library.selected = self.library.chats[0].id;
                }
            }
            Command::Stop { id } => {
                self.runs.remove(&id);
                self.slots.remove(&id);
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
        self.save();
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
