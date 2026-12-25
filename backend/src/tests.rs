use super::*;
use crate::model::Chat;
use std::io::{Read, Write};

fn setup() -> (tempfile::TempDir, Backend) {
    let directory = tempfile::tempdir().unwrap();
    let chat = Chat::new(Service {
        endpoint: "https://127.0.0.1:1/v1/chat/completions".into(),
        model: "test".into(),
    });
    let initial = Library {
        selected: chat.id,
        chats: vec![chat],
        services: vec![],
    };
    let backend = Backend::open(directory.path().to_owned(), initial).unwrap();
    (directory, backend)
}

fn inject(backend: &mut Backend, question: &str) -> mpsc::Sender<Event> {
    let id = backend.library.selected;
    let chat = backend.library.chat(id).unwrap();
    chat.messages
        .push(Message::prompt(question.into(), vec![]).unwrap());
    chat.messages.push(Message::reply("test".into()));
    let (tx, rx) = mpsc::channel(10);
    backend.runs.insert(
        id,
        Run {
            task: backend.runtime.spawn(std::future::pending()),
            rx,
        },
    );
    tx
}

#[test]
fn stop_discards_late_chunks_and_context() {
    let (_dir, mut backend) = setup();
    let id = backend.library.selected;
    let old = inject(&mut backend, "stop");
    old.try_send(Event::Delta("partial".into())).unwrap();
    backend.poll().unwrap();
    backend.execute(Command::Stop { id }).unwrap();
    let tx = inject(&mut backend, "new");
    assert!(old.try_send(Event::Delta("late".into())).is_err());
    let request = transport::body(backend.library.chat(id).unwrap());
    assert_eq!(
        request["messages"],
        json!([{"role":"user","content":"new"}])
    );
    tx.try_send(Event::Delta("hello".into())).unwrap();
    tx.try_send(Event::End(Ok(()))).unwrap();
    let reply = backend.poll().unwrap();
    assert_eq!(reply["updates"][0]["text"], "hello");
    assert_eq!(reply["updates"][0]["interrupted"], false);
    assert!(backend.runs.is_empty());
}

#[test]
fn concurrent_streams_are_isolated() {
    let (_dir, mut backend) = setup();
    let first = backend.library.selected;
    let a = inject(&mut backend, "one");
    backend.execute(Command::Create).unwrap();
    let second = backend.library.selected;
    let b = inject(&mut backend, "two");
    a.try_send(Event::Delta("answer".into())).unwrap();
    b.try_send(Event::End(Ok(()))).unwrap();
    backend.poll().unwrap();
    assert!(backend.failures.contains_key(&second));
    assert!(!backend.failures.contains_key(&first));
    assert!(backend.runs.contains_key(&first));
    assert_eq!(
        backend.library.chat(first).unwrap().messages[1].text,
        "answer"
    );
    backend.execute(Command::Delete { id: first }).unwrap();
    assert!(a.try_send(Event::End(Ok(()))).is_err());
}

#[test]
fn image_and_history_in_request() {
    let (_dir, mut backend) = setup();
    let chat = &mut backend.library.chats[0];
    let mut reply = Message::reply("m".into());
    reply.text = "first".into();
    reply.interrupted = false;
    chat.messages = vec![
        Message::prompt("Hi".into(), vec![]).unwrap(),
        reply,
        Message::prompt("图".into(), vec!["AQID".into()]).unwrap(),
        Message::reply("m".into()),
    ];
    let body = transport::body(chat);
    assert_eq!(body["messages"].as_array().unwrap().len(), 3);
    assert_eq!(body["messages"][1]["role"], "assistant");
    assert_eq!(
        body["messages"][2]["content"][1]["image_url"]["url"],
        "data:image/jpeg;base64,AQID"
    );
    assert_eq!(body.as_object().unwrap().len(), 3);
    assert_eq!(body["stream"], true);
}

#[test]
fn save_failure_recovers() {
    let (dir, mut backend) = setup();
    std::fs::create_dir(&backend.file).unwrap();
    backend.execute(Command::Create).unwrap();
    assert!(backend.storage_error.is_some());
    std::fs::remove_dir(dir.path().join("chats.json")).unwrap();
    backend.execute(Command::Save).unwrap();
    assert!(backend.storage_error.is_none());
    let restored: Library = serde_json::from_slice(&std::fs::read(&backend.file).unwrap()).unwrap();
    assert_eq!(restored.chats.len(), 2);
}

