use base64::{engine::general_purpose::STANDARD, Engine};
use serde::{Deserialize, Serialize};
use std::{
    collections::HashSet, fs, io::ErrorKind, os::unix::fs::DirBuilderExt, path::Path,
    time::SystemTime,
};
use uuid::Uuid;

pub type Result<T> = std::result::Result<T, &'static str>;
const CORRUPT: &str = "历史记录损坏，已停止写入。请检查 chats.json。";
const WRITE: &str = "无法保存对话，请检查磁盘空间和目录权限。";

#[derive(Clone, Serialize, Deserialize, PartialEq)]
pub struct Service {
    pub endpoint: String,
    pub model: String,
}

impl Service {
    pub fn validate(&self) -> Result<()> {
        let error = "请填写有效的 HTTPS 接口和模型名称。";
        let url = reqwest::Url::parse(&self.endpoint).map_err(|_| error)?;
        if url.scheme() != "https"
            || url.host().is_none()
            || !url.username().is_empty()
            || url.password().is_some()
            || url.fragment().is_some()
            || url.query().is_some()
            || self.model.trim().is_empty()
        {
            return Err(error);
        }
        Ok(())
    }
}

#[derive(Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum Role {
    User,
    Assistant,
}

#[derive(Serialize, Deserialize)]
pub struct Message {
    pub id: Uuid,
    pub role: Role,
    pub text: String,
    pub images: Vec<String>,
    pub interrupted: bool,
    pub model: Option<String>,
}

impl Message {
    pub fn prompt(text: String, images: Vec<String>) -> Result<Self> {
        let text = text.trim().to_owned();
        if text.is_empty() && images.is_empty() {
            return Err("消息不能为空。");
        }
        if images.len() > 4
            || images.iter().any(|s| {
                STANDARD
                    .decode(s)
                    .map_or(true, |d| d.is_empty() || d.len() > 5 * 1024 * 1024)
            })
        {
            return Err("图片无效或超过大小限制。");
        }
        Ok(Self {
            id: Uuid::new_v4(),
            role: Role::User,
            text,
            images,
            interrupted: false,
            model: None,
        })
    }

    pub fn reply(model: String) -> Self {
        Self {
            id: Uuid::new_v4(),
            role: Role::Assistant,
            text: String::new(),
            images: vec![],
            interrupted: true,
            model: Some(model),
        }
    }
}

// Foundation's default Date encoding counts seconds since 2001-01-01 UTC.
pub fn now() -> f64 {
    SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs_f64()
        - 978307200.0
}

#[derive(Serialize, Deserialize)]
pub struct Chat {
    pub id: Uuid,
    pub name: String,
    pub pinned: bool,
    pub updated: f64,
    pub messages: Vec<Message>,
    pub service: Service,
}

impl Chat {
    pub fn new(service: Service) -> Self {
        Self {
            id: Uuid::new_v4(),
            name: String::new(),
            pinned: false,
            updated: now(),
            messages: vec![],
            service,
        }
    }
}

#[derive(Serialize, Deserialize)]
pub struct Library {
    pub chats: Vec<Chat>,
    pub selected: Uuid,
    pub services: Vec<Service>,
}

impl Library {
    pub fn load(file: &Path, initial: Self) -> Result<Self> {
        let library: Self = match fs::File::open(file) {
            Ok(reader) => {
                serde_json::from_reader(std::io::BufReader::new(reader)).map_err(|_| CORRUPT)?
            }
            Err(e) if e.kind() == ErrorKind::NotFound => initial,
            Err(_) => return Err("无法打开对话文件，请检查权限。"),
        };
        let mut ids = HashSet::new();
        for chat in &library.chats {
            if !ids.insert(chat.id) || chat.messages.len() % 2 != 0 {
                return Err(CORRUPT);
            }
            let mut messages = HashSet::new();
            for (i, m) in chat.messages.iter().enumerate() {
                if (m.role == Role::User) != (i % 2 == 0)
                    || !messages.insert(m.id)
                    || m.images.iter().any(|image| STANDARD.decode(image).is_err())
                {
                    return Err(CORRUPT);
                }
            }
        }
        if !ids.contains(&library.selected) {
            return Err(CORRUPT);
        }
        Ok(library)
    }

    pub fn save(&self, file: &Path) -> Result<()> {
        let directory = file.parent().ok_or(WRITE)?;
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(directory)
            .map_err(|_| WRITE)?;
        let mut temp = tempfile::NamedTempFile::new_in(directory).map_err(|_| WRITE)?;
        let data = serde_json::to_vec(self).map_err(|_| WRITE)?;
        std::io::Write::write_all(&mut temp, &data).map_err(|_| WRITE)?;
        temp.as_file().sync_all().map_err(|_| WRITE)?;
        temp.persist(file).map_err(|_| WRITE)?;
        Ok(())
    }

    pub fn chat(&mut self, id: Uuid) -> Result<&mut Chat> {
        self.chats
            .iter_mut()
            .find(|chat| chat.id == id)
            .ok_or("找不到对话。")
    }

    pub fn create(&mut self, service: Service) {
        let chat = Chat::new(service);
        self.selected = chat.id;
        self.chats.insert(0, chat);
    }
}
