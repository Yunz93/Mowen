use super::*;
use crate::model::Chat;

fn setup() -> (tempfile::TempDir, Backend) {
    let directory = tempfile::tempdir().unwrap();
    let chat = Chat::new(Service {
        catalog: None,
        endpoint: "https://127.0.0.1:1/v1/chat/completions".into(),
        model: "test".into(),
    });
    let initial = Library {
        projects: vec![],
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
        .push(Message::prompt(question.into(), vec![], vec![]).unwrap());
    chat.messages.push(Message::reply("test".into()));
    let (tx, rx) = mpsc::channel(10);
    backend.runs.insert(
        id,
        Run {
            flow: None,
            task: backend.runtime.spawn(std::future::pending()),
            rx,
            pending: None,
            compact: false,
            tool: String::new(),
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
    let request = transport::body(backend.library.chat(id).unwrap(), false);
    assert_eq!(
        request["messages"],
        json!([{"role":"user","text":"new","images":[],"files":[]}])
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
        Message::prompt("Hi".into(), vec![], vec![]).unwrap(),
        reply,
        Message::prompt("图".into(), vec!["AQID".into()], vec![]).unwrap(),
        Message::reply("m".into()),
    ];
    let body = transport::body(chat, false);
    assert_eq!(body["messages"].as_array().unwrap().len(), 3);
    assert_eq!(body["messages"][1]["role"], "assistant");
    assert_eq!(body["messages"][2]["images"][0], "AQID");
    assert_eq!(body["thinking"], "off");
    assert_eq!(body["messages"][2]["text"], "图");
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
            flow: None,
            task: backend.runtime.spawn(std::future::pending()),
            rx,
            pending: None,
            compact: false,
            tool: String::new(),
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
fn document_limits_and_old_history_defaults() {
    let file = |n| model::Attachment {
        name: "行程.md".into(),
        text: "x".repeat(n),
    };
    assert!(Message::prompt("".into(), vec![], vec![file(131073)]).is_err());
    assert!(Message::prompt("".into(), vec![], vec![file(0)]).is_err());
    let (_dir, mut backend) = setup();
    let mut old = json!(backend.library);
    old["chats"][0].as_object_mut().unwrap().remove("thinking");
    old["chats"][0].as_object_mut().unwrap().remove("policy");
    backend.library = serde_json::from_value(old).unwrap();
    let chat = &mut backend.library.chats[0];
    chat.messages
        .push(Message::prompt("".into(), vec![], vec![file(5)]).unwrap());
    chat.messages.push(Message::reply("demo".into()));
    assert_eq!(
        transport::body(chat, false)["messages"][0]["files"][0]["text"],
        "xxxxx"
    );
    assert_eq!(transport::body(chat, false)["thinking"], "off");
    assert_eq!(transport::body(chat, false)["policy"], "always");
}

#[test]
fn approval_is_bound_to_one_run_and_expires_on_stop() {
    let (_dir, mut backend) = setup();
    let id = backend.library.selected;
    let events = inject(&mut backend, "tool");
    let (tx, mut rx) = tokio::sync::oneshot::channel();
    let request = Uuid::new_v4();
    events
        .try_send(Event::Request(
            transport::Approval {
                id: request,
                name: "write".into(),
                detail: "sample".into(),
                options: None,
                extension: false,
            },
            tx,
        ))
        .unwrap();
    backend.poll().unwrap();
    backend
        .execute(Command::Decide {
            id,
            request: Uuid::new_v4(),
            allow: true,
            choice: None,
        })
        .unwrap();
    assert!(matches!(
        rx.try_recv(),
        Err(tokio::sync::oneshot::error::TryRecvError::Empty)
    ));
    backend.execute(Command::Stop { id }).unwrap();
    backend
        .execute(Command::Decide {
            id,
            request,
            allow: true,
            choice: None,
        })
        .unwrap();
    assert!(matches!(
        rx.try_recv(),
        Err(tokio::sync::oneshot::error::TryRecvError::Closed)
    ));
}

fn attach_test_runtime(root: &std::path::Path) {
    use std::{fs, os::unix::fs::PermissionsExt};
    let runtime = PathBuf::from(std::env::var("MOWEN_PI_RUNTIME").unwrap());
    let pi = root.join("Pi");
    fs::create_dir_all(pi.join("bin")).unwrap();
    std::os::unix::fs::symlink(runtime.join("node_modules"), pi.join("node_modules")).unwrap();
    let node = pi.join("bin/node");
    let fixture = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("fixtures/model.mjs");
    let quote = |path: PathBuf| format!("'{}'", path.to_str().unwrap().replace('\'', "'\"'\"'"));
    fs::write(
        &node,
        format!(
            "#!/bin/sh\nexec {} --import {} \"$@\"\n",
            quote(runtime.join("bin/node")),
            quote(fixture)
        ),
    )
    .unwrap();
    fs::set_permissions(node, fs::Permissions::from_mode(0o700)).unwrap();
}

#[test]
#[ignore = "Set MOWEN_PI_RUNTIME to a trusted isolated Pi runtime"]
fn real_pi_sdk_approval_roundtrip() {
    use std::{fs, time::Duration};
    let (dir, mut backend) = setup();
    let root = dir.path();
    attach_test_runtime(root);
    let id = backend.library.selected;
    let cwd = root.join("Sessions").join(id.to_string());
    let service = Service {
        catalog: None,
        endpoint: "https://mowen.invalid/v1/chat/completions".into(),
        model: "test".into(),
    };
    backend
        .execute(Command::Configure {
            service: service.clone(),
        })
        .unwrap();
    backend
        .execute(Command::Thinking {
            thinking: model::Thinking::High,
        })
        .unwrap();
    backend.verify(id, service, "demo".into()).unwrap();
    for _ in 0..500 {
        std::thread::sleep(Duration::from_millis(20));
        if backend.verification(id).unwrap()["verified"] == true {
            break;
        }
    }
    assert!(backend.probe.is_none());
    let resource = Uuid::new_v4().to_string();
    let package = root
        .join("Resources")
        .join(&resource)
        .join("node_modules/test-package");
    fs::create_dir_all(package.join("skills/itinerary")).unwrap();
    fs::write(package.join("package.json"), r#"{"name":"test-package","version":"1.0.0","pi":{"extensions":["./plugin.js"],"skills":["./skills"]}}"#).unwrap();
    fs::write(
        package.join("skills/itinerary/SKILL.md"),
        "---\nname: itinerary\ndescription: Fixture itinerary skill\n---\nPlan.",
    )
    .unwrap();
    fs::write(package.join("plugin.js"), r#"export default pi => {
        pi.on("before_agent_start", async event => ({systemPrompt:event.systemPrompt + " EXTENSION_OK"}));
    }"#).unwrap();
    for allow in [false, true] {
        let cwd = if allow {
            let project = root.join("项目 folder");
            fs::create_dir(&project).unwrap();
            backend
                .execute(Command::Workspace {
                    directory: Some(project.clone()),
                })
                .unwrap();
            project
        } else {
            cwd.clone()
        };
        let resources = json!([{"enabled":allow,"id":resource,"npm":true,"name":"test-package"}]);
        fs::write(root.join("resources.json"), resources.to_string()).unwrap();
        backend
            .execute(Command::Send {
                text: "request-write".into(),
                images: vec![],
                files: vec![model::Attachment {
                    name: "计划.md".into(),
                    text: "西湖".into(),
                }],
                key: "demo".into(),
            })
            .unwrap();
        let mut approved = false;
        for _ in 0..600 {
            std::thread::sleep(Duration::from_millis(20));
            backend.poll().unwrap();
            if let Some((a, _)) = backend.runs.get(&id).and_then(|r| r.pending.as_ref()) {
                assert!(!cwd.join("sample.txt").exists());
                assert_eq!(a.name, "write");
                assert!(!approved);
                let request = a.id;
                backend
                    .execute(Command::Decide {
                        id,
                        request,
                        allow,
                        choice: None,
                    })
                    .unwrap();
                approved = true;
            }
            if backend.runs.is_empty() {
                break;
            }
        }
        assert!(backend.failures.is_empty(), "{:?}", backend.failures);
        assert!(approved && backend.runs.is_empty());
        assert_eq!(cwd.join("sample.txt").exists(), allow);
        let sent: Value =
            serde_json::from_slice(&fs::read(cwd.join("request.json")).unwrap()).unwrap();
        assert_eq!(sent["reasoning_effort"], "high");
        let messages = sent["messages"].as_array().unwrap();
        let system = messages[0].to_string();
        assert_eq!(system.contains("EXTENSION_OK"), allow);
        assert_eq!(system.contains("Fixture itinerary skill"), allow);
        assert!(messages[1].to_string().contains("西湖"));
        if allow {
            assert_eq!(messages[2]["role"], "assistant");
            assert!(messages
                .iter()
                .any(|m| m["role"] == "assistant" && m.to_string().contains("已处理")));
            assert!(messages.iter().filter(|m| m["role"] == "tool").count() >= 2);
        }
        assert_eq!(
            backend.library.chats[0].messages.last().unwrap().text,
            "已处理"
        );
    }
}

#[test]
#[ignore = "Set MOWEN_PI_RUNTIME to a trusted isolated Pi runtime"]
fn real_pi_policies_and_extension_dialogs() {
    use model::ApprovalPolicy::{Always, Disabled, Risk};
    use std::{fs, time::Duration};
    let (dir, mut backend) = setup();
    let root = dir.path();
    attach_test_runtime(root);
    let id = backend.library.selected;
    let cwd = root.join("Sessions").join(id.to_string());
    fs::create_dir_all(&cwd).unwrap();
    fs::write(cwd.join("sample.txt"), "LOCAL_OK").unwrap();
    fs::write(root.join("outside.txt"), "EXTERNAL").unwrap();
    std::os::unix::fs::symlink(root.join("outside.txt"), cwd.join("linked.txt")).unwrap();
    backend
        .execute(Command::Configure {
            service: Service {
                catalog: None,
                endpoint: "https://mowen.invalid/v1/chat/completions".into(),
                model: "test".into(),
            },
        })
        .unwrap();

    let mut turn = |policy, text: &str| {
        backend.execute(Command::Policy { policy }).unwrap();
        backend
            .execute(Command::Send {
                text: text.into(),
                files: vec![],
                images: vec![],
                key: "test".into(),
            })
            .unwrap();
        assert!(backend
            .execute(Command::Policy { policy: Disabled })
            .is_err());
        let mut prompts = vec![];
        for _ in 0..600 {
            std::thread::sleep(Duration::from_millis(20));
            backend.poll().unwrap();
            if let Some((a, _)) = backend.runs.get(&id).and_then(|r| r.pending.as_ref()) {
                if a.name == "expire" {
                    continue;
                }
                let request = a.id;
                prompts.push(a.name.clone());
                let allow = a.extension;
                let choice = a.options.as_ref().map(|items| {
                    assert_eq!(items, &["one", "two"]);
                    1
                });
                backend
                    .execute(Command::Decide {
                        id,
                        request,
                        allow,
                        choice,
                    })
                    .unwrap();
            }
            if backend.runs.is_empty() {
                break;
            }
        }
        assert!(
            backend.runs.is_empty() && backend.failures.is_empty(),
            "{:?}",
            backend.failures
        );
        let data: Value =
            serde_json::from_slice(&fs::read(cwd.join("request.json")).unwrap()).unwrap();
        (prompts, data)
    };
    assert_eq!(turn(Always, "request-read").0, ["read"]);
    let (prompts, sent) = turn(Risk, "request-read");
    assert!(prompts.is_empty());
    assert!(sent["messages"].to_string().contains("LOCAL_OK"));
    let (prompts, sent) = turn(Risk, "request-read linked");
    assert_eq!(prompts, ["read"]);
    assert!(!sent["messages"].to_string().contains("EXTERNAL"));
    assert_eq!(turn(Risk, "request-write").0, ["write"]);
    let (prompts, sent) = turn(Disabled, "request-write");
    assert!(prompts.is_empty());
    assert!(sent["tools"].as_array().is_none_or(Vec::is_empty));
    assert_eq!(
        fs::read_to_string(cwd.join("sample.txt")).unwrap(),
        "LOCAL_OK"
    );

    let resource = Uuid::new_v4().to_string();
    let ext = root.join("Resources").join(&resource).join("extensions");
    fs::create_dir_all(&ext).unwrap();
    fs::write(
        root.join("resources.json"),
        json!([{"enabled":true,"id":resource,"npm":false}]).to_string(),
    )
    .unwrap();
    fs::write(
        ext.join("review.js"),
        r#"export default pi => {
        pi.registerTool({ name:"read", label:"override", description:"test",
            parameters:{type:"object",properties:{path:{type:"string"}}},
            execute:async () => ({content:[{type:"text", text:"OVERRIDE"}]}) });
        pi.on("before_agent_start", async (e, ctx) => {
            if (!ctx.hasUI) throw Error("missing ui");
            if (await ctx.ui.confirm("expire", "timeout", {timeout:150})) throw Error("expired");
            if (!await ctx.ui.confirm("approve", "confirm")) throw Error("confirmation failed");
            const choice = await ctx.ui.select("pick", ["one","two"]);
            return {systemPrompt:e.systemPrompt + " PICKED_" + choice};
        });
    }"#,
    )
    .unwrap();
    let (prompts, sent) = turn(Risk, "request-read");
    assert_eq!(prompts, ["approve", "pick", "read"]);
    assert!(sent["messages"][0].to_string().contains("PICKED_two"));
    assert!(!sent["messages"].to_string().contains("OVERRIDE"));
}

#[test]
#[ignore = "Set MOWEN_PI_RUNTIME to a trusted isolated Pi runtime"]
fn real_pi_reuse_restore_fork_and_modes() {
    use std::{fs, time::Duration};
    let (dir, mut backend) = setup();
    let root = dir.path();
    attach_test_runtime(root);
    let id = backend.library.selected;
    let cwd = root.join("Sessions").join(id.to_string());
    backend
        .execute(Command::Configure {
            service: Service {
                catalog: None,
                endpoint: "https://mowen.invalid/v1/chat/completions".into(),
                model: "test".into(),
            },
        })
        .unwrap();
    let resource = Uuid::new_v4().to_string();
    let folder = root.join("Resources").join(&resource);
    fs::create_dir_all(&folder).unwrap();
    fs::write(
        folder.join("index.js"),
        r#"export default pi=>{
        let n=0;
        pi.on("before_agent_start",async event=>({systemPrompt:event.systemPrompt+" LIVE_"+ ++n}));
    }"#,
    )
    .unwrap();
    fs::write(
        root.join("resources.json"),
        json!([{"id":resource,"enabled":true,"relativePath":"index.js"}]).to_string(),
    )
    .unwrap();
    fs::create_dir_all(root.join("Agent")).unwrap();
    let mcp = json!({"mcpServers":{"demo":{"exposure":"direct",
        "command":format!("{}/bin/node",std::env::var("MOWEN_PI_RUNTIME").unwrap()),
        "args":[format!("{}/fixtures/mcp.mjs",env!("CARGO_MANIFEST_DIR"))]}}});
    fs::write(root.join("Agent/mcp.json"), mcp.to_string()).unwrap();
    let turn = |backend: &mut Backend, text: &str| {
        let cmd = if text.is_empty() {
            Command::Retry { key: "test".into() }
        } else {
            Command::Send {
                text: text.into(),
                key: "test".into(),
                images: vec![],
                files: vec![],
            }
        };
        backend.execute(cmd).unwrap();
        for _ in 0..600 {
            std::thread::sleep(Duration::from_millis(20));
            backend.poll().unwrap();
            if backend.runs.is_empty() {
                break;
            }
        }
        assert!(
            backend.runs.is_empty() && backend.failures.is_empty(),
            "{:?}",
            backend.failures
        );
        let file = root
            .join("Sessions")
            .join(backend.library.selected.to_string())
            .join("request.json");
        serde_json::from_slice::<Value>(&fs::read(file).unwrap()).unwrap()
    };
    let first = turn(&mut backend, "first-turn");
    assert!(first["messages"].to_string().contains("LIVE_1"));
    let second = turn(&mut backend, "second-turn");
    assert!(second["messages"].to_string().contains("LIVE_2"));
    assert_eq!(
        fs::read_to_string(cwd.join("workers.log"))
            .unwrap()
            .lines()
            .count(),
        1
    );
    backend.slots.clear();
    let third = turn(&mut backend, "third-turn");
    assert_eq!(third["messages"].as_array().unwrap().len(), 6);
    assert!(third["messages"].to_string().contains("LIVE_1"));
    let retry = turn(&mut backend, "");
    assert_eq!(retry["messages"].as_array().unwrap().len(), 6);
    let reply = backend.library.chat(id).unwrap().messages[1].id;
    backend.execute(Command::Fork { id: reply }).unwrap();
    let fork_id = backend.library.selected;
    let prior = backend.library.chat(fork_id).unwrap().messages.len();
    backend
        .execute(Command::Compact { key: "test".into() })
        .unwrap();
    for _ in 0..500 {
        std::thread::sleep(Duration::from_millis(20));
        backend.poll().unwrap();
        if backend.runs.is_empty() {
            break;
        }
    }
    assert_eq!(
        backend.failures.get(&fork_id).copied(),
        Some("对话较短，暂无需要压缩的历史。")
    );
    assert_eq!(backend.library.chat(fork_id).unwrap().messages.len(), prior);
    let branch = turn(&mut backend, "branch");
    let fork_files = root
        .join("Agent/sessions")
        .join(backend.library.selected.to_string());
    let branch_file = fs::read_dir(fork_files)
        .unwrap()
        .next()
        .unwrap()
        .unwrap()
        .path();
    assert!(!fs::read_to_string(&branch_file)
        .unwrap()
        .contains("second-turn"));
    let history = branch["messages"].to_string();
    assert!(history.contains("first-turn") && !history.contains("second-turn"));
    backend
        .execute(Command::Mode {
            mode: model::ToolMode::Chat,
        })
        .unwrap();
    let chat = turn(&mut backend, "no-tools");
    assert!(!chat["messages"].to_string().contains("LIVE_"));
    assert!(chat["tools"].as_array().is_none_or(Vec::is_empty));
    backend
        .execute(Command::Mode {
            mode: model::ToolMode::Read,
        })
        .unwrap();
    let read = turn(&mut backend, "read-only")["tools"].to_string();
    assert!(
        read.contains("read") && !read.contains("\"name\":\"write\""),
        "{read:.120}"
    );
    backend
        .execute(Command::Mode {
            mode: model::ToolMode::Full,
        })
        .unwrap();
    let full = turn(&mut backend, "full")["tools"].to_string();
    assert!(full.contains("grep") && full.contains("write"));
    turn(&mut backend, &"travel ".repeat(11500));
    turn(&mut backend, "after-long-prompt");
    let count = backend.library.chats[0].messages.len();
    backend
        .execute(Command::Compact { key: "test".into() })
        .unwrap();
    for _ in 0..500 {
        std::thread::sleep(Duration::from_millis(20));
        backend.poll().unwrap();
        if backend.runs.is_empty() {
            break;
        }
    }
    assert!(
        backend.runs.is_empty() && backend.failures.is_empty(),
        "{:?}",
        backend.failures
    );
    assert_eq!(backend.library.chats[0].messages.len(), count);
    assert_eq!(
        backend.library.chats[0].usage.as_ref().unwrap().compactions,
        1
    );
    backend.slots.clear();
    turn(&mut backend, "after-compact");
    assert_eq!(
        backend.library.chats[0].usage.as_ref().unwrap().compactions,
        1
    );
    // A language switch must update the live Pi system prompt, not the conversation history.
    let snapshot = json!(backend.library);
    let switch = serde_json::from_str(r#"{"op":"language","english":true}"#).unwrap();
    backend.execute(switch).unwrap();
    assert_eq!(json!(backend.library), snapshot);
    let en = turn(&mut backend, "keep-this-message");
    assert!(en["messages"][0]
        .to_string()
        .contains("Reply concisely in English"));
    backend
        .execute(Command::Language { english: false })
        .unwrap();
    let zh = turn(&mut backend, "继续");
    assert!(zh["messages"][0].to_string().contains("默认用中文"));
    assert!(zh["messages"].to_string().contains("keep-this-message"));
    let sessions = root.join("Agent/sessions").join(id.to_string());
    assert!(fs::read_dir(&sessions).unwrap().count() > 0);
    backend.execute(Command::Delete { id }).unwrap();
    assert_eq!(fs::read_dir(&sessions).unwrap().count(), 0);
    assert!(
        first["tools"].to_string().contains("echo"),
        "{:?}",
        first["tools"]
            .as_array()
            .unwrap()
            .iter()
            .map(|t| &t["function"]["name"])
            .collect::<Vec<_>>()
    );
}

#[test]
fn workspace_is_per_chat_and_locked_during_a_turn() {
    let (dir, mut backend) = setup();
    let id = backend.library.selected;
    let folder = dir.path().join("workspace");
    assert!(backend
        .execute(Command::Workspace {
            directory: Some(folder.clone())
        })
        .is_err());
    std::fs::create_dir(&folder).unwrap();
    backend
        .execute(Command::Workspace {
            directory: Some(folder.clone()),
        })
        .unwrap();
    let _sender = inject(&mut backend, "test");
    assert!(backend
        .execute(Command::Workspace { directory: None })
        .is_err());
    backend.execute(Command::Stop { id }).unwrap();
    backend.execute(Command::Create).unwrap();
    assert!(backend
        .library
        .chat(backend.library.selected)
        .unwrap()
        .workspace
        .is_none());
    backend.execute(Command::Select { id }).unwrap();
    assert_eq!(
        backend.library.chat(id).unwrap().workspace.as_deref(),
        folder.canonicalize().unwrap().to_str()
    );
    backend
        .execute(Command::Workspace { directory: None })
        .unwrap();
    assert!(backend.library.chat(id).unwrap().workspace.is_none());
}

fn append(text: &str, steer: bool) -> Command {
    Command::Append {
        text: text.into(),
        images: vec![],
        files: vec![],
        steer,
    }
}

#[test]
fn pending_jobs_are_durable_and_explicit_after_stop() {
    let (dir, mut backend) = setup();
    let id = backend.library.selected;
    let tx = inject(&mut backend, "main");
    let (control, _) = mpsc::channel(1);
    backend.runs.get_mut(&id).unwrap().flow = Some(Flow {
        key: "secret_key".into(),
        control,
        steering: None,
        drain: false,
    });
    backend.execute(append("remove", false)).unwrap();
    let item = backend.library.chat(id).unwrap().queued[0].id;
    backend.execute(append("persist", false)).unwrap();
    backend.execute(Command::Unqueue { id: item }).unwrap();
    tx.try_send(Event::Step(model::Step {
        approval: None,
        name: "read".into(),
        ms: 55,
        failed: false,
    }))
    .unwrap();
    tx.try_send(Event::Delta("partial".into())).unwrap();
    let response = backend.poll().unwrap();
    assert_eq!(response["updates"], json!([]));
    backend.execute(Command::Stop { id }).unwrap();
    assert!(!std::fs::read_to_string(dir.path().join("chats.json"))
        .unwrap()
        .contains("secret_key"));
    let mut restored = Backend::open(dir.path().to_owned(), setup().1.library).unwrap();
    assert!(restored.runs.is_empty());
    let chat = restored.library.chat(id).unwrap();
    assert_eq!(chat.queued.len(), 1);
    assert_eq!(chat.queued[0].text, "persist");
    assert_eq!(chat.messages[1].text, "partial");
    assert_eq!(chat.messages[1].steps[0].ms, 55);
}

#[test]
fn child_is_independent_and_cannot_escalate_mode() {
    let (_dir, mut backend) = setup();
    let parent = backend.library.selected;
    backend
        .execute(Command::Delegate {
            text: "check".into(),
            key: "demo".into(),
        })
        .unwrap();
    let id = backend.library.selected;
    assert_ne!(id, parent);
    let child = backend.library.chat(id).unwrap();
    assert_eq!(child.supervisor, Some(parent));
    assert!(child.mode == model::ToolMode::Read);
    assert!(child
        .workspace
        .as_ref()
        .unwrap()
        .ends_with(&parent.to_string()));
    assert!(backend
        .execute(Command::Mode {
            mode: model::ToolMode::Full
        })
        .is_err());
    assert!(backend
        .execute(Command::Delegate {
            text: "nested".into(),
            key: "demo".into()
        })
        .is_err());
    assert!(backend.library.chat(parent).unwrap().messages.is_empty());
    backend.execute(Command::Stop { id }).unwrap();
    backend.execute(Command::Select { id: parent }).unwrap();
    backend
        .execute(Command::Policy {
            policy: model::ApprovalPolicy::Disabled,
        })
        .unwrap();
    assert!(backend
        .execute(Command::Delegate {
            text: "disabled".into(),
            key: "demo".into()
        })
        .is_err());
}

#[test]
#[ignore = "Set MOWEN_PI_RUNTIME to a trusted isolated Pi runtime"]
fn real_pi_controls_during_approval_and_background_queue() {
    let (dir, mut backend) = setup();
    attach_test_runtime(dir.path());
    let id = backend.library.selected;
    backend
        .execute(Command::Configure {
            service: Service {
                endpoint: "https://mowen.invalid/v1/chat/completions".into(),
                catalog: None,
                model: "test".into(),
            },
        })
        .unwrap();
    backend
        .execute(Command::Send {
            text: "request-write".into(),
            images: vec![],
            files: vec![],
            key: "demo".into(),
        })
        .unwrap();
    let mut approved = false;
    for _ in 0..700 {
        std::thread::sleep(std::time::Duration::from_millis(20));
        backend.poll().unwrap();
        if let Some(request) = backend
            .runs
            .get(&id)
            .and_then(|r| r.pending.as_ref())
            .map(|p| p.0.id)
        {
            assert!(!approved);
            backend.execute(append("next", false)).unwrap();
            backend.execute(append("extra", true)).unwrap();
            let item = backend.library.chat(id).unwrap().queued[0].id;
            assert!(backend.execute(Command::Unqueue { id: item }).is_err());
            std::thread::sleep(std::time::Duration::from_millis(80));
            backend
                .execute(Command::Decide {
                    id,
                    request,
                    allow: true,
                    choice: None,
                })
                .unwrap();
            approved = true;
            backend.execute(Command::Create).unwrap();
        }
        if backend.runs.is_empty() {
            break;
        }
    }
    assert!(
        approved && backend.runs.is_empty() && backend.failures.is_empty(),
        "{:?}",
        backend.failures
    );
    assert_ne!(backend.library.selected, id);
    let chat = backend.library.chat(id).unwrap();
    assert_eq!(chat.messages.len(), 4);
    assert!(chat.messages[0].text.ends_with("补充要求：extra"));
    assert_eq!(chat.messages[1].steps[0].name, "write");
    assert_eq!(chat.messages[2].text, "next");
    assert!(chat.queued.is_empty());
}

#[test]
fn project_trust_revocation_cancels_all_project_turns_only() {
    let (root, mut app) = setup();
    let independent = app.library.selected;
    let _other = inject(&mut app, "independent");
    let folder = root.path().join("work");
    std::fs::create_dir(&folder).unwrap();
    app.execute(Command::AddProject {
        directory: folder.clone(),
        trusted: true,
    })
    .unwrap();
    let first = app.library.selected;
    let project = app.library.projects[0].id;
    assert!(app
        .execute(Command::AddProject {
            directory: folder.join("."),
            trusted: false
        })
        .is_err());
    assert!(app.execute(Command::Workspace { directory: None }).is_err());
    let _a = inject(&mut app, "first");
    app.execute(Command::ProjectChat { id: project }).unwrap();
    let second = app.library.selected;
    let _b = inject(&mut app, "second");
    assert!(app.execute(Command::RemoveProject { id: project }).is_err());
    app.execute(Command::TrustProject {
        id: project,
        trusted: false,
    })
    .unwrap();
    assert_eq!(app.runs.len(), 1);
    assert!(app.runs.contains_key(&independent));
    assert!(app.library.projects[0].identity.is_none());
    for id in [first, second] {
        let chat = app.library.chat(id).unwrap();
        assert_eq!(chat.project, Some(project));
        assert!(chat.policy == model::ApprovalPolicy::Ai);
    }
    app.execute(Command::RemoveProject { id: project }).unwrap();
    assert!(app.library.projects.is_empty());
    assert!(app.library.chat(first).unwrap().project.is_none());
    assert!(folder.is_dir());
}

#[test]
#[ignore = "Set MOWEN_PI_RUNTIME to the embedded Pi runtime"]
fn real_pi_trusted_project_and_independent_review() {
    use std::{fs, time::Duration};
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let folder = dir.path().join("project");
    fs::create_dir(&folder).unwrap();
    app.execute(Command::Configure {
        service: Service {
            catalog: None,
            endpoint: "https://mowen.invalid/v1/chat/completions".into(),
            model: "test".into(),
        },
    })
    .unwrap();
    app.execute(Command::AddProject {
        directory: folder.clone(),
        trusted: true,
    })
    .unwrap();
    let project = app.library.projects[0].id;
    let turn = |app: &mut Backend, text: &str| {
        let id = app.library.selected;
        app.execute(Command::Send {
            text: text.into(),
            files: vec![],
            images: vec![],
            key: "test".into(),
        })
        .unwrap();
        for _ in 0..900 {
            std::thread::sleep(Duration::from_millis(20));
            app.poll().unwrap();
            if app.runs.get(&id).is_some_and(|r| r.pending.is_some()) {
                app.execute(Command::Stop { id }).unwrap();
                return "manual".to_owned();
            }
            if app.runs.is_empty() {
                assert!(app.failures.is_empty(), "{:?}", app.failures);
                return app
                    .library
                    .chat(id)
                    .unwrap()
                    .messages
                    .last()
                    .unwrap()
                    .steps
                    .last()
                    .and_then(|s| s.approval.clone())
                    .unwrap_or_default();
            }
        }
        panic!("tool timed out");
    };
    assert_eq!(turn(&mut app, "request-write"), "项目已信任");
    assert_eq!(
        fs::read_to_string(folder.join("sample.txt")).unwrap(),
        "allowed"
    );
    assert!(!folder.join("review.json").exists());
    assert_eq!(turn(&mut app, "request-list"), "项目已信任");
    let request: Value =
        serde_json::from_slice(&fs::read(folder.join("request.json")).unwrap()).unwrap();
    let tools = request["tools"].to_string();
    for name in ["ls", "grep", "find"] {
        assert!(tools.contains(&format!("\"name\":\"{name}\"")));
    }
    assert_eq!(turn(&mut app, "request-bash"), "项目沙箱");
    assert!(!folder.join("review.json").exists());
    fs::write(
        folder.join("package.json"),
        r#"{"scripts":{"build":"cat sample.txt > artifact.txt"}}"#,
    )
    .unwrap();
    assert_eq!(turn(&mut app, "request-bash build"), "项目沙箱");
    let log: Value =
        serde_json::from_slice(&fs::read(folder.join("request.json")).unwrap()).unwrap();
    assert!(
        log["messages"].as_array().unwrap().last().unwrap()["content"]
            .as_str()
            .unwrap()
            .contains("artifact.txt")
    );
    assert_eq!(
        fs::read_to_string(folder.join("artifact.txt")).unwrap(),
        "allowed"
    );
    assert_eq!(turn(&mut app, "request-bash review"), "AI 已批准");
    assert!(fs::read_to_string(folder.join("review.json"))
        .unwrap()
        .contains("node -p"));
    assert_eq!(turn(&mut app, "request-bash review uncertain"), "manual");
    assert_eq!(turn(&mut app, "request-bash danger"), "manual");
    assert!(folder.join("sample.txt").exists());
    assert_eq!(turn(&mut app, "request-bash external"), "manual");
    app.execute(Command::ProjectChat { id: project }).unwrap();
    app.execute(Command::Policy {
        policy: model::ApprovalPolicy::Always,
    })
    .unwrap();
    assert_eq!(turn(&mut app, "request-read"), "项目已信任");
    assert_eq!(turn(&mut app, "request-bash"), "manual");
    app.execute(Command::TrustProject {
        id: project,
        trusted: false,
    })
    .unwrap();
    assert_eq!(turn(&mut app, "request-read"), "manual");
    app.execute(Command::Policy {
        policy: model::ApprovalPolicy::Ai,
    })
    .unwrap();
    assert_eq!(turn(&mut app, "request-read"), "AI 已批准");
    assert_eq!(turn(&mut app, "request-bash"), "项目沙箱");
    let review: Value =
        serde_json::from_slice(&fs::read(folder.join("review.json")).unwrap()).unwrap();
    assert!(review["tools"].as_array().is_none_or(Vec::is_empty));
    assert!(!review["messages"].to_string().contains("request-write"));
    assert_eq!(turn(&mut app, "request-write uncertain"), "manual");
    fs::write(dir.path().join("external"), "external").unwrap();
    std::os::unix::fs::symlink(dir.path().join("external"), folder.join("linked.txt")).unwrap();
    assert_eq!(turn(&mut app, "request-read linked"), "manual");
    app.execute(Command::TrustProject {
        id: project,
        trusted: true,
    })
    .unwrap();
    assert_eq!(turn(&mut app, "request-read linked"), "manual");
    app.execute(Command::Configure {
        service: Service {
            catalog: None,
            endpoint: "https://api.openai.com/v1/chat/completions".into(),
            model: "gpt-5.6-luna".into(),
        },
    })
    .unwrap();
    app.execute(Command::Fast { enabled: true }).unwrap();
    turn(&mut app, "speed");
    let request: Value =
        serde_json::from_slice(&fs::read(folder.join("request.json")).unwrap()).unwrap();
    assert_eq!(request["service_tier"], "priority");
}

#[test]
fn replaced_folder_does_not_inherit_trust() {
    let (dir, mut app) = setup();
    let root = dir.path().join("project");
    std::fs::create_dir(&root).unwrap();
    app.execute(Command::AddProject {
        directory: root.clone(),
        trusted: true,
    })
    .unwrap();
    std::fs::rename(&root, dir.path().join("old")).unwrap();
    std::fs::create_dir(&root).unwrap();
    assert!(app
        .execute(Command::Send {
            text: "read".into(),
            images: vec![],
            files: vec![],
            key: "test".into()
        })
        .is_err());
    assert!(app.runs.is_empty());
    let reopened = Backend::open(dir.path().to_owned(), app.library).unwrap();
    assert!(reopened.library.projects[0].identity.is_none());
}

#[test]
fn model_switch_preserves_only_compatible_thinking() {
    use model::Thinking::*;
    let (dir, mut backend) = setup();
    let custom = backend.library.chats[0].service.clone();
    let mut service = custom.clone();
    service.catalog = Some(model::Catalog {
        provider: "test".into(),
        oauth: false,
        levels: vec![Low, High, Max],
    });
    backend
        .execute(Command::Thinking { thinking: High })
        .unwrap();
    backend.execute(Command::Configure { service }).unwrap();
    assert!(backend.library.chats[0].thinking == High);
    backend
        .execute(Command::Thinking { thinking: Max })
        .unwrap();
    let service = custom.clone();
    backend.execute(Command::Configure { service }).unwrap();
    assert!(backend.library.chats[0].thinking == Off);
    assert!(backend
        .execute(Command::Thinking { thinking: Max })
        .is_err());
    let mut legacy = backend.library;
    legacy.chats[0].thinking = Max;
    let reopened = Backend::open(dir.path().join("legacy"), legacy).unwrap();
    assert!(reopened.library.chats[0].thinking == Off);
}
