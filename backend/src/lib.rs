mod model;
mod transport;

use model::{Library, Message, Result, Service};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    ffi::{c_char, CStr, CString},
    path::PathBuf,
    time::Duration,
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
    Save,
    Poll,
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
        key: String,
    },
    Retry {
        key: String,
    },
}

struct Run {
    task: JoinHandle<()>,
    rx: Receiver<Event>,
}
impl Drop for Run {
    fn drop(&mut self) {
        self.task.abort();
    }
}

struct Backend {
    file: PathBuf,
    library: Library,
    runs: HashMap<Uuid, Run>,
    probe: Option<(Uuid, Run)>,
    failures: HashMap<Uuid, &'static str>,
    client: reqwest::Client,
    runtime: Runtime,
    storage_error: Option<&'static str>,
}

impl Backend {
    fn open(directory: PathBuf, initial: Library) -> Result<Self> {
        let file = directory.join("chats.json");
        let library = Library::load(&file, initial)?;
        let client = reqwest::Client::builder()
            .https_only(true)
            .redirect(reqwest::redirect::Policy::none())
            .connect_timeout(Duration::from_secs(15))
            .read_timeout(Duration::from_secs(120))
            .build()
            .map_err(|_| "无法创建 HTTPS 客户端。")?;
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .map_err(|_| "无法启动后端。")?;
        Ok(Self {
            file,
            library,
            runs: HashMap::new(),
            probe: None,
            failures: HashMap::new(),
            client,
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
        let body = json!({"model":service.model,"stream":true,
            "messages":[{"role":"user","content":"只回复 OK"}]});
        let (tx, rx) = mpsc::channel(16);
        let task = self.runtime.spawn(transport::run(
            self.client.clone(),
            service.endpoint,
            key,
            body,
            tx,
        ));
        self.probe = Some((id, Run { task, rx }));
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
                Ok(Event::End(Err(error))) => break Err(error),
                Ok(Event::End(Ok(()))) => break Err("模型未返回文字，请更换模型后重试。"),
                Err(TryRecvError::Empty) => return Ok(json!({"verified":false})),
                Err(TryRecvError::Disconnected) => break Err("验证连接中断，请重试。"),
            }
        };
        self.probe = None;
        result
    }

    fn start(&mut self, prompt: Option<Message>, key: String) -> Result<()> {
        let id = self.library.selected;
        if self.runs.contains_key(&id) {
            return Err("正在生成，请先停止。");
        }
        if key.trim().is_empty() || !key.bytes().all(|b| b.is_ascii_graphic()) {
            return Err("请检查 API 密钥。");
        }
        let chat = self.library.chat(id)?;
        chat.service.validate()?;
        if let Some(prompt) = prompt {
            chat.messages.push(prompt);
        } else {
            chat.messages.pop().ok_or("没有可重新生成的消息。")?;
        }
        chat.messages
            .push(Message::reply(chat.service.model.clone()));
        chat.updated = model::now();
        self.failures.remove(&id);
        let (tx, rx) = mpsc::channel(128);
        let task = self.runtime.spawn(transport::run(
            self.client.clone(),
            chat.service.endpoint.clone(),
            key,
            transport::body(chat),
            tx,
        ));
        self.runs.insert(id, Run { task, rx });
        Ok(())
    }

    fn save(&mut self) {
        self.storage_error = self.library.save(&self.file).err();
    }

    // Each run owns its receiver. Stop/delete drops it, so delayed chunks cannot reach a retry.
    fn poll(&mut self) -> Result<Value> {
        let mut updates = vec![];
        let mut finished = vec![];
        for (&id, run) in &mut self.runs {
            let message = self
                .library
                .chat(id)?
                .messages
                .last_mut()
                .ok_or("找不到回复。")?;
            let mut delta = String::new();
            let mut done = false;
            for _ in 0..128 {
                let result = match run.rx.try_recv() {
                    Ok(Event::Delta(text)) => {
                        delta.push_str(&text);
                        continue;
                    }
                    Ok(Event::End(r)) => r,
                    Err(TryRecvError::Empty) => break,
                    Err(TryRecvError::Disconnected) => Err("连接意外中断。"),
                };
                if let Err(error) = result {
                    self.failures.insert(id, error);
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
        }
        if !finished.is_empty() {
            for id in finished {
                self.runs.remove(&id);
            }
            self.save();
        }
        Ok(self.response(false, updates))
    }

    fn response(&self, snapshot: bool, updates: Vec<Value>) -> Value {
        let mut value = json!({"active":self.runs.keys().collect::<Vec<_>>(),"updates":updates,
            "failures":self.failures,"storageError":self.storage_error});
        if snapshot {
            value["library"] = json!(self.library);
        }
        value
    }

    fn execute(&mut self, command: Command) -> Result<Value> {
        let current = self.library.selected;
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
            Command::Save => {}
            Command::Select { id } => {
                self.library.chat(id)?;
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
                service.validate()?;
                self.library.chat(current)?.service = service.clone();
                if !self.library.services.contains(&service) {
                    self.library.services.push(service);
                }
            }
            Command::Delete { id } => {
                let service = self.library.chat(id)?.service.clone();
                self.runs.remove(&id);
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
            }
            Command::Send { text, images, key } => {
                self.start(Some(Message::prompt(text, images)?), key)?
            }
            Command::Retry { key } => self.start(None, key)?,
        }
        self.save();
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
