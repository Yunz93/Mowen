// SPDX-License-Identifier: MPL-2.0
use super::*;
use serde::Deserialize;

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "lowercase")]
pub(super) enum Command {
    Open {
        directory: PathBuf,
        initial: Library,
    },
    OpenAiRoutes {
        routes: HashMap<String, String>,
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
    Dynamic {
        dynamic: groups::dynamic::Action,
    },
    Team {
        team: groups::team::Action,
    },
    Group {
        action: groups::Action,
    },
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
        #[serde(default)]
        documents: HashMap<String, String>,
        key: String,
    },
    Delegate {
        text: String,
        key: String,
    },
    Project,
    ArchiveChat {
        id: Uuid,
        destination: Destination,
    },
    StartChat {
        destination: Destination,
        group: Option<groups::NewGroup>,
    },
    AddProject {
        directory: PathBuf,
        trusted: bool,
    },
    Worktree {
        id: Uuid,
        request: Uuid,
    },
    ProjectPreferences {
        id: Uuid,
        service: Option<Service>,
        mode: Option<model::ToolMode>,
    },
    ProjectChat {
        id: Uuid,
    },
    TrustProject {
        id: Uuid,
        trusted: bool,
    },
    DetachProject {
        id: Uuid,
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
        #[serde(default)]
        documents: HashMap<String, String>,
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
    SelectBot {
        id: Uuid,
        bot: Option<Uuid>,
    },
    Configure {
        service: Service,
    },
    Send {
        #[serde(default)]
        documents: HashMap<String, String>,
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
        #[serde(default)]
        documents: HashMap<String, String>,
        key: String,
    },
}

const FOLDER_CHANGED: &str = "文件夹已变化，请重新选择项目或目录。";

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase", deny_unknown_fields)]
pub(super) enum Destination {
    Independent,
    Existing {
        id: Uuid,
        fingerprint: String,
    },
    New {
        directory: PathBuf,
        fingerprint: String,
        trusted: bool,
    },
}

impl Backend {
    fn prepare_project(
        &self,
        directory: PathBuf,
        trusted: bool,
        expected: Option<String>,
    ) -> Result<model::Project> {
        if !directory.is_absolute() {
            return Err("请选择本地文件夹。");
        }
        let path = directory
            .canonicalize()
            .ok()
            .and_then(|p| p.into_os_string().into_string().ok())
            .ok_or("请选择可访问的文件夹。")?;
        let fingerprint = model::Project::fingerprint(&path)?;
        if expected
            .is_some_and(|value| value != fingerprint || directory != std::path::Path::new(&path))
        {
            return Err(FOLDER_CHANGED);
        }
        if self.library.projects.iter().any(|p| p.directory == path) {
            return Err("该文件夹已添加，请使用已有项目。");
        }
        Ok(model::Project {
            id: Uuid::new_v4(),
            directory: path,
            identity: trusted.then_some(fingerprint),
            service: None,
            mode: None,
        })
    }

    fn resolve_destination(
        &self,
        destination: Destination,
    ) -> Result<(Option<model::Project>, Option<Uuid>)> {
        Ok(match destination {
            Destination::Independent => (None, None),
            Destination::Existing { id, fingerprint } => {
                let p = self
                    .library
                    .projects
                    .iter()
                    .find(|p| p.id == id)
                    .ok_or("项目已移除，请重选。")?;
                if model::Project::fingerprint(&p.directory)? != fingerprint
                    || p.identity
                        .as_ref()
                        .is_some_and(|value| *value != fingerprint)
                {
                    return Err(FOLDER_CHANGED);
                }
                (None, Some(id))
            }
            Destination::New {
                directory,
                fingerprint,
                trusted,
            } => (
                Some(self.prepare_project(directory, trusted, Some(fingerprint))?),
                None,
            ),
        })
    }

    // Validate the entire destination and roster before publishing either object.
    // The normal execute/save boundary commits both in one SQLite transaction.
    fn attach_chat(
        &mut self,
        new: Option<model::Project>,
        existing: Option<Uuid>,
        group: Option<groups::NewGroup>,
    ) -> Result<()> {
        let project = new.as_ref().or_else(|| {
            self.library
                .projects
                .iter()
                .find(|p| Some(p.id) == existing)
        });
        let chat = match group {
            Some(g) => g.initial().build(&self.library.bots, project)?,
            None => self.project_dialog(project.ok_or("请选择项目。")?)?,
        };
        if let Some(project) = new {
            self.library.projects.insert(0, project);
        }
        self.library.selected = chat.id;
        self.library.chats.insert(0, chat);
        Ok(())
    }

