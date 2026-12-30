// SPDX-License-Identifier: MPL-2.0
// An active chat leases a private Pi process. Cancelling the lease kills the process group. No credentials in argv, the environment or chat storage.
use crate::model::{Chat, Result, Usage};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{path::PathBuf, process::Stdio, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    process::Command,
    sync::{mpsc::Sender, oneshot},
};
use uuid::Uuid;

#[derive(Serialize, Deserialize)]
pub struct Approval {
    pub id: Uuid,
    pub name: String,
    pub detail: String,
    #[serde(default)]
    pub options: Option<Vec<String>>,
    #[serde(default)]
    pub extension: bool,
    #[serde(default)]
    pub sandboxed: bool,
    #[serde(default, rename = "webTurn")]
    pub web_turn: bool,
}

#[derive(Serialize, Default)]
pub struct Decision {
    pub allow: bool,
    pub choice: Option<usize>,
}

#[derive(Default, Serialize, Deserialize)]
pub struct ToolActivity {
    pub name: String,
    pub id: Option<String>,
    pub command: Option<String>,
    pub output: Option<String>,
    #[serde(default)]
    pub reviewing: bool,
}

pub enum Event {
    Delta(String),
    Request(Approval, oneshot::Sender<Decision>),
    Dismiss(Uuid),
    Tool(ToolActivity),
    Step(crate::model::Step),
    Steered(Uuid),
    Stats(Usage),
    Meter(crate::meter::Sample),
    End(Result<()>),
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "lowercase")]
enum Frame {
    Heartbeat,
    Delta { text: String },
    Approval(Approval),
    Dismiss { id: Uuid },
    Tool(ToolActivity),
    Step(crate::model::Step),
    Steered { id: Uuid },
    Stats { usage: Usage },
    Meter(crate::meter::Sample),
    End,
    Error { code: String },
}

const INVALID: &str = "Pi 通信中断，请检查运行环境后重试。";
const MISSING: &str = "内置 Pi 引擎缺失，请重新安装墨问。";
const WORKER: &str = concat!(
    include_str!("tool-policy.mjs"),
    "\n",
    include_str!("project-shell.mjs"),
    "\n",
    include_str!("public-web.mjs"),
    "\n",
    include_str!("pricing.mjs"),
    "\n",
    include_str!("tool-trace.mjs"),
    "\n",
    include_str!("openai-network.mjs"),
    "\n",
    include_str!("pi-agent.mjs")
);

pub fn body(chat: &Chat, compact: bool) -> Value {
    let mut messages = vec![];
    let mut completed = vec![];
    for (i, pair) in chat.messages.chunks_exact(2).enumerate() {
        let last = !compact && (i + 1) * 2 == chat.messages.len();
        if pair[1].interrupted && !last {
            continue;
        }
        if !last {
            completed.push(pair[1].id);
        }
        for m in &pair[..if last { 1 } else { 2 }] {
            messages.push(json!({"role":m.role,"text":m.text,"images":m.images,"files":m.files}));
        }
    }
    json!({"workspace":chat.workspace,"project":chat.project.is_some(),"projectID":chat.project,"worktreeID":chat.worktree.as_ref().map(|t| t.id),"endpoint":chat.service.endpoint,"model":chat.service.model,
           "fast":chat.fast && chat.service.supports_fast(),"thinking":chat.thinking,"policy":chat.policy,"mode":chat.mode,"catalog":chat.service.catalog,
           "compact":compact,"completed":completed,"parent":chat.parent,"reply":chat.messages.last().map(|m|m.id),"messages":messages})
}

pub(crate) const UNSENT: &str = "请求尚未发送，临时连接不可用。";
fn reason(code: &str) -> &'static str {
    match code {
        "compact_short" => "对话较短，暂无需要压缩的历史。",
        "compact_done" => "当前上下文已经压缩。",
        "compact" => "无法压缩当前上下文，请检查可用历史和模型连接。",
        "session" => "无法读取 Pi 会话，已保留原文件。",
        "EAI_AGAIN" | "ECONNREFUSED" | "ENETUNREACH" => UNSENT,
        "auth" => "请重新登录 Pi 模型服务。",
        "401" => "认证失败，请检查 API 密钥。",
        "402" => "账户余额不足，请查看计费。",
        "403" => "没有模型访问权限。",
        "404" => "未找到接口或模型，请核对高级设置。",
        "429" => "请求过于频繁或额度不足。",
        "resources" => "技能或插件加载失败，请停用后重试。",
        "ERR_MODULE_NOT_FOUND" => MISSING,
        "empty" => "模型未返回有效文字。",
        s if s.starts_with('5') => "服务暂时不可用。",
        _ => "Pi 请求失败，请核对服务地址、模型、思考强度和网络。",
    }
}

