// SPDX-License-Identifier: MPL-2.0
mod changes;
mod commands;
// Schema 8 project approval is checked by the dynamic group backend before scheduling.
mod groups;
mod meter;
mod model;
mod polling;
mod storage;
mod transport;
mod turns;

use commands::Command;
use model::{Library, Message, Result, Service};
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

struct Flow {
    documents: HashMap<String, String>,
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
    tool: transport::ToolActivity,
}
impl Drop for Run {
    fn drop(&mut self) {
        self.task.abort();
    }
}

struct Backend {
    reply_in_english: bool,
    openai_routes: HashMap<String, String>,
    file: PathBuf,
    library: Library,
    persisted: bool,
    changed: Option<HashSet<Uuid>>,
    // Never part of Library, so saving, forking and delegating cannot copy a grant.
    full_access: HashSet<Uuid>,
    runs: HashMap<Uuid, Run>,
    dynamic: HashMap<Uuid, groups::dynamic::Worker>,
    teams: HashMap<Uuid, groups::team::Batch>,
    group_jobs: Vec<groups::Job>,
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
            if let Some(group) = &mut chat.group {
                group.interrupt();
                if let Some(r) = group.projects.last_mut() {
                    r.interrupt()
                }
                if let Some(team) = group.teams.last_mut() {
                    team.interrupt();
                }
            }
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
            storage::save(&file, &mut library, None, &[]).err()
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
            openai_routes: HashMap::new(),
            file,
            library,
            persisted,
            changed: None,
            full_access: HashSet::new(),
            runs: HashMap::new(),
            dynamic: HashMap::new(),
            teams: HashMap::new(),
            group_jobs: vec![],
            slots: HashMap::new(),
            probe: None,
            failures: HashMap::new(),

            runtime,
            storage_error: migration_error,
        })
    }

    fn save(&mut self, deleted: &[Uuid]) {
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

    fn cancel(&mut self, id: Uuid) {
        self.interrupt_dynamic(id);
        self.interrupt_team(id);
        self.cancel_group(id, None);
        if let Some(mut run) = self.runs.remove(&id) {
            run.task.abort();
            // Do not report idle or permit a retry until Worker::drop ran.
            let _ = self.runtime.block_on(&mut run.task);
        }
        self.slots.remove(&id);
    }

    fn project_chat(&mut self, id: Uuid) -> Result<()> {
        let project = self
            .library
            .projects
            .iter()
            .find(|p| p.id == id)
            .ok_or("项目不存在。")?;
        let next = self.project_dialog(project)?;
        self.library.selected = next.id;
        self.library.chats.insert(0, next);
        Ok(())
    }

    fn project_dialog(&self, project: &model::Project) -> Result<model::Chat> {
        let directory = project.directory.clone();
        let mode = project.mode.clone().unwrap_or_default();
        let service = match project.service.clone() {
            Some(service) => service,
            None => self
                .library
                .chats
                .iter()
                .find(|c| c.id == self.library.selected)
                .ok_or("对话不存在。")?
                .general_service()
                .clone(),
        };
        let mut next = model::Chat::new(service);
        next.mode = mode;
        next.project = Some(project.id);
        next.workspace = Some(directory);
        next.policy = model::ApprovalPolicy::Ai;
        Ok(next)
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