    pub(super) fn execute(&mut self, command: Command) -> Result<Value> {
        let current = self.library.selected;
        if matches!(
            &command,
            Command::Append { .. }
                | Command::Resume { .. }
                | Command::Delegate { .. }
                | Command::Fork { .. }
                | Command::Workspace { .. }
                | Command::Mode { .. }
                | Command::Compact { .. }
                | Command::Send { .. }
                | Command::Retry { .. }
                | Command::FullAccess { .. }
                | Command::Policy { .. }
        ) && self.library.chat(current)?.group.is_some()
        {
            return Err("请使用群聊操作。");
        }
        let mut deleted = Vec::new();
        let mut dirty = HashSet::from([current]);
        let mut revoke = None;
        let mut grant = None;
        let mut added = None;
        let mut created = None;
        let mut archived_workspace = None;
        // Model overrides and Bot changes must keep the same client and grants
        // until the new conversation settings have been committed.
        let previous_assistant = match &command {
            Command::SelectBot { .. } | Command::Configure { .. } => {
                let count = self.library.services.len();
                let chat = self.library.chat(current)?;
                let revoke_access = match &command {
                    Command::Configure { service } => service != &chat.service,
                    _ => true,
                };
                Some((
                    chat.assistant.clone(),
                    chat.service.clone(),
                    chat.thinking.clone(),
                    chat.fast,
                    count,
                    revoke_access,
                ))
            }
            _ => None,
        };
        let mut removed_reports = Vec::new();
        let mut removed_project = None;
        let mut detached = None;
        match &command {
            Command::Pin { id } | Command::Rename { id, .. } | Command::Stop { id } => {
                dirty.insert(*id);
            }
            Command::TrustProject { id, .. } => {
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
            Command::Dynamic { dynamic } => return self.dynamic_command(dynamic),
            Command::Team { team } => return self.team_command(team),
            Command::Group { action } => return self.group_command(action),
            Command::Open { .. } => return Err("对话文件已打开。"),
            Command::OpenAiRoutes { routes } => {
                self.openai_routes = routes;
                return Ok(json!({}));
            }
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
                for id in self.dynamic.keys().copied().collect::<Vec<_>>() {
                    dirty.insert(id);
                    self.interrupt_dynamic(id)
                }
                for id in self.teams.keys().copied().collect::<Vec<_>>() {
                    dirty.insert(id);
                    self.interrupt_team(id);
                }
                for id in self
                    .group_jobs
                    .iter()
                    .map(|j| j.chat)
                    .collect::<HashSet<_>>()
                {
                    dirty.insert(id);
                    self.cancel_group(id, None);
                }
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
            Command::ArchiveChat { id, destination } => {
                if current != id || self.runs.contains_key(&id) {
                    return Err("对话已切换或正在运行，请重新选择工作目录。");
                }
                let chat = self.library.chat(id)?;
                if chat.project.is_some()
                    || chat.group.is_some()
                    || chat.worktree.is_some()
                    || chat.supervisor.is_some()
                    || !chat.queued.is_empty()
                {
                    return Err("当前对话不能更改项目归属。");
                }
                let (new, existing) = self.resolve_destination(destination)?;
                let project = new
                    .as_ref()
                    .or_else(|| {
                        self.library
                            .projects
                            .iter()
                            .find(|p| Some(p.id) == existing)
                    })
                    .ok_or("请选择工作目录。")?;
                let project_id = project.id;
                let directory = project.directory.clone();
                if let Some(mut project) = new {
                    // Assigning a directory never grants trust.
                    project.identity = None;
                    added = Some(project.id);
                    self.library.projects.insert(0, project);
                }
                let chat = self.library.chat(id)?;
                archived_workspace = Some(chat.workspace.replace(directory));
                chat.project = Some(project_id);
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
            Command::Compact { key, documents } => {
                self.start(current, None, key, true, documents)?
            }
            Command::Fork { id } => {
                let source = self.library.chat(current)?;
                let index = source
                    .messages
                    .iter()
                    .position(|m| m.id == id && m.role == model::Role::Assistant && !m.interrupted)
                    .ok_or("请选择已完成的回复。")?;
                let mut fork = model::Chat::new(source.service.clone());
                fork.parent = Some(current);
                fork.assistant = source.assistant.clone();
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
                    index.div_ceil(2),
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
                if let Some(run) = self.runs.get_mut(&id).or_else(|| {
                    self.group_jobs
                        .iter_mut()
                        .filter(|j| j.chat == id)
                        .filter_map(|j| j.run.as_mut())
                        .find(|r| r.pending.as_ref().is_some_and(|(a, _)| a.id == request))
                }) {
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
            Command::Resume { key, documents } => self.resume(current, key, documents)?,
            Command::AddProject { directory, trusted } => {
                let project = self.prepare_project(directory, trusted, None)?;
                added = Some(project.id);
                self.attach_chat(Some(project), None, None)?;
            }
            Command::StartChat { destination, group } => {
                let (project, existing) = self.resolve_destination(destination)?;
                added = project.as_ref().map(|p| p.id);
                self.attach_chat(project, existing, group)?;
                created = Some(self.library.selected);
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
            Command::ProjectPreferences { id, service, mode } => {
                if let Some(value) = &service {
                    value.validate()?;
                    if !self.library.services.contains(value) {
                        return Err("请先连接模型。");
                    }
                }
                let project = self
                    .library
                    .projects
                    .iter_mut()
                    .find(|p| p.id == id)
                    .ok_or("项目不存在。")?;
                project.service = service;
                project.mode = mode;
            }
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
            Command::DetachProject { id } => {
                if self.library.chats.iter().any(|c| {
                    c.project == Some(id)
                        && (self.runs.contains_key(&c.id)
                            || self.has_dynamic(c.id)
                            || self.has_team(c.id)
                            || !c.queued.is_empty()
                            || self.group_jobs.iter().any(|j| j.chat == c.id))
                }) {
                    return Err("请先结束执行中的协作并处理排队消息。");
                }
                let index = self
                    .library
                    .projects
                    .iter()
                    .position(|p| p.id == id)
                    .ok_or("项目不存在。")?;
                let mut project = self.library.projects.remove(index);
                project.identity = None;
                revoke = Some(id);
                let mut saved = vec![];
                for chat in self
                    .library
                    .chats
                    .iter_mut()
                    .filter(|c| c.project == Some(id))
                {
                    saved.push((
                        chat.id,
                        chat.workspace.take(),
                        chat.worktree.take(),
                        chat.mode.clone(),
                        chat.policy.clone(),
                    ));
                    dirty.insert(chat.id);
                    self.slots.remove(&chat.id);
                    self.full_access.remove(&chat.id);
                    chat.project = None;
                    chat.mode = model::ToolMode::Chat;
                    chat.policy = model::ApprovalPolicy::Always;
                }
                detached = Some((index, project, saved));
            }
            Command::RemoveProject { id } => {
                if self.library.chats.iter().any(|c| {
                    c.project == Some(id)
                        && (self.runs.contains_key(&c.id)
                            || self.has_dynamic(c.id)
                            || self.has_team(c.id)
                            || self.group_jobs.iter().any(|j| j.chat == c.id))
                }) {
                    return Err("请先停止该项目中运行的对话。");
                }
                let index = self
                    .library
                    .projects
                    .iter()
                    .position(|p| p.id == id)
                    .ok_or("项目不存在。")?;
                let project = self.library.projects.remove(index);
                revoke = Some(id);
                // Move, rather than clone, potentially large transcripts. Retain their
                // positions until the project header and all message rows commit.
                let mut removed = Vec::new();
                for (pos, chat) in std::mem::take(&mut self.library.chats)
                    .into_iter()
                    .enumerate()
                {
                    if chat.project == Some(id) {
                        deleted.push(chat.id);
                        self.slots.remove(&chat.id);
                        self.full_access.remove(&chat.id);
                        removed.push((pos, chat));
                    } else {
                        self.library.chats.push(chat);
                    }
                }
                let needs_composer = self.library.chats.is_empty();
                if let Some((_, selected)) = removed.iter().find(|(_, c)| c.id == current) {
                    self.select_after_deletion(selected.general_service().clone());
                }
                removed_project = Some((index, project, removed, needs_composer));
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
                if let Err(e) = self.start(id, Some(item), key, false, HashMap::new()) {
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
                let service = self.library.chat(current)?.general_service().clone();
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
                self.save(&[]);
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
                let service = self.library.chat(current)?.general_service().clone();
                self.library.create(service);
            }
            Command::Rename { id, name } => self.library.chat(id)?.name = name.trim().to_owned(),
            Command::Pin { id } => {
                let chat = self.library.chat(id)?;
                chat.pinned = !chat.pinned;
            }
            Command::SelectBot { id, bot } => {
                if current != id || self.runs.contains_key(&id) {
                    return Err("请在当前对话空闲时切换 Bot。");
                }
                let selected = bot
                    .map(|id| groups::member(&self.library.bots, id).cloned())
                    .transpose()?;
                let chat = self.library.chat(id)?;
                if chat.group.is_some() || chat.supervisor.is_some() || !chat.queued.is_empty() {
                    return Err("群聊、子任务或有排队消息时不可切换 Bot。");
                }
                let general = chat.general_service().clone();
                let service = selected.as_ref().map_or(&general, |b| &b.service).clone();
                service.validate()?;
                chat.assistant = selected.map(|bot| groups::Assistant { bot, general });
                let levels = service.thinking_levels();
                if !levels.contains(&chat.thinking) {
                    chat.thinking = levels[0].clone();
                }
                if chat.service != service {
                    chat.fast = false;
                }
                chat.service = service;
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
                if !self.library.services.contains(&service) {
                    self.library.services.push(service);
                }
            }
            Command::Delete { id } => {
                deleted.push(id);
                self.full_access.remove(&id);
                let chat = self.library.chat(id)?;
                let service = chat.general_service().clone();
                if let Some(project) = chat.project {
                    removed_reports.extend(chat.messages.iter().map(|m| (project, m.id)));
                }
                self.cancel(id);
                self.failures.remove(&id);
                self.library.chats.retain(|c| c.id != id);
                if current == id {
                    self.select_after_deletion(service);
                }
            }
            Command::Stop { id } => {
                self.cancel(id);
            }
            Command::Send {
                documents,
                text,
                images,
                files,
                key,
            } => self.start(
                current,
                Some(Message::prompt(text, images, files)?),
                key,
                false,
                documents,
            )?,
            Command::Retry { key, documents } => {
                self.start(current, None, key, false, documents)?
            }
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
        self.save(&deleted);
        let committed = self.storage_error.is_none();
        if let Some((assistant, service, thinking, fast, count, revoke_access)) = previous_assistant
        {
            if committed {
                if revoke_access {
                    self.full_access.remove(&current);
                }
                self.slots.remove(&current);
            } else {
                self.library.services.truncate(count);
                let chat = self.library.chat(current)?;
                chat.assistant = assistant;
                chat.service = service;
                chat.thinking = thinking;
                chat.fast = fast;
            }
        }
        if let Some(previous) = archived_workspace {
            if committed {
                self.full_access.remove(&current);
                self.slots.remove(&current);
            } else {
                // Restore the existing conversation before removing a failed new project.
                let chat = self.library.chat(current)?;
                chat.workspace = previous;
                chat.project = None;
            }
        }
        if let Some(id) = added.filter(|_| self.storage_error.is_some()) {
            self.library.projects.retain(|p| p.id != id);
            self.library.chats.retain(|c| c.project != Some(id));
            self.library.selected = current;
        }
        if let Some(id) = created.filter(|_| !committed && added.is_none()) {
            self.library.chats.retain(|c| c.id != id);
            self.library.selected = current;
        }
        if let Some((index, project, saved)) = detached {
            if !committed {
                let id = project.id;
                self.library.projects.insert(index, project);
                for (key, path, tree, mode, policy) in saved {
                    let chat = self.library.chat(key)?;
                    chat.project = Some(id);
                    chat.workspace = path;
                    chat.worktree = tree;
                    chat.mode = mode;
                    chat.policy = policy;
                }
            }
        }
        if let Some((index, mut project, removed, needs_composer)) = removed_project {
            if self.storage_error.is_some() {
                // Keep the conversations and drafts reachable if SQLite rolled back.
                // Trust remains revoked, as for every failed revocation.
                project.identity = None;
                self.library.projects.insert(index, project);
                if needs_composer {
                    self.library.chats.clear();
                }
                for (pos, chat) in removed {
                    self.library.chats.insert(pos, chat);
                }
                self.library.selected = current;
                return Ok(self.response(true, vec![]));
            }
            for id in &deleted {
                self.failures.remove(id);
            }
            if changes::remove_project(self.file.parent().unwrap(), project.id).is_err() {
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
        if committed {
            for id in deleted {
                if self.remove_pi_history(id).is_err() {
                    self.storage_error = Some("无法清理此对话的 Pi 历史。");
                }
            }
        }
        Ok(self.response(true, vec![]))
    }

    fn select_after_deletion(&mut self, service: Service) {
        let chats = &self.library.chats;
        if let Some(next) = chats
            .iter()
            .find(|c| !c.messages.is_empty())
            .or(chats.first())
        {
            self.library.selected = next.id;
        } else {
            self.library.create(service);
        }
    }

    fn remove_pi_history(&self, id: Uuid) -> std::io::Result<()> {
        let mut folder = self.file.parent().unwrap().to_path_buf();
        for name in ["Agent", "sessions", &id.to_string()] {
            folder.push(name);
            match folder.symlink_metadata() {
                Ok(meta) if meta.is_dir() => {}
                Ok(_) => return Err(std::io::ErrorKind::PermissionDenied.into()),
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
                Err(e) => return Err(e),
            }
        }
        let suffix = format!("_{id}.jsonl");
        for entry in std::fs::read_dir(&folder)? {
            let entry = entry?;
            if entry.file_name().to_string_lossy().ends_with(&suffix)
                && entry.file_type()?.is_file()
            {
                std::fs::remove_file(entry.path())?;
            }
        }
        Ok(())
    }
}