// Keep ownership of the child until Pi has had time to reap detached tools.
impl Drop for Worker {
    fn drop(&mut self) {
        let Some(pid) = self.child.id() else { return };
        // SAFETY: the child is unreaped and owns a dedicated process group.
        unsafe {
            libc::kill(pid as i32, libc::SIGTERM);
        }
        for _ in 0..60 {
            if matches!(self.child.try_wait(), Ok(Some(_))) {
                return;
            }
            std::thread::sleep(Duration::from_millis(4));
        }
        unsafe {
            libc::kill(-(pid as i32), libc::SIGKILL);
        }
    }
}

struct Worker {
    child: tokio::process::Child,
    input: tokio::process::ChildStdin,
    output: tokio::io::Lines<BufReader<tokio::process::ChildStdout>>,
    idle_since: tokio::time::Instant,
    scope: WorkerScope,
}

#[derive(Default, Clone)]
pub struct Slot(std::sync::Arc<tokio::sync::Mutex<Option<Worker>>>);

// Selected once by the native host. Never take executable paths from a
// conversation, project, extension or inherited environment.
static RUNTIME: std::sync::OnceLock<PathBuf> = std::sync::OnceLock::new();

pub fn team_node() -> Result<PathBuf> {
    #[cfg(test)]
    let runtime = std::env::var_os("MOWEN_PI_RUNTIME").map(PathBuf::from);
    #[cfg(not(test))]
    let runtime = RUNTIME.get().cloned();
    runtime
        .ok_or(MISSING)?
        .join("bin/node")
        .canonicalize()
        .map_err(|_| MISSING)
}

pub fn select_runtime(path: PathBuf) -> bool {
    path.is_absolute() && RUNTIME.get_or_init(|| path.clone()) == &path
}

// A changed extension grant must also retire the previous process (including Node's
// module cache). Application-owned manifests are replaced atomically on every edit.
#[derive(PartialEq)]
struct WorkerScope {
    project: Value,
    executable: bool,
    openai_routes: Value,
    manifests: [Option<(u64, u64, i64, i64)>; 2],
}

impl WorkerScope {
    fn read(root: &std::path::Path, request: &Value) -> Result<Self> {
        use std::os::unix::fs::MetadataExt;
        let executable = request["probe"] != true
            && request["mode"] != "chat"
            && request["mode"] != "read"
            && request["policy"] != "disabled";
        let mut manifests = [None; 2];
        if executable {
            for (i, name) in ["resources.json", "Agent/mcp.json"].iter().enumerate() {
                match std::fs::metadata(root.join(name)) {
                    Ok(m) => manifests[i] = Some((m.dev(), m.ino(), m.mtime(), m.mtime_nsec())),
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => (),
                    Err(_) => return Err("无法读取扩展清单，已保留原文件。"),
                }
            }
        }
        Ok(Self {
            project: request["projectID"].clone(),
            openai_routes: request["openaiRoutes"].clone(),
            executable,
            manifests,
        })
    }
}