// Test-only loopback server. The production client refuses HTTP.
fn stream(status: u16, payload: &'static str) -> (String, Result<()>) {
    let socket = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}/chat", socket.local_addr().unwrap());
    let server = std::thread::spawn(move || {
        let (mut conn, _) = socket.accept().unwrap();
        conn.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
        let mut request = vec![];
        let mut buf = [0; 1024];
        while !request.ends_with(b"{}") {
            let n = conn.read(&mut buf).unwrap();
            assert_ne!(n, 0);
            request.extend_from_slice(&buf[..n]);
        }
        assert!(String::from_utf8(request)
            .unwrap()
            .to_lowercase()
            .contains("authorization: bearer test-key"));
        write!(conn,"HTTP/1.1 {status} Test\r\nContent-Type: text/event-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",payload.len()).unwrap();
        for bytes in payload.as_bytes().chunks(3) {
            if conn.write_all(bytes).is_err() {
                break;
            }
        }
    });
    let (_dir, backend) = setup();
    let result = backend.runtime.block_on(async {
        let (tx, mut rx) = mpsc::channel(16);
        let client = reqwest::Client::builder()
            .no_proxy()
            .timeout(Duration::from_secs(5))
            .build()
            .unwrap();
        transport::run(client, endpoint, "test-key".into(), json!({}), tx).await;
        let mut text = String::new();
        loop {
            match rx.recv().await.unwrap() {
                Event::Delta(piece) => text.push_str(&piece),
                Event::End(result) => break (text, result),
            }
        }
    });
    server.join().unwrap();
    result
}

#[test]
fn sse_utf8_and_completion() {
    let (text,result)=stream(200,": ping\r\ndata: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\r\n\r\ndata:{\"choices\":[{\"delta\":{\"content\":\"！\"}}]}\n\ndata: [DONE]");
    assert_eq!(text, "你好！");
    assert!(result.is_ok());
}

#[test]
fn http_and_truncated_stream_errors() {
    assert!(stream(401, "denied").1.unwrap_err().contains("认证"));
    assert!(stream(200, "data: invalid\n").1.is_err());
    assert!(stream(200, "data: {\"choices\":[]}\n").1.is_err());
    assert!(stream(
        200,
        "data: {\"choices\":[{\"finish_reason\":\"length\"}]}\n"
    )
    .1
    .is_err());
}

#[test]
fn probe_lifecycle_isolated_from_chat_and_storage() {
    let (dir, mut backend) = setup();
    let id = Uuid::new_v4();
    let before = json!(backend.library);
    let service = backend.library.chats[0].service.clone();
    assert!(backend
        .verify(id, service.clone(), "bad key".into())
        .is_err());
    backend.verify(id, service, "private".into()).unwrap();
    backend
        .execute(Command::CancelVerification { id: Uuid::new_v4() })
        .unwrap();
    assert!(backend.probe.is_some());
    backend.execute(Command::CancelVerification { id }).unwrap();
    assert!(backend.verification(id).is_err());
    let (tx, rx) = mpsc::channel(4);
    backend.probe = Some((
        id,
        Run {
            task: backend.runtime.spawn(std::future::pending()),
            rx,
        },
    ));
    assert_eq!(backend.verification(id).unwrap()["verified"], false);
    tx.try_send(Event::Delta("OK".into())).unwrap();
    assert_eq!(backend.verification(id).unwrap()["verified"], true);
    assert!(backend.probe.is_none());
    assert_eq!(before, json!(backend.library));
    assert!(!dir.path().join("chats.json").exists());
    assert!(backend.runs.is_empty());
}

#[test]
fn setup_errors_are_actionable() {
    for (code, hint) in [
        (402, "余额"),
        (403, "权限"),
        (404, "高级设置"),
        (429, "额度"),
        (503, "暂时不可用"),
    ] {
        assert!(stream(code, "").1.unwrap_err().contains(hint));
    }
}
