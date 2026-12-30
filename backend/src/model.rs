// SPDX-License-Identifier: MPL-2.0
use base64::{engine::general_purpose::STANDARD, Engine};
use serde::{Deserialize, Serialize};
use std::{collections::HashSet, fs, io::ErrorKind, path::Path, time::SystemTime};
use uuid::Uuid;

pub type Result<T> = std::result::Result<T, &'static str>;
pub(crate) const CORRUPT: &str =
    "历史记录损坏，已停止写入。请检查 chats.sqlite 和旧版 chats.json。";
pub(crate) const WRITE: &str = "无法保存对话，请检查磁盘空间和目录权限。";

#[derive(Clone, Serialize, Deserialize, PartialEq)]
pub struct Catalog {
    pub provider: String,
    pub oauth: bool,
    pub levels: Vec<Thinking>,
}

#[derive(Clone, Serialize, Deserialize, PartialEq)]
pub struct Service {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub catalog: Option<Catalog>,
    pub endpoint: String,
    pub model: String,
}

impl Service {
    pub fn thinking_levels(&self) -> &[Thinking] {
        use Thinking::*;
        match &self.catalog {
            Some(catalog) if catalog.levels.is_empty() => &[Off],
            Some(catalog) => &catalog.levels,
            None => &[Off, Low, Medium, High],
        }
    }

    // Pi's thinking levels describe reasoning effort, not provider speed tiers.
    pub fn supports_fast(&self) -> bool {
        let official = match self.catalog.as_ref().map(|c| c.provider.as_str()) {
            Some("openai-codex") => self.endpoint == "https://chatgpt.com/backend-api",
            Some("openai") => self.endpoint == "https://api.openai.com/v1",
            None => self.endpoint == "https://api.openai.com/v1/chat/completions",
            _ => false,
        };
        official
            && matches!(
                self.model.as_str(),
                "gpt-5.4"
                    | "gpt-5.4-mini"
                    | "gpt-5.5"
                    | "gpt-5.6-luna"
                    | "gpt-5.6-terra"
                    | "gpt-5.6-sol"
                    | "gpt-6-astra"
                    | "gpt-6-sol"
                    | "gpt-6-luna"
                    | "gpt-6.1-sol"
                    | "gpt-6.1-terra"
                    | "gpt-6.2-astra"
                    | "gpt-6.2-sol"
                    | "gpt-6.3-astra"
            )
    }

    pub fn validate(&self) -> Result<()> {
        let error = "请填写有效的 HTTPS 接口和模型名称。";
        let url = url::Url::parse(&self.endpoint).map_err(|_| error)?;
        let custom = self.catalog.as_ref().is_some_and(|c| {
            !c.oauth
                && c.provider.split_once(':').is_some_and(|(kind, id)| {
                    matches!(kind, "mowen-openai" | "mowen-anthropic")
                        && Uuid::parse_str(id).is_ok()
                })
        });
        let local = custom
            && url.scheme() == "http"
            && matches!(url.host_str(), Some("127.0.0.1" | "[::1]" | "localhost"));
        if (!local && url.scheme() != "https")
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

#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum Role {
    User,
    Assistant,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Attachment {
    pub name: String,
    pub text: String,
}
#[derive(Clone, Serialize, Deserialize)]
pub struct Step {
    pub name: String,
    // UTF-8 bytes already streamed when this step completed. Old rows lack this field.
    #[serde(
        default,
        rename = "textOffset",
        skip_serializing_if = "Option::is_none"
    )]
    pub text_offset: Option<usize>,
    pub ms: u64,
    pub failed: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub approval: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub blocked: bool,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Message {
    #[serde(default, rename = "botName", skip_serializing_if = "Option::is_none")]
    pub bot_name: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub steps: Vec<Step>,
    pub id: Uuid,
    pub role: Role,
    pub text: String,
    pub images: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub files: Vec<Attachment>,
    pub interrupted: bool,
    pub model: Option<String>,
}

impl Message {
    pub fn prompt(text: String, images: Vec<String>, files: Vec<Attachment>) -> Result<Self> {
        let text = text.trim().to_owned();
        if files.len() > 4
            || files.iter().any(|f| {
                f.name.is_empty()
                    || f.name.len() > 1024
                    || f.text.trim().is_empty()
                    || f.text.len() > 131072
            })
        {
            return Err("每次最多 4 个文档，每个文档正文不超过 128 KB。");
        }
        if text.is_empty() && images.is_empty() && files.is_empty() {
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
            steps: vec![],
            bot_name: None,
            role: Role::User,
            text,
            images,
            files,
            interrupted: false,
            model: None,
        })
    }