impl Worker {
    fn launch(
        root: &std::path::Path,
        chat: Uuid,
        workspace: Option<&str>,
        scope: WorkerScope,
    ) -> Result<Self> {
        #[cfg(test)]
        let runtime = root.join("Pi");
        #[cfg(not(test))]
        let runtime = RUNTIME.get().ok_or(MISSING)?.clone();
        let cwd = if let Some(selected) = workspace {
            let path = PathBuf::from(selected);
            if !path.is_dir() || path.canonicalize().ok().as_ref() != Some(&path) {
                return Err("工作目录已失效，请重新选择。");
            }
            path
        } else {
            let dir = root.join("Sessions").join(chat.to_string());
            std::fs::create_dir_all(&dir).map_err(|_| "无法创建 Pi 会话目录。")?;
            dir
        };
        let agent = root.join("Agent");
        std::fs::create_dir_all(&agent).map_err(|_| "无法创建 Pi 资源目录。")?;
        let mut command = Command::new(runtime.join("bin/node"));
        if !scope.openai_routes.is_null() {
            command.arg("--use-system-ca");
        }
        let mut child = command
            .args(["--input-type=module", "--eval", WORKER])
            .arg(&runtime)
            .arg(root)
            .arg(chat.to_string())
            .env_clear()
            .env("HOME", &agent)
            .env("PI_CODING_AGENT_DIR", &agent)
            .env(
                "PATH",
                format!(
                    "{}/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
                    runtime.display()
                ),
            )
            .env("LANG", "en_US.UTF-8")
            .env("PI_SKIP_VERSION_CHECK", "1")
            .current_dir(cwd)
            .process_group(0)
            .kill_on_drop(true)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| {
                if e.kind() == std::io::ErrorKind::WouldBlock {
                    UNSENT
                } else {
                    MISSING
                }
            })?;
        let input = child.stdin.take().ok_or(INVALID)?;
        let output = BufReader::new(child.stdout.take().ok_or(INVALID)?).lines();
        Ok(Self {
            child,
            input,
            output,
            idle_since: tokio::time::Instant::now(),
            scope,
        })
    }

    async fn exchange(
        &mut self,
        request: Value,
        tx: &Sender<Event>,
        mut controls: tokio::sync::mpsc::Receiver<Value>,
    ) -> Result<()> {
        let input = &mut self.input;
        let output = &mut self.output;
        let write = |v: Value| {
            let mut data = v.to_string().into_bytes();
            data.push(b'\n');
            data
        };
        input
            .write_all(&write(request))
            .await
            .map_err(|_| INVALID)?;
        // Keep reading while a prompt is visible: Pi can time out or abort its dialog.
        let mut pending: Option<(Uuid, oneshot::Receiver<Decision>)> = None;
        loop {
            let line = tokio::select! {
                Some(frame) = controls.recv() => {
                    input.write_all(&write(frame)).await.map_err(|_| INVALID)?;
                    continue;
                }
                reply = async { (&mut pending.as_mut().unwrap().1).await }, if pending.is_some() => {
                    let reply = reply.unwrap_or_default();
                    let (id, _) = pending.take().unwrap();
                    input.write_all(&write(json!({"id":id,"allow":reply.allow,"choice":reply.choice}))).await.map_err(|_| INVALID)?;
                    continue;
                }
                _ = tokio::time::sleep(Duration::from_secs(180)), if pending.is_none() => return Err("Pi 等待响应超时。"),
                line = output.next_line() => line.map_err(|_| INVALID)?.ok_or(INVALID)?,
            };
            let event = match serde_json::from_str::<Frame>(&line).map_err(|_| INVALID)? {
                Frame::Meter(sample) => Event::Meter(sample),
                Frame::Heartbeat => continue,
                Frame::Delta { text } => Event::Delta(text),
                Frame::Tool(activity) => Event::Tool(activity),
                Frame::Step(step) => Event::Step(step),
                Frame::Steered { id } => Event::Steered(id),
                Frame::Stats { usage } => Event::Stats(usage),
                Frame::End => return Ok(()),
                Frame::Error { code } => return Err(reason(&code)),
                Frame::Approval(approval) => {
                    if pending.is_some() {
                        return Err(INVALID);
                    }
                    let (send, recv) = oneshot::channel();
                    pending = Some((approval.id, recv));
                    Event::Request(approval, send)
                }
                Frame::Dismiss { id } => {
                    if pending.as_ref().is_some_and(|(active, _)| *active == id) {
                        pending = None;
                        input
                            .write_all(&write(json!({"id":id,"allow":false})))
                            .await
                            .map_err(|_| INVALID)?;
                    }
                    Event::Dismiss(id)
                }
            };
            tx.send(event).await.map_err(|_| INVALID)?;
        }
    }
}

impl Slot {
    pub fn idle(&self) -> Option<tokio::time::Instant> {
        self.0.try_lock().ok()?.as_ref().map(|w| w.idle_since)
    }

    async fn turn(
        &self,
        root: PathBuf,
        chat: Uuid,
        request: Value,
        tx: &Sender<Event>,
        controls: tokio::sync::mpsc::Receiver<Value>,
    ) -> Result<()> {
        let mut slot = self.0.lock().await;
        // Take ownership until a complete response. A cancelled stream cannot leak into another turn.
        let scope = WorkerScope::read(&root, &request)?;
        let mut worker = match slot.take() {
            Some(mut w) if w.scope == scope && w.child.id().is_some() => {
                if w.child.try_wait().ok() == Some(None) {
                    w
                } else {
                    Worker::launch(&root, chat, request["workspace"].as_str(), scope)?
                }
            }
            _ => Worker::launch(&root, chat, request["workspace"].as_str(), scope)?,
        };
        worker.exchange(request, tx, controls).await?;
        if !chat.is_nil() {
            let now = tokio::time::Instant::now();
            worker.idle_since = now;
            *slot = Some(worker);
            let weak = std::sync::Arc::downgrade(&self.0);
            tokio::spawn(async move {
                tokio::time::sleep(Duration::from_secs(120)).await;
                if let Some(slot) = weak.upgrade() {
                    if let Ok(mut idle) = slot.try_lock() {
                        if idle.as_ref().is_some_and(|w| w.idle_since == now) {
                            idle.take();
                        }
                    }
                }
            });
        }
        Ok(())
    }
}

pub async fn run(
    slot: Slot,
    root: PathBuf,
    chat: Uuid,
    key: String,
    mut request: Value,
    tx: Sender<Event>,
    controls: tokio::sync::mpsc::Receiver<Value>,
) {
    let watch = if request["project"] == true && request["botPrompt"].is_null() {
        let base = root.clone();
        let descriptor = json!({"projectID":request["projectID"],"worktreeID":request["worktreeID"],"reply":request["reply"],
            "workspace":request["workspace"],"mode":request["mode"],"compact":request["compact"],"policy":request["policy"]});
        tokio::task::spawn_blocking(move || crate::changes::Watch::begin(&base, &descriptor))
            .await
            .ok()
            .flatten()
    } else {
        None
    };
    request["key"] = Value::String(key);
    let result = slot.turn(root, chat, request, &tx, controls).await;
    if let Some(watch) = watch {
        let _ = tokio::task::spawn_blocking(move || watch.finish()).await;
    }
    let _ = tx.send(Event::End(result)).await;
}
