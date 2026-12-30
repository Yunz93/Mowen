// SPDX-License-Identifier: MPL-2.0
use super::*;
use crate::model::Chat;
mod groups;

fn setup() -> (tempfile::TempDir, Backend) {
    let directory = tempfile::tempdir().unwrap();
    let chat = Chat::new(Service {
        catalog: None,
        endpoint: "https://127.0.0.1:1/v1/chat/completions".into(),
        model: "test".into(),
    });
    let initial = Library {
        bots: vec![],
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
            tool: Default::default(),
        },
    );
    tx
}

#[test]
fn project_preferences_affect_only_future_chats_and_survive_restart() {
    let (root, mut app) = setup();
    let folder = root.path().join("project");
    std::fs::create_dir(&folder).unwrap();
    app.execute(Command::AddProject {
        directory: folder,
        trusted: false,
    })
    .unwrap();
    let project = app.library.projects[0].id;
    let old = app.library.selected;
    let mut service = app.library.chats[0].service.clone();
    service.model = "custom".to_string();
    service.endpoint = "http://127.0.0.1:11434/v1/chat/completions".into();
    assert!(service.validate().is_err());
    service.catalog = Some(model::Catalog {
        provider: format!("mowen-openai:{}", Uuid::new_v4()),
        oauth: false,
        levels: vec![model::Thinking::Off],
    });
    let mut insecure = service.clone();
    insecure.endpoint = "http://gateway.invalid/v1/chat/completions".into();
    assert!(insecure.validate().is_err());
    app.library.services.push(service.clone());
    let command = json!({"op":"projectpreferences","id":project,"service":service,"mode":"read"});
    app.execute(serde_json::from_value(command).unwrap())
        .unwrap();
    assert!(app.library.chat(old).unwrap().mode == model::ToolMode::Standard);
    assert!(app.library.chat(old).unwrap().service != service);
    drop(app);
    let (_unused, fallback) = setup();
    let mut app = Backend::open(root.path().to_owned(), fallback.library).unwrap();
    app.execute(Command::ProjectChat { id: project }).unwrap();
    let chat = &app.library.chats[0];
    assert!(chat.mode == model::ToolMode::Read && chat.service == service);
    assert!(chat.policy == model::ApprovalPolicy::Ai);
    app.execute(Command::ProjectPreferences {
        id: project,
        service: None,
        mode: None,
    })
    .unwrap();
    app.execute(Command::ProjectChat { id: project }).unwrap();
    assert!(app.library.chats[0].mode == model::ToolMode::Standard);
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
fn reply_positions_include_buffered_utf8_and_survive_reopen() {
    let (dir, mut app) = setup();
    let id = app.library.selected;
    let tx = inject(&mut app, "timeline");
    let step = || {
        Event::Step(serde_json::from_value(json!({"name":"read","ms":12,"failed":false})).unwrap())
    };
    tx.try_send(Event::Delta("先".into())).unwrap();
    app.poll().unwrap();
    tx.try_send(Event::Delta("看看🔎".into())).unwrap();
    tx.try_send(step()).unwrap();
    tx.try_send(step()).unwrap();
    tx.try_send(Event::Delta("再改".into())).unwrap();
    tx.try_send(step()).unwrap();
    tx.try_send(Event::Delta("好了".into())).unwrap();
    let response = app.poll().unwrap();
    let row = &response["library"]["chats"][0]["messages"][1];
    assert_eq!(row["text"], "先看看🔎再改好了");
    assert_eq!(row["steps"][0]["textOffset"], "先看看🔎".len());
    assert_eq!(row["steps"][1]["textOffset"], "先看看🔎".len());
    assert_eq!(row["steps"][2]["textOffset"], "先看看🔎再改".len());
    tx.try_send(Event::Delta("!".into())).unwrap();
    tx.try_send(Event::End(Ok(()))).unwrap();
    assert_eq!(app.poll().unwrap()["updates"][0]["text"], "!");
    drop(app);
    let mut restored = Backend::open(dir.path().to_owned(), setup().1.library).unwrap();
    let reply = &restored.library.chat(id).unwrap().messages[1];
    assert_eq!(reply.text, "先看看🔎再改好了!");
    assert_eq!(reply.steps[2].text_offset, Some("先看看🔎再改".len()));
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
    std::fs::rename(&backend.file, dir.path().join("previous")).unwrap();
    std::fs::create_dir(&backend.file).unwrap();
    backend.execute(Command::Create).unwrap();
    assert!(backend.storage_error.is_some());
    std::fs::remove_dir(&backend.file).unwrap();
    backend.execute(Command::Save).unwrap();
    assert!(backend.storage_error.is_none());
    let restored = Backend::open(dir.path().to_owned(), setup().1.library)
        .unwrap()
        .library;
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
            tool: Default::default(),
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
                sandboxed: false,
                web_turn: false,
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
#[ignore = "Set MOWEN_PI_RUNTIME to the embedded Pi runtime"]
fn real_pi_legacy_deepseek_verifies_and_sends_the_same_model() {
    verify_and_send(Service {
        catalog: Some(model::Catalog {
            provider: "deepseek".into(),
            oauth: false,
            levels: vec![model::Thinking::Off],
        }),
        endpoint: "https://api.deepseek.com".into(),
        model: "deepseek-v4-flash".into(),
    });
}

#[test]
#[ignore = "Set MOWEN_PI_RUNTIME to the embedded Pi runtime"]
fn real_pi_pins_custom_gateway_and_protocol() {
    for (api, path) in [("openai", "chat/completions"), ("anthropic", "messages")] {
        verify_and_send(Service {
            catalog: Some(model::Catalog {
                provider: format!("mowen-{api}:{}", Uuid::new_v4()),
                oauth: false,
                levels: vec![model::Thinking::Off],
            }),
            endpoint: format!("http://127.0.0.1:11434/tenant/v1/{path}"),
            model: "local-demo".into(),
        });
    }
}

fn verify_and_send(service: Service) {
    use std::{thread::sleep, time::Duration};
    let (dir, mut backend) = setup();
    attach_test_runtime(dir.path());
    let id = backend.library.selected;
    backend.verify(id, service.clone(), "demo".into()).unwrap();
    for _ in 0..750 {
        sleep(Duration::from_millis(20));
        if backend.verification(id).unwrap()["verified"] == true {
            break;
        }
    }
    assert!(backend.probe.is_none());
    backend.execute(Command::Configure { service }).unwrap();
    backend
        .execute(Command::Send {
            documents: HashMap::new(),
            text: "ping".into(),
            images: vec![],
            files: vec![],
            key: "demo".into(),
        })
        .unwrap();
    for _ in 0..750 {
        sleep(Duration::from_millis(20));
        backend.poll().unwrap();
        if !backend.runs.contains_key(&id) {
            break;
        }
    }
    assert!(backend.runs.is_empty());
    assert!(backend.failures.is_empty(), "{:?}", backend.failures);
    assert_eq!(backend.library.chats[0].messages[1].text, "OK");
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
                documents: HashMap::new(),
                text: "request-write timeline-fixture".into(),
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
        let reply = backend.library.chats[0].messages.last().unwrap();
        assert_eq!(reply.text, "开始检查。已处理");
        assert_eq!(reply.steps[0].text_offset, Some("开始检查。".len()));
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
                documents: HashMap::new(),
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
    let (prompts, sent) = turn(Risk, "request-bash pipeline");
    assert!(prompts.is_empty());
    assert!(sent["messages"].to_string().contains("1:LOCAL_OK"));
    assert_eq!(turn(Risk, "request-bash danger").0, ["bash"]);
    assert_eq!(turn(Always, "request-bash pipeline").0, ["bash"]);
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
            Command::Retry {
                documents: HashMap::new(),
                key: "test".into(),
            }
        } else {
            Command::Send {
                documents: HashMap::new(),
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
    let total = &backend.library.chat(id).unwrap().meter[0];
    assert_eq!(
        (
            total.tokens,
            total.input,
            total.output,
            total.requests,
            total.unpriced
        ),
        (20, 14, 6, 2, 2)
    );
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
    backend.execute(Command::FullAccess { id }).unwrap();
    backend.execute(Command::Fork { id: reply }).unwrap();
    let fork_id = backend.library.selected;
    assert!(backend.full_access.contains(&id));
    assert!(!backend.full_access.contains(&fork_id));
    let prior = backend.library.chat(fork_id).unwrap().messages.len();
    backend
        .execute(Command::Compact {
            documents: HashMap::new(),
            key: "test".into(),
        })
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
        .execute(Command::Compact {
            documents: HashMap::new(),
            key: "test".into(),
        })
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
    // Legacy extensions remain enabled. A change must also retire any cached worker.
    let project = Uuid::new_v4();
    let grants = |allowed: Uuid| {
        fs::write(
            root.join("resources.json"),
            json!([{"id":resource,"enabled":true,
            "relativePath":"index.js","projectIDs":[allowed.to_string().to_uppercase()]}])
            .to_string(),
        )
        .unwrap();
        let mut config = mcp.clone();
        config["mowenProjects"] = json!({"demo":[allowed]});
        fs::write(root.join("Agent/mcp.json"), config.to_string()).unwrap();
    };
    grants(project);
    let outside = turn(&mut backend, "without-project");
    assert!(!outside["messages"][0].to_string().contains("LIVE_"));
    assert!(!outside["tools"].to_string().contains("echo"));
    let directory = root
        .join("Sessions")
        .join(fork_id.to_string())
        .canonicalize()
        .unwrap()
        .to_str()
        .unwrap()
        .to_owned();
    backend.library.projects.push(model::Project {
        id: project,
        directory: directory.clone(),
        identity: None,
        service: None,
        mode: None,
    });
    let chat = backend.library.chat(fork_id).unwrap();
    chat.workspace = Some(directory);
    chat.project = Some(project);
    let inside = turn(&mut backend, "with-project");
    assert!(inside["messages"][0].to_string().contains("LIVE_1"));
    assert!(inside["tools"].to_string().contains("echo"));
    grants(Uuid::new_v4());
    let revoked = turn(&mut backend, "revoked");
    assert!(!revoked["messages"][0].to_string().contains("LIVE_"));
    assert!(!revoked["tools"].to_string().contains("echo"));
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
fn queued_steering_is_atomic_and_bound_to_one_reply() {
    let (_dir, mut app) = setup();
    let chat = app.library.selected;
    let events = inject(&mut app, "original");
    let (control, mut receiver) = mpsc::channel(1);
    app.runs.get_mut(&chat).unwrap().flow = Some(Flow {
        documents: HashMap::new(),
        key: "fixture".into(),
        control,
        steering: None,
        drain: false,
    });
    for text in ["first", "guide", "last"] {
        app.execute(append(text, false)).unwrap();
    }
    app.execute(Command::Append {
        text: "image".into(),
        images: vec!["YQ==".into()],
        files: vec![],
        steer: false,
    })
    .unwrap();
    let state = app.library.chat(chat).unwrap();
    let reply = state.messages.last().unwrap().id;
    let id = state.queued[1].id;
    let image = state.queued[3].id;
    let order = |app: &mut Backend| {
        app.library
            .chat(chat)
            .unwrap()
            .queued
            .iter()
            .map(|m| m.text.clone())
            .collect::<Vec<_>>()
    };
    let steer = || Command::Steer { id, reply };
    assert!(app
        .execute(Command::Steer {
            id,
            reply: Uuid::new_v4()
        })
        .is_err());
    assert!(app.execute(Command::Steer { id: image, reply }).is_err());
    app.runs.get_mut(&chat).unwrap().compact = true;
    assert!(app.execute(steer()).is_err());
    app.runs.get_mut(&chat).unwrap().compact = false;
    assert_eq!(order(&mut app), ["first", "guide", "last", "image"]);
    let status = app.execute(steer()).unwrap();
    assert_eq!(status["steering"], json!([id]));
    assert_eq!(
        receiver.try_recv().unwrap(),
        json!({"steer":true,"reply":reply,"id":id,"text":"guide"})
    );
    assert!(app.execute(steer()).is_err());
    assert!(app.execute(Command::Unqueue { id }).is_err());
    assert!(app.execute(append("duplicate", true)).is_err());
    assert_eq!(order(&mut app), ["guide", "first", "last", "image"]);
    events.try_send(Event::Steered(id)).unwrap();
    events.try_send(Event::Steered(id)).unwrap();
    app.poll().unwrap();
    assert_eq!(order(&mut app), ["first", "last", "image"]);
    assert_eq!(
        app.library.chat(chat).unwrap().messages[0]
            .text
            .matches("guide")
            .count(),
        1
    );
    assert!(app.execute(steer()).is_err());
    let second = app.library.chat(chat).unwrap().queued[1].id;
    drop(receiver);
    assert!(app.execute(Command::Steer { id: second, reply }).is_err());
    assert_eq!(order(&mut app), ["first", "last", "image"]);
    app.execute(Command::Stop { id: chat }).unwrap();
    assert!(app.execute(Command::Steer { id: second, reply }).is_err());
}

#[test]
fn unconsumed_guidance_survives_a_failed_turn_and_restart() {
    let (dir, mut app) = setup();
    let id = app.library.selected;
    let events = inject(&mut app, "original");
    let (control, _receiver) = mpsc::channel(1);
    app.runs.get_mut(&id).unwrap().flow = Some(Flow {
        documents: HashMap::new(),
        key: "fixture".into(),
        control,
        steering: None,
        drain: false,
    });
    for index in 0..12 {
        app.execute(append(&format!("message {index}"), false))
            .unwrap();
    }
    let chat = app.library.chat(id).unwrap();
    let last = chat.queued[11].id;
    let reply = chat.messages.last().unwrap().id;
    app.execute(Command::Steer { id: last, reply }).unwrap();
    events.try_send(Event::End(Err("fixture"))).unwrap();
    let state = app.poll().unwrap();
    assert_eq!(state["steering"], json!([]));
    assert!(app.runs.is_empty());
    let mut restored = Backend::open(dir.path().to_owned(), setup().1.library).unwrap();
    let chat = restored.library.chat(id).unwrap();
    assert_eq!(chat.queued.len(), 12);
    assert_eq!(chat.queued[0].id, last);
    assert_eq!(chat.queued[1].text, "message 0");
    assert_eq!(chat.queued[11].text, "message 10");
    assert_eq!(chat.messages[0].text, "original");
    restored.execute(Command::Unqueue { id: last }).unwrap();
}

#[test]
fn pending_jobs_are_durable_and_explicit_after_stop() {
    let (dir, mut backend) = setup();
    let id = backend.library.selected;
    let tx = inject(&mut backend, "main");
    let (control, _) = mpsc::channel(1);
    backend.runs.get_mut(&id).unwrap().flow = Some(Flow {
        documents: HashMap::new(),
        key: "secret_key".into(),
        control,
        steering: None,
        drain: false,
    });
    backend.execute(append("remove", false)).unwrap();
    let item = backend.library.chat(id).unwrap().queued[0].id;
    backend.execute(append("persist", false)).unwrap();
    backend.execute(Command::Unqueue { id: item }).unwrap();
    tx.try_send(Event::Tool(transport::ToolActivity {
        name: "bash".into(),
        command: Some("git status --short".into()),
        output: Some("transient-preview".into()),
        ..Default::default()
    }))
    .unwrap();
    let live = backend.poll().unwrap();
    assert_eq!(
        live["tools"][id.to_string()]["command"],
        "git status --short"
    );
    assert_eq!(live["tools"][id.to_string()]["output"], "transient-preview");
    tx.try_send(Event::Step(model::Step {
        text_offset: None,
        approval: None,
        name: "bash".into(),
        command: Some("git status --short".into()),
        blocked: false,
        ms: 55,
        failed: false,
    }))
    .unwrap();
    tx.try_send(Event::Delta("partial".into())).unwrap();
    let response = backend.poll().unwrap();
    assert_eq!(response["updates"], json!([]));
    backend.execute(Command::Stop { id }).unwrap();
    assert!(
        !String::from_utf8_lossy(&std::fs::read(dir.path().join("chats.sqlite")).unwrap())
            .contains("secret_key")
    );
    let mut restored = Backend::open(dir.path().to_owned(), setup().1.library).unwrap();
    assert!(restored.runs.is_empty());
    let chat = restored.library.chat(id).unwrap();
    assert_eq!(chat.queued.len(), 1);
    assert_eq!(chat.queued[0].text, "persist");
    assert_eq!(chat.messages[1].text, "partial");
    assert!(!serde_json::to_string(&chat)
        .unwrap()
        .contains("transient-preview"));
    assert_eq!(chat.messages[1].steps[0].ms, 55);
    assert_eq!(
        chat.messages[1].steps[0].command.as_deref(),
        Some("git status --short")
    );
}

#[test]
fn child_is_independent_and_cannot_escalate_mode() {
    let (_dir, mut backend) = setup();
    let parent = backend.library.selected;
    backend.execute(Command::FullAccess { id: parent }).unwrap();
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
    assert!(!backend.full_access.contains(&id));
    assert!(backend.execute(Command::FullAccess { id }).is_err());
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
    for from_queue in [false, true] {
        exercise_pi_steering(from_queue);
    }
}

fn exercise_pi_steering(from_queue: bool) {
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
            documents: HashMap::new(),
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
            if from_queue {
                backend.execute(append("extra", false)).unwrap();
                let chat = backend.library.chat(id).unwrap();
                let command = Command::Steer {
                    id: chat.queued[1].id,
                    reply: chat.messages.last().unwrap().id,
                };
                backend.execute(command).unwrap();
            } else {
                backend.execute(append("extra", true)).unwrap();
            }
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
    assert_eq!(app.library.selected, independent);
    assert!(app.library.chat(first).is_err());
    assert!(app.library.chat(second).is_err());
    assert!(app.runs.contains_key(&independent));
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
            documents: HashMap::new(),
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
    let reply = app.library.chats[0].messages.last().unwrap().id;
    let report = dir
        .path()
        .join("Changes")
        .join(project.to_string())
        .join(format!("{reply}.json"));
    let report: Value = serde_json::from_slice(&fs::read(report).unwrap()).unwrap();
    assert_eq!(report["copies"], false);
    assert!(report["changes"]
        .as_array()
        .unwrap()
        .iter()
        .any(|entry| entry["path"] == "sample.txt" && entry["kind"] == "added"));
    assert!(!folder.join("review.json").exists());
    assert_eq!(turn(&mut app, "request-list"), "项目已信任");
    assert_eq!(turn(&mut app, "request-list empty-root"), "项目已信任");
    let request: Value =
        serde_json::from_slice(&fs::read(folder.join("request.json")).unwrap()).unwrap();
    let tools = request["tools"].to_string();
    for name in ["ls", "grep", "find"] {
        assert!(tools.contains(&format!("\"name\":\"{name}\"")));
    }
    assert_eq!(turn(&mut app, "request-bash"), "项目沙箱");
    assert_eq!(turn(&mut app, "request-bash pipeline"), "项目沙箱");
    let pipeline: Value =
        serde_json::from_slice(&fs::read(folder.join("request.json")).unwrap()).unwrap();
    let output = pipeline["messages"].as_array().unwrap().last().unwrap()["content"]
        .as_str()
        .unwrap();
    assert!(output.contains("1:allowed"), "{output}");
    assert!(!folder.join("review.json").exists());
    fs::write(
        folder.join("package.json"),
        r#"{"scripts":{"build":"cat sample.txt > artifact.txt","test:unit":"node test.js"}}"#,
    )
    .unwrap();
    let id = app.library.selected;
    let pipeline = app
        .library
        .chat(id)
        .unwrap()
        .messages
        .last()
        .unwrap()
        .steps
        .last()
        .unwrap()
        .command
        .as_deref()
        .unwrap();
    assert!(pipeline.contains("| wc -l; grep -En") && pipeline.ends_with("| head -5;"));
    assert_eq!(turn(&mut app, "request-bash build"), "项目沙箱");
    let build = app
        .library
        .chat(id)
        .unwrap()
        .messages
        .last()
        .unwrap()
        .steps
        .last()
        .unwrap();
    assert_eq!(build.command.as_deref(), Some("npm run build"));
    assert!(!build.blocked);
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
    fs::write(
        folder.join("test.js"),
        r#"require("node:fs").writeFileSync("node-result.txt", "entry")"#,
    )
    .unwrap();
    fs::write(
        folder.join("board.test.cjs"),
        r#"require("node:test")("board", () => require("node:fs").appendFileSync("node-result.txt", "-runner"))"#,
    )
    .unwrap();
    assert_eq!(turn(&mut app, "request-bash unit-task"), "项目沙箱");
    assert_eq!(
        fs::read_to_string(folder.join("node-result.txt")).unwrap(),
        "entry"
    );
    fs::remove_file(folder.join("node-result.txt")).unwrap();
    assert_eq!(turn(&mut app, "request-bash node-entry"), "项目沙箱");
    assert_eq!(turn(&mut app, "request-bash node-runner"), "项目沙箱");
    assert_eq!(
        fs::read_to_string(folder.join("node-result.txt")).unwrap(),
        "entry-runner"
    );
    assert!(!folder.join("review.json").exists());
    app.execute(Command::Policy {
        policy: model::ApprovalPolicy::Request,
    })
    .unwrap();
    assert_eq!(turn(&mut app, "request-write"), "项目已信任");
    assert_eq!(turn(&mut app, "request-bash pipeline"), "项目沙箱");
    assert_eq!(turn(&mut app, "request-bash build"), "项目沙箱");
    assert_eq!(turn(&mut app, "request-bash node-entry"), "项目沙箱");
    assert_eq!(turn(&mut app, "request-bash inline"), "manual");
    assert_eq!(turn(&mut app, "request-bash review"), "manual");
    assert_eq!(turn(&mut app, "request-bash external"), "manual");
    assert_eq!(turn(&mut app, "request-bash network"), "manual");
    assert_eq!(turn(&mut app, "request-bash private-host"), "manual");
    assert_eq!(turn(&mut app, "request-bash danger"), "manual");
    assert!(!folder.join("review.json").exists());
    app.execute(Command::FullAccess { id }).unwrap();
    assert_eq!(turn(&mut app, "request-bash review"), "完全访问");
    assert_eq!(turn(&mut app, "request-read"), "完全访问");
    fs::write(dir.path().join("external"), "OUTSIDE_FIXTURE_OK").unwrap();
    assert_eq!(turn(&mut app, "request-bash external"), "完全访问");
    let full: Value =
        serde_json::from_slice(&fs::read(folder.join("request.json")).unwrap()).unwrap();
    assert!(
        full["messages"].as_array().unwrap().last().unwrap()["content"]
            .as_str()
            .unwrap()
            .contains("OUTSIDE_FIXTURE_OK")
    );
    assert!(!folder.join("review.json").exists());
    app.execute(Command::Policy {
        policy: model::ApprovalPolicy::Ai,
    })
    .unwrap();
    assert_eq!(turn(&mut app, "request-bash network"), "manual");
    assert_eq!(turn(&mut app, "request-bash private-host"), "manual");
    assert_eq!(turn(&mut app, "request-bash inline"), "项目沙箱");
    assert_eq!(turn(&mut app, "request-bash stats"), "项目沙箱");
    let stats: Value =
        serde_json::from_slice(&fs::read(folder.join("request.json")).unwrap()).unwrap();
    // Apple's python3 shim may prepend Xcode diagnostics on stderr.
    assert_eq!(
        stats["messages"].as_array().unwrap().last().unwrap()["content"]
            .as_str()
            .unwrap()
            .lines()
            .last(),
        Some("7")
    );
    assert!(!folder.join("review.json").exists());
    assert_eq!(turn(&mut app, "request-bash review"), "AI 已批准");
    assert!(fs::read_to_string(folder.join("review.json"))
        .unwrap()
        .contains("review-output.txt"));
    assert_eq!(turn(&mut app, "request-bash review uncertain"), "manual");
    assert_eq!(turn(&mut app, "request-bash danger"), "manual");
    assert!(folder.join("sample.txt").exists());
    assert_eq!(turn(&mut app, "request-bash external"), "manual");
    app.execute(Command::ProjectChat { id: project }).unwrap();
    app.execute(Command::Policy {
        policy: model::ApprovalPolicy::Risk,
    })
    .unwrap();
    assert_eq!(turn(&mut app, "request-bash pipeline"), "项目沙箱");
    assert_eq!(turn(&mut app, "request-bash build"), "项目沙箱");
    assert_eq!(turn(&mut app, "request-bash unit-task"), "项目沙箱");
    assert_eq!(turn(&mut app, "request-bash inline"), "manual");
    assert_eq!(turn(&mut app, "request-bash danger"), "manual");
    app.execute(Command::Policy {
        policy: model::ApprovalPolicy::Always,
    })
    .unwrap();
    assert_eq!(turn(&mut app, "request-read"), "项目已信任");
    assert_eq!(turn(&mut app, "request-bash"), "manual");
    assert_eq!(turn(&mut app, "request-bash unit-task"), "manual");
    app.execute(Command::TrustProject {
        id: project,
        trusted: false,
    })
    .unwrap();
    assert_eq!(turn(&mut app, "request-read"), "manual");
    app.execute(Command::Policy {
        policy: model::ApprovalPolicy::Request,
    })
    .unwrap();
    assert_eq!(turn(&mut app, "request-bash unit-task"), "manual");
    assert_eq!(turn(&mut app, "request-bash node-entry"), "manual");
    assert_eq!(turn(&mut app, "request-write"), "manual");
    app.execute(Command::Policy {
        policy: model::ApprovalPolicy::Ai,
    })
    .unwrap();
    assert_eq!(turn(&mut app, "request-bash inline"), "AI 已批准");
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
    // The fixture reports 7 input and 3 output tokens. The compatible
    // transport has zero Pi cost, but the official Fast rates still apply.
    let row = app
        .library
        .chat(app.library.selected)
        .unwrap()
        .meter
        .iter()
        .find(|row| row.model == "gpt-5.6-luna")
        .unwrap();
    assert!(row.currency == Some(meter::Currency::Usd));
    assert_eq!(row.unpriced, 0);
    assert_eq!(row.tokens, 10);
    assert!((row.cost - 0.00001).abs() < 1e-12);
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
            documents: HashMap::new(),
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

#[test]
fn native_host_selects_one_absolute_engine_per_process() {
    assert!(!transport::select_runtime(PathBuf::from("project/Pi")));
    let runtime = std::env::temp_dir().join("MowenPi.bundle/Contents/Resources/Pi");
    assert!(transport::select_runtime(runtime.clone()));
    assert!(transport::select_runtime(runtime.clone()));
    assert!(!transport::select_runtime(runtime.join("other")));
}

#[test]
fn full_access_requires_an_idle_selected_writable_chat_and_is_never_durable() {
    let (dir, mut app) = setup();
    let id = app.library.selected;
    let _tx = inject(&mut app, "test");
    assert!(app.execute(Command::FullAccess { id }).is_err());
    app.execute(Command::Stop { id }).unwrap();
    app.execute(Command::Policy {
        policy: model::ApprovalPolicy::Always,
    })
    .unwrap();
    let snapshot = app.execute(Command::FullAccess { id }).unwrap();
    assert_eq!(snapshot["fullAccess"], json!([id]));
    assert_eq!(snapshot["library"]["chats"][0]["policy"], "always");
    let bytes = std::fs::read(dir.path().join("chats.sqlite")).unwrap();
    let disk = String::from_utf8_lossy(&bytes);
    assert!(!disk.contains("fullAccess") && !disk.contains("unrestricted"));
    assert!(serde_json::from_str::<model::ApprovalPolicy>(r#""unrestricted""#).is_err());
    app.execute(Command::Project).unwrap();
    assert_eq!(app.full_access.len(), 1);
    assert!(!app.full_access.contains(&app.library.selected));
    assert!(app.execute(Command::FullAccess { id }).is_err());
    app.execute(Command::Select { id }).unwrap();
    app.execute(Command::Workspace { directory: None }).unwrap();
    assert!(app.full_access.is_empty());
    app.execute(Command::FullAccess { id }).unwrap();
    for mode in [model::ToolMode::Read, model::ToolMode::Chat] {
        app.execute(Command::Mode { mode }).unwrap();
        assert!(app.full_access.is_empty());
        assert!(app.execute(Command::FullAccess { id }).is_err());
    }
}

#[test]
fn revoking_project_trust_revokes_temporary_access() {
    let (dir, mut app) = setup();
    app.execute(Command::AddProject {
        directory: dir.path().to_owned(),
        trusted: true,
    })
    .unwrap();
    let id = app.library.selected;
    let project = app.library.projects[0].id;
    app.execute(Command::FullAccess { id }).unwrap();
    app.execute(Command::TrustProject {
        id: project,
        trusted: false,
    })
    .unwrap();
    assert!(app.full_access.is_empty());
    assert!(app.library.chat(id).unwrap().policy == model::ApprovalPolicy::Ai);
}

#[test]
fn failed_project_creation_can_retry_and_failed_revoke_survives_restart() {
    use std::fs;
    let (dir, mut app) = setup();
    let project = dir.path().join("code");
    fs::create_dir(&project).unwrap();
    let add = || Command::AddProject {
        directory: project.clone(),
        trusted: true,
    };
    let original = app.library.selected;
    fs::rename(&app.file, dir.path().join("previous")).unwrap();
    fs::create_dir(&app.file).unwrap();
    app.execute(add()).unwrap();
    assert!(app.storage_error.is_some());
    assert_eq!(app.library.selected, original);
    assert!(app.library.projects.is_empty());
    assert_eq!(app.library.chats.len(), 1);
    fs::remove_dir(&app.file).unwrap();
    app.execute(add()).unwrap();
    assert!(app.storage_error.is_none());
    let id = app.library.projects[0].id;
    let backup = dir.path().join("saved");
    fs::rename(&app.file, &backup).unwrap();
    fs::create_dir(&app.file).unwrap();
    app.execute(Command::TrustProject { id, trusted: false })
        .unwrap();
    assert!(app.storage_error.is_some());
    fs::remove_dir(&app.file).unwrap();
    fs::rename(backup, &app.file).unwrap();
    let mut reopened = Backend::open(dir.path().to_owned(), setup().1.library).unwrap();
    assert!(reopened.library.projects[0].identity.is_none());
    reopened
        .execute(Command::TrustProject { id, trusted: true })
        .unwrap();
    let restored = Backend::open(dir.path().to_owned(), setup().1.library).unwrap();
    assert!(restored.library.projects[0].identity.is_some());
}

#[test]
fn checkpoint_requires_continuous_opt_in_and_ignores_sensitive_paths() {
    use std::{
        fs,
        os::unix::fs::{symlink, MetadataExt},
    };
    let dir = tempfile::tempdir().unwrap();
    let base = dir.path().canonicalize().unwrap();
    let folder = base.join("project");
    fs::create_dir(&folder).unwrap();
    let project = Uuid::new_v4();
    let target = base.join("Changes").join(project.to_string());
    fs::create_dir_all(&target).unwrap();
    let flag = target.join("enabled");
    let attr = fs::metadata(&folder).unwrap();
    let identity = format!("{}:{}", attr.dev(), attr.ino());
    let file = folder.join("main.swift");
    fs::write(&file, "initial").unwrap();
    for (before, after) in [(false, false), (false, true), (true, false), (true, true)] {
        let set = |on| {
            if on {
                fs::write(&flag, &identity).unwrap()
            } else if flag.exists() {
                fs::remove_file(&flag).unwrap()
            }
        };
        set(before);
        let reply = Uuid::new_v4();
        let request = json!({"projectID":project,"reply":reply,"workspace":folder});
        let original = fs::read_to_string(&file).unwrap();
        let watch = changes::Watch::begin(&base, &request).unwrap();
        if before != after {
            set(after);
        }
        fs::write(&file, reply.to_string()).unwrap();
        for name in [".env", "auth.json", "prod.p8", "credentials.txt"] {
            fs::write(folder.join(name), "sensitive").unwrap();
        }
        symlink(&file, folder.join(reply.to_string())).unwrap();
        watch.finish().unwrap();
        let raw = fs::read_to_string(target.join(format!("{reply}.json"))).unwrap();
        let data: Value = serde_json::from_str(&raw).unwrap();
        assert_eq!(data["changes"].as_array().unwrap().len(), 1);
        assert_eq!(data["copies"], before && after);
        assert_eq!(
            data["changes"][0]["original"].as_str(),
            (before && after).then_some(original.as_str())
        );
        let changed = reply.to_string();
        assert_eq!(
            data["changes"][0]["result"].as_str(),
            (before && after).then_some(changed.as_str())
        );
        assert!(!raw.contains("sensitive"));
    }
}

#[test]
fn unsent_draft_identity_and_image_history_survive_restart() {
    let (dir, mut app) = setup();
    let id = app.library.selected;
    let reopen = || Backend::open(dir.path().to_owned(), setup().1.library).unwrap();
    assert_eq!(reopen().library.selected, id);
    let image = "iVBORw0KGgo=".to_string();
    app.library.chat(id).unwrap().messages = vec![
        Message::prompt("image".into(), vec![image.clone()], vec![]).unwrap(),
        Message::reply("test".into()),
    ];
    app.execute(Command::Save).unwrap();
    assert!(app.storage_error.is_none());
    let mut opened = reopen();
    assert_eq!(opened.library.chat(id).unwrap().messages[0].images, [image]);
    opened.execute(Command::Delete { id }).unwrap();
    let db = rusqlite::Connection::open(&opened.file).unwrap();
    let count: i64 = db
        .query_row("SELECT COUNT(*) FROM images", [], |r| r.get(0))
        .unwrap();
    assert_eq!(count, 0);
}

#[test]
fn removing_project_cleans_only_its_generated_files() {
    use std::fs;
    let (dir, mut app) = setup();
    let workspace = dir.path().join("project");
    fs::create_dir(&workspace).unwrap();
    app.execute(Command::AddProject {
        directory: workspace.clone(),
        trusted: true,
    })
    .unwrap();
    let id = app.library.projects[0].id;
    let reports = dir.path().join("Changes").join(id.to_string());
    fs::create_dir_all(&reports).unwrap();
    let file = reports.join(format!("{}.json", Uuid::new_v4()));
    fs::write(&file, "original").unwrap();
    fs::write(reports.join("other.json"), "preserve").unwrap();
    fs::write(reports.join("enabled"), "on").unwrap();
    fs::write(reports.join("actions.txt"), "legacy").unwrap();
    fs::write(reports.join("templates.json"), "[]").unwrap();
    app.execute(Command::RemoveProject { id }).unwrap();
    assert!(!file.exists() && !reports.join("enabled").exists());
    assert!(!reports.join("actions.txt").exists());
    assert!(!reports.join("templates.json").exists());
    assert!(reports.join("other.json").is_file());
    assert!(workspace.is_dir());
}

#[test]
#[ignore = "Set MOWEN_PI_RUNTIME to the embedded Pi runtime"]
fn real_pi_stop_reaps_silent_project_build() {
    use std::{fs, thread::sleep, time::Duration};
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let folder = dir.path().join("build-project");
    fs::create_dir(&folder).unwrap();
    fs::write(
        folder.join("package.json"),
        r#"{"scripts":{"build":"node silent.cjs"}}"#,
    )
    .unwrap();
    fs::write(
        folder.join("silent.cjs"),
        r#"
        const fs = require("node:fs");
        fs.writeFileSync("started", "1");
        setTimeout(() => fs.writeFileSync("late", "1"), 1500);
    "#,
    )
    .unwrap();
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
        trusted: false,
    })
    .unwrap();
    let id = app.library.selected;
    app.execute(Command::Send {
        documents: HashMap::new(),
        text: "request-bash build".into(),
        images: vec![],
        files: vec![],
        key: "test".into(),
    })
    .unwrap();
    for _ in 0..800 {
        app.poll().unwrap();
        if folder.join("started").exists() {
            break;
        }
        assert!(app.runs.get(&id).is_some_and(|run| run.pending.is_none()));
        sleep(Duration::from_millis(20));
    }
    assert!(folder.join("started").exists());
    app.execute(Command::Stop { id }).unwrap();
    assert!(app.runs.is_empty());
    sleep(Duration::from_millis(1900));
    assert!(
        !folder.join("late").exists(),
        "detached command continued after Stop"
    );
}

#[test]
#[ignore = "requires bundled Pi"]
fn real_pi_worktree_turn_fork_and_checkpoint_scope() {
    use std::{fs, process::Command as Git, time::Duration};
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let root = dir.path().canonicalize().unwrap();
    let repo = root.join("main");
    fs::create_dir(&repo).unwrap();
    let git = |args: &[&str]| {
        assert!(Git::new("/usr/bin/git")
            .current_dir(&repo)
            .args([
                "-c",
                "core.hooksPath=/dev/null",
                "-c",
                "user.name=Mowen",
                "-c",
                "user.email=test@example.invalid",
                "-c",
                "commit.gpgSign=false"
            ])
            .args(args)
            .status()
            .unwrap()
            .success());
    };
    git(&["init", "-q"]);
    fs::write(repo.join("sample.txt"), "base").unwrap();
    git(&["add", "--", "sample.txt"]);
    git(&["commit", "-qm", "initial"]);
    app.execute(Command::Configure {
        service: Service {
            catalog: None,
            endpoint: "https://mowen.invalid/v1/chat/completions".into(),
            model: "test".into(),
        },
    })
    .unwrap();
    app.execute(Command::AddProject {
        directory: repo.clone(),
        trusted: true,
    })
    .unwrap();
    let project = app.library.projects[0].id;
    let tree = Uuid::new_v4();
    let checkout = root
        .join("Worktrees")
        .join(project.to_string())
        .join(tree.to_string());
    let bind = || Command::Worktree {
        id: project,
        request: tree,
    };
    assert!(app.execute(bind()).is_err());
    git(&[
        "worktree",
        "add",
        "-qb",
        "mowen/test",
        checkout.to_str().unwrap(),
        "HEAD",
    ]);
    app.execute(bind()).unwrap();
    assert!(app.execute(bind()).is_err());
    let id = app.library.selected;
    let changes = root.join("Changes").join(project.to_string());
    fs::create_dir_all(&changes).unwrap();
    let identity = model::Project::fingerprint(checkout.to_str().unwrap()).unwrap();
    fs::write(changes.join(format!("enabled-{tree}")), identity).unwrap();
    app.execute(Command::Send {
        documents: HashMap::new(),
        text: "request-write".into(),
        files: vec![],
        images: vec![],
        key: "test".into(),
    })
    .unwrap();
    for _ in 0..900 {
        std::thread::sleep(Duration::from_millis(20));
        app.poll().unwrap();
        assert!(app.runs.get(&id).is_none_or(|r| r.pending.is_none()));
        if app.runs.is_empty() {
            break;
        }
    }
    assert!(
        app.runs.is_empty() && app.failures.is_empty(),
        "{:?}",
        app.failures
    );
    assert_eq!(fs::read_to_string(repo.join("sample.txt")).unwrap(), "base");
    assert_eq!(
        fs::read_to_string(checkout.join("sample.txt")).unwrap(),
        "allowed"
    );
    let reply = app.library.chat(id).unwrap().messages.last().unwrap().id;
    let report: Value =
        serde_json::from_slice(&fs::read(changes.join(format!("{reply}.json"))).unwrap()).unwrap();
    let item = report["changes"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["path"] == "sample.txt")
        .unwrap();
    assert_eq!(item["original"], "base");
    assert_eq!(item["result"], "allowed");
    app.execute(Command::Fork { id: reply }).unwrap();
    let fork = app.library.chat(app.library.selected).unwrap();
    assert_eq!(fork.parent, Some(id));
    assert_eq!(fork.worktree.as_ref().unwrap().id, tree);
    assert_eq!(fork.workspace.as_deref(), checkout.to_str());
    app.execute(Command::Delete { id }).unwrap();
    assert!(changes.join(format!("{reply}.json")).exists());
    fs::rename(&checkout, root.join("saved")).unwrap();
    fs::create_dir(&checkout).unwrap();
    assert!(app
        .execute(Command::Send {
            documents: HashMap::new(),
            text: "request-write".into(),
            files: vec![],
            images: vec![],
            key: "test".into()
        })
        .is_err());
}

#[test]
fn import_history_preserves_identity_and_rejects_divergence() {
    let (_dir, mut app) = setup();
    let selected = app.library.selected;
    let import = |turns: &[(&str, &str)]| Command::ImportHistory {
        origin: "source".into(),
        name: "Example".into(),
        updated: 3.,
        turns: turns
            .iter()
            .map(|(q, a)| [q.to_string(), a.to_string()])
            .collect(),
    };
    app.execute(import(&[("q", "a")])).unwrap();
    let id = app.library.chats[1].id;
    let original = app.library.chat(id).unwrap().messages[1].id;
    app.execute(import(&[("q", "a"), ("next", "reply")]))
        .unwrap();
    assert_eq!(app.library.selected, selected);
    assert_eq!(app.library.chats.len(), 2);
    assert!(app.execute(import(&[("q", "changed")])).is_err());
    let chat = app.library.chat(id).unwrap();
    assert_eq!(chat.messages[1].id, original);
    assert_eq!(chat.messages.len(), 4);
    assert!(chat.project.is_none() && chat.workspace.is_none());
    assert!(matches!(chat.policy, model::ApprovalPolicy::Request));
}

#[test]
#[ignore = "Set MOWEN_PI_RUNTIME to a trusted isolated Pi runtime"]
fn real_pi_continues_imported_turns() {
    use std::{fs, time::Duration};
    let (dir, mut backend) = setup();
    attach_test_runtime(dir.path());
    backend
        .execute(Command::Configure {
            service: Service {
                catalog: None,
                endpoint: "https://mowen.invalid/v1/chat/completions".into(),
                model: "test".into(),
            },
        })
        .unwrap();
    backend
        .execute(Command::ImportHistory {
            origin: "session".into(),
            name: "Local".into(),
            updated: 0.,
            turns: vec![["previous-question".into(), "previous-answer".into()]],
        })
        .unwrap();
    let id = backend.library.chats[1].id;
    backend.execute(Command::Select { id }).unwrap();
    backend
        .execute(Command::Send {
            documents: HashMap::new(),
            text: "follow-up".into(),
            images: vec![],
            files: vec![],
            key: "test".into(),
        })
        .unwrap();
    for _ in 0..500 {
        std::thread::sleep(Duration::from_millis(20));
        backend.poll().unwrap();
        if backend.runs.is_empty() {
            break;
        }
    }
    let request = fs::read_to_string(
        dir.path()
            .join("Sessions")
            .join(id.to_string())
            .join("request.json"),
    )
    .unwrap();
    assert!(
        request.contains("previous-question")
            && request.contains("previous-answer")
            && request.contains("follow-up")
    );
    let chat = backend.library.chat(id).unwrap();
    assert_eq!(chat.messages.len(), 4);
    assert!(!chat.messages.last().unwrap().interrupted);
}

#[path = "endurance.rs"]
mod endurance;

#[test]
#[ignore = "Set MOWEN_PI_RUNTIME to the embedded Pi runtime"]
fn real_pi_public_web_approval_is_limited_to_one_turn() {
    use model::ApprovalPolicy::{Ai, Request, Risk};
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
        trusted: false,
    })
    .unwrap();
    let id = app.library.selected;
    let mut requests = 0;
    let mut turn = |app: &mut Backend, allow: bool, expected: usize| {
        app.execute(Command::Send {
            documents: HashMap::new(),
            text: "request-web-pair".into(),
            files: vec![],
            images: vec![],
            key: "test".into(),
        })
        .unwrap();
        let mut prompts = 0;
        for _ in 0..1200 {
            std::thread::sleep(Duration::from_millis(20));
            app.poll().unwrap();
            if let Some((request, _)) = app.runs.get(&id).and_then(|r| r.pending.as_ref()) {
                prompts += 1;
                assert!(request.web_turn, "{}", request.detail);
                assert!(!request.sandboxed);
                app.execute(Command::Decide {
                    id,
                    request: request.id,
                    allow,
                    choice: None,
                })
                .unwrap();
            }
            if app.runs.is_empty() {
                break;
            }
        }
        assert!(app.runs.is_empty());
        assert!(app.failures.is_empty(), "{:?}", app.failures);
        assert_eq!(prompts, expected);
        let sent = fs::read_to_string(folder.join("request.json")).unwrap();
        assert!(sent.contains("mowen_web"));
        if allow {
            requests += 2;
            let steps = &app.library.chat(id).unwrap().messages.last().unwrap().steps;
            assert_eq!(steps.len(), 2, "{sent}");
            assert!(steps.iter().all(|step| !step.failed), "{sent}");
            assert!(sent.contains("PUBLIC_FIXTURE_OK"));
        }
        let log = fs::read_to_string(folder.join("web.log")).unwrap_or_default();
        assert_eq!(log.lines().count(), requests, "{sent}");
    };
    for policy in [Ai, Risk] {
        app.execute(Command::Policy { policy }).unwrap();
        turn(&mut app, true, 0);
    }
    app.execute(Command::Policy { policy: Request }).unwrap();
    turn(&mut app, true, 1);
    turn(&mut app, false, 1);
    turn(&mut app, true, 1);
}

#[test]
fn remove_project_deletes_only_its_chats_and_owned_history_atomically() {
    use std::fs;
    let (dir, mut app) = setup();
    let other = app.library.selected;
    let folder = dir.path().join("workspace");
    fs::create_dir(&folder).unwrap();
    app.execute(Command::AddProject {
        directory: folder.clone(),
        trusted: true,
    })
    .unwrap();
    let id = app.library.projects[0].id;
    let first = app.library.selected;
    app.execute(Command::ProjectChat { id }).unwrap();
    let second = app.library.selected;
    app.library.chat(second).unwrap().parent = Some(first);
    let history = |chat: Uuid| {
        dir.path()
            .join("Agent/sessions")
            .join(chat.to_string())
            .join(format!("turn_{chat}.jsonl"))
    };
    for chat in [other, first, second] {
        let path = history(chat);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, "history").unwrap();
        app.library.chat(chat).unwrap().messages = vec![
            Message::prompt("image".into(), vec!["iVBORw0KGgo=".into()], vec![]).unwrap(),
            Message::reply("test".into()),
        ];
    }
    app.changed = None;
    app.save(&[]);
    let db = rusqlite::Connection::open(&app.file).unwrap();
    let count = |table: &str| {
        db.query_row(&format!("SELECT COUNT(*) FROM {table}"), [], |r| {
            r.get::<_, i64>(0)
        })
        .unwrap()
    };
    assert_eq!(count("images"), 3);
    db.execute_batch("CREATE TRIGGER fail_delete BEFORE DELETE ON images BEGIN SELECT RAISE(ABORT, 'test'); END;").unwrap();
    app.execute(Command::RemoveProject { id }).unwrap();
    assert!(app.storage_error.is_some());
    assert_eq!(app.library.selected, second);
    assert_eq!(app.library.projects[0].id, id);
    assert!(app.library.projects[0].identity.is_none());
    assert_eq!(
        app.library.chats.iter().map(|c| c.id).collect::<Vec<_>>(),
        [second, first, other]
    );
    assert_eq!(count("messages"), 6);
    assert!(history(first).is_file() && history(second).is_file());
    db.execute_batch("DROP TRIGGER fail_delete").unwrap();
    app.execute(Command::Save).unwrap();
    app.full_access.insert(first);
    app.failures.insert(second, "test");
    app.execute(Command::RemoveProject { id }).unwrap();
    assert!(app.storage_error.is_none());
    assert!(!app.full_access.contains(&first) && !app.failures.contains_key(&second));
    assert_eq!(count("messages"), 2);
    assert_eq!(count("images"), 1);
    assert!(!history(first).exists() && !history(second).exists());
    assert!(history(other).is_file() && folder.is_dir());
    let restored = Backend::open(dir.path().to_owned(), setup().1.library).unwrap();
    assert!(restored.library.projects.is_empty());
    assert_eq!(restored.library.selected, other);
    assert_eq!(restored.library.chats.len(), 1);
    assert_eq!(restored.library.chats[0].messages.len(), 2);
}

#[test]
fn openai_routes_are_transient_and_only_apply_to_openai_oauth() {
    let (_dir, mut backend) = setup();
    let routes = json!({"auth.openai.com":"http://localhost:1082"});
    backend
        .execute(serde_json::from_value(json!({"op":"openairoutes","routes":routes})).unwrap())
        .unwrap();
    for (provider, oauth, expected) in [
        ("openai-codex", true, true),
        ("openai", true, true),
        ("openai", false, false),
        ("google", true, false),
    ] {
        let mut body = json!({"catalog":{"provider":provider,"oauth":oauth}});
        backend.apply_openai_routes(&mut body);
        assert_eq!(body["openaiRoutes"] == routes, expected);
    }
    assert!(!serde_json::to_string(&backend.library)
        .unwrap()
        .contains("localhost:1082"));
}

#[test]
fn detach_preserves_conversations_without_workspace_access() {
    let (dir, mut app) = setup();
    let folder = dir.path().join("keep");
    std::fs::create_dir(&folder).unwrap();
    app.execute(Command::AddProject {
        directory: folder.clone(),
        trusted: true,
    })
    .unwrap();
    let id = app.library.projects[0].id;
    let first = app.library.selected;
    app.library.chat(first).unwrap().name = "保留对话".into();
    app.execute(Command::ProjectChat { id }).unwrap();
    let second = app.library.selected;
    app.execute(Command::DetachProject { id }).unwrap();
    assert!(app.library.projects.is_empty());
    assert_eq!(app.library.chat(first).unwrap().name, "保留对话");
    for key in [first, second] {
        let chat = app.library.chat(key).unwrap();
        assert!(
            chat.workspace.is_none()
                && chat.project.is_none()
                && chat.mode == model::ToolMode::Chat
        );
    }
    assert!(folder.exists());
}