    pub fn reply(model: String) -> Self {
        Self {
            id: Uuid::new_v4(),
            steps: vec![],
            bot_name: None,
            role: Role::Assistant,
            text: String::new(),
            images: vec![],
            files: vec![],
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

#[derive(Clone, Serialize, Deserialize, Default, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum Thinking {
    #[default]
    Off,
    Minimal,
    Low,
    Medium,
    High,
    Xhigh,
    Max,
}
#[derive(Clone, Serialize, Deserialize, Default, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum ApprovalPolicy {
    #[default]
    Always, // Keep legacy chats without a policy on per-call approval.
    Request,
    Ai,
    Risk,
    Disabled,
}

#[derive(Clone, Serialize, Deserialize, Default, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum ToolMode {
    Chat,
    Read,
    #[default]
    Standard,
    Full,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Usage {
    pub tokens: u64,
    pub context: Option<u64>,
    pub window: u64,
    pub cost: Option<f64>,
    pub calls: u64,
    pub compactions: u64,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Worktree {
    pub id: Uuid,
    pub identity: String,
}

#[derive(Serialize, Deserialize)]
pub struct Chat {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub assistant: Option<crate::groups::Assistant>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group: Option<crate::groups::Group>,
    #[serde(default, rename = "piOrigin", skip_serializing_if = "Option::is_none")]
    pub pi_origin: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub worktree: Option<Worktree>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub queued: Vec<Message>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub supervisor: Option<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<String>,
    #[serde(default)]
    pub project: Option<Uuid>,
    #[serde(default)]
    pub mode: ToolMode,
    pub parent: Option<Uuid>,
    pub usage: Option<Usage>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub meter: Vec<crate::meter::Total>,
    #[serde(default)]
    pub policy: ApprovalPolicy,
    #[serde(default)]
    pub fast: bool,
    #[serde(default, skip_serializing_if = "Thinking::is_default")]
    pub thinking: Thinking,
    pub id: Uuid,
    pub name: String,
    pub pinned: bool,
    pub updated: f64,
    pub messages: Vec<Message>,
    pub service: Service,
}

impl Chat {
    pub fn general_service(&self) -> &Service {
        self.assistant
            .as_ref()
            .map_or(&self.service, |a| &a.general)
    }

    pub fn new(service: Service) -> Self {
        Self {
            assistant: None,
            pi_origin: None,
            group: None,
            id: Uuid::new_v4(),
            name: String::new(),
            pinned: false,
            queued: vec![],
            supervisor: None,
            workspace: None,
            worktree: None,
            project: None,
            mode: ToolMode::Standard,
            parent: None,
            usage: None,
            meter: Vec::new(),
            thinking: service.thinking_levels()[0].clone(),
            policy: ApprovalPolicy::Request,
            fast: false,
            updated: now(),
            messages: vec![],
            service,
        }
    }
}

#[derive(Serialize, Deserialize)]
pub struct Project {
    pub id: Uuid,
    pub directory: String,
    pub identity: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub service: Option<Service>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mode: Option<ToolMode>,
}

impl Project {
    pub fn fingerprint(directory: &str) -> Result<String> {
        use std::os::unix::fs::MetadataExt;
        let path = Path::new(directory);
        let invalid = "项目文件夹已失效，请重新选择。";
        if !path.is_absolute()
            || path.parent().is_none()
            || path.canonicalize().ok().as_deref() != Some(path)
        {
            return Err(invalid);
        }
        let meta = path.metadata().map_err(|_| invalid)?;
        if !meta.is_dir() {
            return Err(invalid);
        }
        Ok(format!("{}:{}", meta.dev(), meta.ino()))
    }
}

#[derive(Serialize, Deserialize)]
pub struct Library {
    #[serde(default)]
    pub bots: Vec<crate::groups::Bot>,
    #[serde(default)]
    pub projects: Vec<Project>,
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
        library.validate()
    }

    pub fn validate(self) -> Result<Self> {
        let library = self;
        crate::groups::validate(&library)?;
        let mut projects = std::collections::HashMap::new();
        let mut directories = HashSet::new();
        for project in &library.projects {
            if projects.insert(project.id, &project.directory).is_some()
                || !directories.insert(&project.directory)
                || !Path::new(&project.directory).is_absolute()
            {
                return Err(CORRUPT);
            }
        }
        let mut ids = HashSet::new();
        for chat in &library.chats {
            if let Some(project) = chat.project {
                let directory = projects.get(&project).ok_or(CORRUPT)?;
                let folder = chat.workspace.as_ref().ok_or(CORRUPT)?;
                if let Some(tree) = &chat.worktree {
                    let suffix = Path::new("Worktrees")
                        .join(project.to_string())
                        .join(tree.id.to_string());
                    if !Path::new(folder).is_absolute() || !Path::new(folder).ends_with(suffix) {
                        return Err(CORRUPT);
                    }
                } else if *directory != folder {
                    return Err(CORRUPT);
                }
            }
            if !ids.insert(chat.id) || chat.messages.len() % 2 != 0 {
                return Err(CORRUPT);
            }
            let mut messages = HashSet::new();
            for m in &chat.queued {
                if m.role != Role::User
                    || !messages.insert(m.id)
                    || Message::prompt(m.text.clone(), m.images.clone(), m.files.clone()).is_err()
                {
                    return Err(CORRUPT);
                }
            }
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

impl Thinking {
    fn is_default(&self) -> bool {
        matches!(self, Self::Off)
    }
}
