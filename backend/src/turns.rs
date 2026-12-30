// SPDX-License-Identifier: MPL-2.0
use super::*;

impl Backend {
    pub(super) fn apply_openai_routes(&self, body: &mut Value) {
        let catalog = &body["catalog"];
        if catalog["oauth"] == true
            && matches!(
                catalog["provider"].as_str(),
                Some("openai" | "openai-codex")
            )
        {
            body["openaiRoutes"] = json!(self.openai_routes);
        }
    }

    // The probe never borrows a chat or touches the durable library.
    pub(super) fn verify(&mut self, id: Uuid, service: Service, key: String) -> Result<Value> {
        service.validate()?;
        if key.is_empty() || !key.bytes().all(|b| b.is_ascii_graphic()) {
            return Err("请检查 API 密钥，不能包含空格或换行。");
        }
        let mut body = json!({"endpoint":service.endpoint,"model":service.model,"probe":true,"catalog":service.catalog});
        self.apply_openai_routes(&mut body);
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
                tool: Default::default(),
            },
        ));
        Ok(json!({"verified":false}))
    }

    pub(super) fn verification(&mut self, id: Uuid) -> Result<Value> {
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
                    Event::Meter(_)
                    | Event::Stats(_)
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

    pub(super) fn start(
        &mut self,
        id: Uuid,
        prompt: Option<Message>,
        key: String,
        compact: bool,
        documents: HashMap<String, String>,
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
        let assistant = chat
            .assistant
            .as_ref()
            .map(|a| a.bot.conversation_prompt(&documents))
            .transpose()?;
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
            let mut reply = Message::reply(chat.service.model.clone());
            reply.bot_name = chat.assistant.as_ref().map(|a| a.bot.name.clone());
            chat.messages.push(reply);
            chat.updated = model::now();
        }
        let mut body = transport::body(chat, compact);
        if let Some(prompt) = assistant {
            body["assistantPrompt"] = json!(prompt);
        }
        self.apply_openai_routes(&mut body);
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
            documents,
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
                tool: transport::ToolActivity {
                    name: if compact {
                        "压缩上下文".into()
                    } else {
                        String::new()
                    },
                    ..Default::default()
                },
            },
        );
        Ok(())
    }

    pub(super) fn resume(
        &mut self,
        id: Uuid,
        key: String,
        documents: HashMap<String, String>,
    ) -> Result<()> {
        let prompt = self
            .library
            .chat(id)?
            .queued
            .first()
            .cloned()
            .ok_or("队列已空。")?;
        self.start(id, Some(prompt), key, false, documents)?;
        self.library.chat(id)?.queued.remove(0);
        self.runs.get_mut(&id).unwrap().flow.as_mut().unwrap().drain = true;
        Ok(())
    }
}
