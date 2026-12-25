use crate::model::{Chat, Result, Role};
use reqwest::{Client, Response};
use serde_json::{json, Value};
use tokio::sync::mpsc::Sender;

pub enum Event {
    Delta(String),
    End(Result<()>),
}
const INVALID: &str = "模型未返回有效的流式回复，请检查接口。";
const INCOMPLETE: &str = "回复未完成，请重试。";

pub fn body(chat: &Chat) -> Value {
    let mut messages = Vec::new();
    // The last pair is the newly started turn. Only its user prompt is sent.
    for (i, pair) in chat.messages.chunks_exact(2).enumerate() {
        let last = (i + 1) * 2 == chat.messages.len();
        if pair[1].interrupted && !last {
            continue;
        }
        for m in &pair[..if last { 1 } else { 2 }] {
            let content = if m.images.is_empty() {
                json!(m.text)
            } else {
                let mut parts = vec![];
                if !m.text.is_empty() {
                    parts.push(json!({"type":"text","text":m.text}));
                }
                for image in &m.images {
                    parts.push(json!({"type":"image_url","image_url":{"url":format!("data:image/jpeg;base64,{image}")}}));
                }
                Value::Array(parts)
            };
            debug_assert!(m.role == Role::User || !last);
            messages.push(json!({"role":m.role,"content":content}));
        }
    }
    json!({"model":chat.service.model,"stream":true,"messages":messages})
}

pub async fn run(client: Client, endpoint: String, key: String, body: Value, tx: Sender<Event>) {
    let result = async {
        let response = client
            .post(endpoint)
            .bearer_auth(key)
            .header("Accept", "text/event-stream")
            .json(&body)
            .send()
            .await
            .map_err(|_| "无法连接模型服务，请检查网络和接口。")?;
        read(response, &tx).await
    }
    .await;
    let _ = tx.send(Event::End(result)).await;
}

async fn read(mut response: Response, tx: &Sender<Event>) -> Result<()> {
    match response.status().as_u16() {
        200..=299 => {}
        401 => return Err("认证失败，请重新复制此服务商的 API 密钥。"),
        402 => return Err("服务商账户余额不足，请查看计费或切换服务。"),
        403 => return Err("没有访问权限，请检查模型授权或切换服务。"),
        404 => return Err("未找到接口或模型，请核对高级设置。"),
        500..=599 => return Err("模型服务暂时不可用，请稍后重试或切换服务。"),
        429 => return Err("请求过于频繁或额度不足，请稍后重试。"),
        _ => return Err("请求失败，请检查接口、模型和图片支持。"),
    }
    let mut pending = Vec::new();
    while let Some(bytes) = response.chunk().await.map_err(|_| INCOMPLETE)? {
        for byte in bytes {
            if byte == b'\n' || byte == b'\r' {
                if !pending.is_empty() && line(&pending, tx).await? {
                    return Ok(());
                }
                pending.clear();
            } else {
                if pending.len() >= 4 * 1024 * 1024 {
                    return Err(INVALID);
                }
                pending.push(byte);
            }
        }
    }
    if !pending.is_empty() && line(&pending, tx).await? {
        Ok(())
    } else {
        Err(INCOMPLETE)
    }
}

async fn line(bytes: &[u8], tx: &Sender<Event>) -> Result<bool> {
    let Some(raw) = bytes.strip_prefix(b"data:") else {
        return Ok(false);
    };
    let data = std::str::from_utf8(raw).map_err(|_| INVALID)?.trim();
    if data == "[DONE]" {
        return Ok(true);
    }
    let chunk: Value = serde_json::from_str(data).map_err(|_| INVALID)?;
    let choices = chunk["choices"].as_array().ok_or(INVALID)?;
    let Some(choice) = choices.first() else {
        return Ok(false);
    };
    if let Some(text) = choice["delta"]["content"].as_str() {
        tx.send(Event::Delta(text.to_owned()))
            .await
            .map_err(|_| INCOMPLETE)?;
    }
    match choice["finish_reason"].as_str() {
        Some("stop") => Ok(true),
        Some(_) => Err(INCOMPLETE),
        None => Ok(false),
    }
}
