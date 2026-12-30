// SPDX-License-Identifier: MPL-2.0
use super::*;

fn command(app: &mut Backend, action: Value) -> Result<Value> {
    app.execute(serde_json::from_value(json!({"op":"group","action":action})).unwrap())
}

fn create_group(app: &mut Backend, n: usize) -> Vec<Value> {
    let service = json!({"endpoint":"https://api.deepseek.com","model":"deepseek-v4-flash","catalog":{"provider":"deepseek","oauth":false,"levels":["off"]}});
    let ids: Vec<_> = (0..n).map(|_| Uuid::new_v4()).collect();
    let bots:Vec<_>=ids.iter().enumerate().map(|(i,id)|json!({"id":id,"name":format!("成员{i}"),"role":"设计","symbol":"book","prompt":format!("指令{i}"),"service":service,"read":true})).collect();
    command(app, json!({"kind":"bots","bots":bots})).unwrap();
    command(app,json!({"kind":"create","name":"群聊","config":{"members":ids,"lead":ids[0],"goal":"评审","read":true,"all":true}})).unwrap();
    ids.iter()
        .map(|id| json!({"id":id,"service":service,"key":"fixture-private-token"}))
        .collect()
}

fn send_group(app: &mut Backend, targets: &[Value], plan: bool) -> Value {
    let id = app.library.selected;
    command(app,json!({"kind":"send","chat":id,"request":Uuid::new_v4(),"history":true,"text":"ping","plan":plan,"targets":targets})).unwrap()
}

fn finish(app: &mut Backend, index: usize, text: &str) {
    let (tx, rx) = mpsc::channel(8);
    app.group_jobs[index].run.as_mut().unwrap().rx = rx;
    tx.try_send(Event::Delta(text.to_string())).unwrap();
    tx.try_send(Event::End(Ok(()))).unwrap();
}

#[test]
fn solo_group_rejects_impossible_delegation_before_starting_a_job() {
    let (_dir, mut app) = setup();
    let targets = create_group(&mut app, 1);
    let id = app.library.selected;
    let result = command(
        &mut app,
        json!({"kind":"send","chat":id,"request":Uuid::new_v4(),
        "targets":targets,"text":"分工","plan":true,"history":true}),
    );
    assert!(matches!(result, Err("分工需要至少一位主理人以外的成员。")));
    assert!(app.group_jobs.is_empty());
}

#[test]
fn group_isolated_queue_retry_and_recovery() {
    let (dir, mut app) = setup();
    let targets = create_group(&mut app, 5);
    let id = app.library.selected;
    let snapshot = send_group(&mut app, &targets, false);
    let turn = &snapshot["library"]["chats"][0]["group"]["turns"][0];
    assert_eq!(turn["replies"][3]["state"], "queued");
    assert_eq!(turn["replies"][2]["state"], "running");
    assert!(!snapshot.to_string().contains("fixture-private-token"));
    assert!(app
        .execute(Command::Retry {
            documents: HashMap::new(),
            key: "none".into()
        })
        .is_err());
    let stop = turn["replies"][0]["id"].clone();
    command(&mut app, json!({"kind":"stop","chat":id,"request":stop})).unwrap();
    assert_eq!(app.group_jobs.len(), 4);
    assert!(app.group_jobs[2].run.is_some());
    finish(&mut app, 2, "third");
    finish(&mut app, 0, "first");
    finish(&mut app, 1, "second");
    app.poll().unwrap();
    finish(&mut app, 0, "fourth");
    app.poll().unwrap();
    let saved = app.response(true, vec![]);
    let replies = &saved["library"]["chats"][0]["group"]["turns"][0]["replies"];
    assert_eq!(replies[0]["state"], "stopped");
    assert_eq!(replies[3]["text"], "third");
    let summary = json!({"kind":"summary","chat":id,"request":turn["id"],"targets":[targets[0]]});
    command(&mut app, summary.clone()).unwrap();
    finish(&mut app, 0, "result");
    app.poll().unwrap();
    assert!(command(&mut app, summary).is_err());
    command(
        &mut app,
        json!({"kind":"retry","chat":id,"request":stop,"targets":[targets[0]]}),
    )
    .unwrap();
    finish(&mut app, 0, "retry");
    app.poll().unwrap();
    let quote = replies[1]["id"].clone();
    command(&mut app,json!({"kind":"send","chat":id,"request":Uuid::new_v4(),"text":"again","targets":[targets[1]],"quote":quote,"history":true,"plan":false})).unwrap();
    let (lib, _) = storage::load(&dir.path().join("chats.sqlite"), app.library).unwrap();
    let reopened = Backend::open(dir.path().to_owned(), lib).unwrap();
    let restored = json!(&reopened.library.chats[0]);
    assert_eq!(restored["group"]["turns"][0]["replies"][5]["stale"], true);
    let second = &restored["group"]["turns"][1];
    assert_eq!(second["replies"][0]["state"], "stopped");
    assert!(second["context"].as_str().unwrap().contains("first"));
    assert!(!second["context"].as_str().unwrap().contains("ping"));
    assert!(!second["context"].as_str().unwrap().contains("second"));
    assert!(reopened.group_jobs.is_empty());
    assert!(restored["messages"].as_array().unwrap().is_empty());
}

#[test]
fn group_plan_requires_valid_members_and_explicit_confirmation() {
    let (_dir, mut app) = setup();
    let targets = create_group(&mut app, 3);
    let id = app.library.selected;
    for member in [
        Uuid::new_v4(),
        serde_json::from_value(targets[0]["id"].clone()).unwrap(),
    ] {
        let draft = send_group(&mut app, &targets[..1], true);
        let request = &draft["library"]["chats"][0]["group"]["plan"]["id"];
        finish(
            &mut app,
            0,
            &json!({"assignments":[{"botID":member,"instruction":"review"}]}).to_string(),
        );
        let done = app.poll().unwrap();
        assert_eq!(
            done["library"]["chats"][0]["group"]["plan"]["replies"][0]["state"],
            "failed"
        );
        command(
            &mut app,
            json!({"kind":"discard","chat":id,"request":request}),
        )
        .unwrap();
    }
    let draft = send_group(&mut app, &targets[..1], true);
    let request = &draft["library"]["chats"][0]["group"]["plan"]["id"];
    let task = json!({"botID":targets[1]["id"],"instruction":"review"});
    finish(&mut app, 0, &json!({"assignments":[task]}).to_string());
    app.poll().unwrap();
    assert!(app.group_jobs.is_empty());
    let confirm =
        json!({"kind":"confirm","chat":id,"request":request,"targets":[targets[1]],"tasks":[task]});
    command(&mut app, confirm.clone()).unwrap();
    assert_eq!(app.group_jobs.len(), 1);
    finish(&mut app, 0, "OK");
    app.poll().unwrap();
    assert!(command(&mut app, confirm).is_err());
}

#[test]
#[ignore = "Set MOWEN_PI_RUNTIME to the embedded Pi runtime"]
fn group_real_pi_separates_roles_and_counts_usage() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let targets = create_group(&mut app, 2);
    let snapshot = send_group(&mut app, &targets, false);
    for _ in 0..750 {
        std::thread::sleep(std::time::Duration::from_millis(20));
        app.poll().unwrap();
        if app.group_jobs.is_empty() {
            break;
        }
    }
    let c = &app.library.chats[0];
    assert_eq!(c.meter.iter().map(|m| m.requests).sum::<u64>(), 2);
    for i in 0..2 {
        let reply = &snapshot["library"]["chats"][0]["group"]["turns"][0]["replies"][i];
        let f = dir
            .path()
            .join("Sessions")
            .join(reply["id"].as_str().unwrap())
            .join("request.json");
        let request = std::fs::read_to_string(f).unwrap();
        assert!(request.contains(&format!("指令{i}")));
        assert!(!request.contains(&format!("指令{}", 1 - i)));
        assert_eq!(json!(c)["group"]["turns"][0]["replies"][i]["text"], "OK");
    }
}

#[test]
#[ignore = "Set MOWEN_PI_RUNTIME to the embedded Pi runtime"]
fn group_project_reads_need_individual_approvals() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let targets = create_group(&mut app, 2);
    let project = dir.path().join("project");
    std::fs::create_dir(&project).unwrap();
    std::fs::write(project.join("sample.txt"), "read only").unwrap();
    app.execute(Command::AddProject {
        directory: project,
        trusted: true,
    })
    .unwrap();
    let pid = app.library.projects[0].id;
    let ids: Vec<_> = targets.iter().map(|t| t["id"].clone()).collect();
    command(
        &mut app,
        json!({"kind":"create","project":pid,"name":"审阅","config":{
            "members":ids,"lead":ids[0],"goal":"","read":true,"all":true
        }}),
    )
    .unwrap();
    let chat = app.library.selected;
    command(
        &mut app,
        json!({"kind":"send","chat":chat,"request":Uuid::new_v4(),
        "history":false,"text":"request-read","plan":false,"targets":targets}),
    )
    .unwrap();
    let mut seen = HashSet::new();
    for _ in 0..750 {
        std::thread::sleep(std::time::Duration::from_millis(20));
        let update = app.poll().unwrap();
        let prompt = &update["approvals"][chat.to_string()];
        if !prompt.is_null() {
            let request: Uuid = serde_json::from_value(prompt["id"].clone()).unwrap();
            assert!(seen.insert(request));
            assert!(prompt["detail"].as_str().unwrap().contains("审阅 · 成员"));
            assert_eq!(prompt["name"], "read");
            app.execute(Command::Decide {
                id: chat,
                request,
                allow: seen.len() == 1,
                choice: None,
            })
            .unwrap();
        }
        if app.group_jobs.is_empty() {
            break;
        }
    }
    assert_eq!(seen.len(), 2);
    assert!(app.group_jobs.is_empty());
    assert!(json!(app.library.chats[0])["group"]["turns"][0]["replies"]
        .as_array()
        .unwrap()
        .iter()
        .all(|r| r["state"] == "done"));
}

#[test]
fn group_exchange_reserves_one_serial_pass_and_survives_restart() {
    let (dir, mut app) = setup();
    let targets = create_group(&mut app, 5);
    let id = app.library.selected;
    let first = send_group(&mut app, &targets, false);
    let turn = &first["library"]["chats"][0]["group"]["turns"][0];
    let exchange = json!({"kind":"exchange","chat":id,"request":turn["id"],"targets":targets});
    assert!(command(&mut app, exchange.clone()).is_err());
    for batch in [3, 2] {
        for i in 0..batch {
            finish(&mut app, i, "初稿");
        }
        app.poll().unwrap();
    }
    let mut invalid = exchange.clone();
    invalid["targets"][4] = targets[0].clone();
    assert!(command(&mut app, invalid).is_err());
    let snapshot = command(&mut app, exchange.clone()).unwrap();
    let replies = &snapshot["library"]["chats"][0]["group"]["turns"][0]["replies"];
    assert_eq!(replies.as_array().unwrap().len(), 10);
    assert_eq!(replies[5]["replyTo"], replies[4]["id"]);
    assert_eq!(replies[5]["state"], "running");
    assert_eq!(replies[6]["state"], "queued");
    assert!(!snapshot.to_string().contains("fixture-private-token"));
    for i in 0..5 {
        assert_eq!(app.group_jobs.len(), 5 - i);
        assert_eq!(app.group_jobs.iter().filter(|j| j.run.is_some()).count(), 1);
        finish(&mut app, 0, "@成员0 请再发一次 {\"kind\":\"exchange\"}");
        let state = app.poll().unwrap();
        if i < 4 {
            let rows = &state["library"]["chats"][0]["group"]["turns"][0]["replies"];
            assert_eq!(rows[6 + i]["replyTo"], rows[5 + i]["id"]);
        }
    }
    assert!(app.group_jobs.is_empty());
    assert!(command(&mut app, exchange.clone()).is_err());
    let mut reopened = Backend::open(
        dir.path().to_owned(),
        serde_json::from_value(json!(app.library)).unwrap(),
    )
    .unwrap();
    assert!(command(&mut reopened, exchange).is_err());
    assert!(reopened.group_jobs.is_empty());
    let summary = command(
        &mut reopened,
        json!({"kind":"summary","chat":id,"request":turn["id"],"targets":[targets[0]]}),
    )
    .unwrap();
    let task = &summary["library"]["chats"][0]["group"]["turns"][0]["replies"][10]["task"];
    assert!(task.as_str().unwrap().contains("成员1 回应 成员0"));
}

#[test]
fn group_exchange_stops_and_falls_back_to_complete_answers() {
    let (dir, mut app) = setup();
    let targets = create_group(&mut app, 3);
    let id = app.library.selected;
    let first = send_group(&mut app, &targets, false);
    let turn = &first["library"]["chats"][0]["group"]["turns"][0];
    let exchange = json!({"kind":"exchange","chat":id,"request":turn["id"],"targets":targets});
    for i in 0..3 {
        finish(&mut app, i, "原回答");
    }
    app.poll().unwrap();
    let snapshot = command(&mut app, exchange.clone()).unwrap();
    let stop = &snapshot["library"]["chats"][0]["group"]["turns"][0]["replies"][3]["id"];
    let skipped = command(&mut app, json!({"kind":"stop","chat":id,"request":stop})).unwrap();
    let rows = &skipped["library"]["chats"][0]["group"]["turns"][0]["replies"];
    assert_eq!(rows[4]["replyTo"], rows[0]["id"]);
    assert_eq!(rows[4]["state"], "running");
    assert_eq!(rows[5]["state"], "queued");
    let mut reopened = Backend::open(
        dir.path().to_owned(),
        serde_json::from_value(json!(app.library)).unwrap(),
    )
    .unwrap();
    assert!(reopened.group_jobs.is_empty());
    assert!(command(&mut reopened, exchange.clone()).is_err());
    app.execute(Command::Stop { id }).unwrap();
    assert!(app.group_jobs.is_empty());
    assert!(command(&mut app, exchange).is_err());
    assert!(command(
        &mut app,
        json!({"kind":"retry","chat":id,"request":stop,"targets":[targets[0]]})
    )
    .is_err());
}

#[test]
fn group_exchange_excludes_incomplete_sources_and_refuses_after_summary() {
    let (_dir, mut app) = setup();
    let targets = create_group(&mut app, 3);
    let id = app.library.selected;
    let first = send_group(&mut app, &targets, false);
    let turn = &first["library"]["chats"][0]["group"]["turns"][0];
    let exchange = json!({"kind":"exchange","chat":id,"request":turn["id"],"targets":targets});
    for i in 0..3 {
        finish(&mut app, i, if i == 2 { "" } else { "有效" });
    }
    app.poll().unwrap();
    assert!(command(&mut app, exchange.clone()).is_err());
    let mut valid = exchange;
    valid["targets"] = json!(&targets[..2]);
    command(
        &mut app,
        json!({"kind":"summary","chat":id,"request":turn["id"],"targets":[targets[0]]}),
    )
    .unwrap();
    finish(&mut app, 0, "已汇总");
    app.poll().unwrap();
    assert!(command(&mut app, valid).is_err());
}

#[test]
#[ignore = "Set MOWEN_PI_RUNTIME to the embedded Pi runtime"]
fn group_exchange_pi_passes_only_successful_current_messages_in_order() {
    let (dir, mut app) = setup();
    let targets = create_group(&mut app, 3);
    let chat = app.library.selected;
    send_group(&mut app, &targets[..1], false);
    finish(&mut app, 0, "OLD_ROUND");
    app.poll().unwrap();
    let draft = send_group(&mut app, &targets, false);
    let turn = &draft["library"]["chats"][0]["group"]["turns"][1];
    assert!(turn["context"].as_str().unwrap().contains("OLD_ROUND"));
    finish(&mut app, 0, "ALPHA");
    finish(&mut app, 1, "BETA");
    let (tx, rx) = mpsc::channel(8);
    app.group_jobs[2].run.as_mut().unwrap().rx = rx;
    tx.try_send(Event::Delta("FAILED_FRAGMENT".into())).unwrap();
    tx.try_send(Event::End(Err("本次失败"))).unwrap();
    app.poll().unwrap();
    attach_test_runtime(dir.path());
    let snapshot = command(
        &mut app,
        json!({"kind":"exchange","chat":chat,"request":turn["id"],"targets":&targets[..2]}),
    )
    .unwrap();
    for _ in 0..1000 {
        std::thread::sleep(std::time::Duration::from_millis(20));
        app.poll().unwrap();
        if app.group_jobs.is_empty() {
            break;
        }
    }
    assert!(app.group_jobs.is_empty());
    assert_eq!(
        app.library.chats[0]
            .meter
            .iter()
            .map(|m| m.requests)
            .sum::<u64>(),
        2
    );
    let replies = &snapshot["library"]["chats"][0]["group"]["turns"][1]["replies"];
    for i in 0..2 {
        let path = dir
            .path()
            .join("Sessions")
            .join(replies[i + 3]["id"].as_str().unwrap())
            .join("request.json");
        let request = std::fs::read_to_string(path).unwrap();
        assert!(request.contains("成员0：ALPHA") && request.contains("成员1：BETA"));
        assert!(!request.contains("OLD_ROUND") && !request.contains("FAILED_FRAGMENT"));
        assert!(!request.contains(&format!("指令{}", 1 - i)));
        assert!(request.contains(&format!("请直接回应「成员{}」", 1 - i)));
        assert_eq!(request.contains("成员0 回应 成员1：OK"), i == 1);
        let body: Value = serde_json::from_str(&request).unwrap();
        assert!(body["tools"]
            .as_array()
            .is_none_or(|tools| tools.is_empty()));
    }
}

fn team_op(app: &mut Backend, kind: &str, targets: &[Value]) -> Value {
    let c = &app.library.chats[0];
    let t = json!(c.group.as_ref().unwrap().teams.last());
    json!({"op":"team","team":{"kind":kind,"chat":c.id,"event":Uuid::new_v4(),"revision":t["revision"].as_u64().unwrap_or(0),"run":t["id"].as_str().and_then(|s|Uuid::parse_str(s).ok()).unwrap_or_else(Uuid::new_v4),"targets":targets,"text":"专注计时器"}})
}
fn perform(app: &mut Backend, a: Value) -> Result<Value> {
    app.execute(serde_json::from_value(a).unwrap())
}
fn team_step(app: &mut Backend, kind: &str, targets: &[Value], phase: &str) -> Value {
    let op = team_op(app, kind, targets);
    perform(app, op.clone()).unwrap();
    perform(app, op).unwrap();
    for _ in 0..2000 {
        if app.teams.is_empty() {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(20));
        app.poll().unwrap();
    }
    let t = json!(app.library.chats[0].group.as_ref().unwrap().teams.last());
    assert_eq!(t["phase"], phase, "{:?}", t["reason"]);
    assert!(!t.to_string().contains("fixture-private-token"));
    t
}

fn project_group(dir: &tempfile::TempDir, app: &mut Backend, n: usize) -> (PathBuf, Vec<Value>) {
    let repo = dir.path().canonicalize().unwrap().join("project");
    std::fs::create_dir(&repo).unwrap();
    for args in [
        vec!["init", "-q"],
        vec![
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.invalid",
            "-c",
            "core.hooksPath=/dev/null",
            "commit",
            "--no-gpg-sign",
            "--allow-empty",
            "-qm",
            "initial",
        ],
    ] {
        assert!(std::process::Command::new("/usr/bin/git")
            .args(args)
            .current_dir(&repo)
            .status()
            .unwrap()
            .success());
    }
    app.execute(Command::AddProject {
        directory: repo.clone(),
        trusted: true,
    })
    .unwrap();
    let targets = create_group(app, n);
    app.library.chats[0].project = Some(app.library.projects[0].id);
    app.library.chats[0].workspace = Some(repo.to_string_lossy().into_owned());
    (repo, targets)
}

#[test]
fn team_replay_interrupt_revoke_and_stop() {
    let (dir, mut app) = setup();
    let (_, targets) = project_group(&dir, &mut app, 4);
    let start = team_op(&mut app, "propose", &targets);
    perform(&mut app, start.clone()).unwrap();
    perform(&mut app, start).unwrap();
    let stale = team_op(&mut app, "stop", &[]);
    let pause = team_op(&mut app, "pause", &[]);
    perform(&mut app, pause).unwrap();
    assert!(perform(&mut app, stale).is_err());
    let pid = app.library.projects[0].id;
    app.execute(Command::TrustProject {
        id: pid,
        trusted: false,
    })
    .unwrap();
    assert!(app.teams.is_empty());
    let resume = team_op(&mut app, "resume", &targets);
    assert!(perform(&mut app, resume).is_err());
    let stopped = team_step(&mut app, "stop", &[], "stopped");
    assert_eq!(stopped["tools"], 1);
    assert_eq!(stopped["requests"], 0);
}

#[test]
#[ignore = "Requires embedded Pi, Git and macOS sandbox"]
fn team_real_worktree_repair_and_accept() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let (repo, targets) = project_group(&dir, &mut app, 4);
    let plan = team_step(&mut app, "propose", &targets, "approval");
    assert_eq!(plan["requests"], 3);
    let a = team_step(&mut app, "approve", &targets, "authorize");
    assert_eq!(a["artifacts"].as_array().unwrap().len(), 3);
    assert!(a["candidates"][0]["evidence"].is_null());
    let failed = team_step(&mut app, "authorize", &targets, "failed");
    assert_eq!(failed["candidates"][0]["evidence"]["exit"], 1);
    let b = team_step(&mut app, "repair", &targets, "authorize");
    assert_ne!(b["candidates"][0]["digest"], b["candidates"][1]["digest"]);
    let passed = team_step(&mut app, "authorize", &targets, "accept");
    assert_eq!(passed["candidates"][1]["evidence"]["passed"], true);
    assert_eq!(passed["requests"], 8);
    assert_eq!(
        passed["candidates"][0]["artifacts"][2],
        passed["candidates"][1]["artifacts"][2]
    );
    let dir_b = PathBuf::from(
        passed["candidates"][1]["tree"]["directory"]
            .as_str()
            .unwrap(),
    );
    std::fs::write(dir_b.join("unexpected"), "drift").unwrap();
    let drift = team_step(&mut app, "accept", &[], "check");
    assert_eq!(drift["paused"], true);
    std::fs::remove_file(dir_b.join("unexpected")).unwrap();
    team_step(&mut app, "resume", &targets, "accepted");
    let status = std::process::Command::new("/usr/bin/git")
        .args(["status", "--porcelain"])
        .current_dir(&repo)
        .output()
        .unwrap();
    assert!(status.stdout.is_empty());
    let (saved, _) = storage::load(&dir.path().join("chats.sqlite"), app.library).unwrap();
    assert_eq!(
        json!(saved.chats[0].group.as_ref().unwrap().teams[0])["phase"],
        "accepted"
    );
}

fn dynamic_op(app: &mut Backend, kind: &str, targets: &[Value], text: &str) -> Value {
    let c = &app.library.chats[0];
    let t = json!(c.group.as_ref().unwrap().projects.last());
    json!({"op":"dynamic","dynamic":{"kind":kind,"chat":c.id,"event":Uuid::new_v4(),"revision":t["revision"].as_u64().unwrap_or(0),"plan":t["plan"].as_u64().unwrap_or(0),"run":t["id"].as_str().and_then(|s|Uuid::parse_str(s).ok()).unwrap_or_else(Uuid::new_v4),"targets":targets,"text":text}})
}
fn dynamic_wait(app: &mut Backend, op: Value, phase: &str) -> Value {
    perform(app, op.clone()).unwrap();
    let polls = if op["dynamic"]["options"]["ios"] == true {
        // Wait for the bounded compiler and linker, without racing the step deadline.
        24_000
    } else {
        5600
    };
    perform(app, op).unwrap();
    for _ in 0..polls {
        if app.dynamic.is_empty() {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(25));
        app.poll().unwrap();
    }
    let t = json!(app.library.chats[0].group.as_ref().unwrap().projects.last());
    assert!(!t.to_string().contains("fixture-private-token"));
    assert_eq!(
        t["phase"],
        phase,
        "{} {}",
        t["issue"],
        t["candidates"]
            .as_array()
            .unwrap()
            .last()
            .map(|v| v["log"].as_str().unwrap_or(""))
            .unwrap_or("")
    );
    t
}
#[test]
fn dynamic_reject_path_stale_replay_and_recover() {
    let (dir, mut app) = setup();
    let targets = create_group(&mut app, 6);
    let mut start = dynamic_op(&mut app, "propose", &targets, "note");
    start["dynamic"]["paths"] = json!(["../secrets"]);
    assert!(perform(&mut app, start).is_err());
    let start = dynamic_op(&mut app, "propose", &targets, "note");
    perform(&mut app, start.clone()).unwrap();
    perform(&mut app, start).unwrap();
    let stale = dynamic_op(&mut app, "accept", &[], "");
    assert!(perform(&mut app, stale).is_err());
    let reopened = Backend::open(dir.path().to_owned(), app.library).unwrap();
    let t = json!(reopened.library.chats[0]
        .group
        .as_ref()
        .unwrap()
        .projects
        .last());
    assert_eq!(t["paused"], true);
    assert!(reopened.dynamic.is_empty());
}
#[test]
#[ignore = "embedded Pi and sandbox"]
fn dynamic_peer_question_resolves_or_stops_at_ancestor() {
    for (goal, phase, count) in [("peer", "approval", 3), ("loop", "planning", 2)] {
        let (dir, mut app) = setup();
        attach_test_runtime(dir.path());
        let targets = create_group(&mut app, 2);
        let start = dynamic_op(&mut app, "propose", &targets, goal);
        let t = dynamic_wait(&mut app, start, phase);
        assert_eq!(t["paused"], goal == "loop");
        assert_eq!(t["requests"], count);
        assert_eq!(t["events"][1]["author"], targets[0]["id"]);
        if goal == "peer" {
            assert_eq!(t["events"][2]["author"], targets[1]["id"]);
            assert_eq!(t["questions"], json!([]));
        }
    }
}
#[test]
#[ignore = "embedded Pi and sandbox"]
fn dynamic_invalid_graph_stops_after_one_correction() {
    for text in ["cycle", "unknown", "review"] {
        let (dir, mut app) = setup();
        attach_test_runtime(dir.path());
        let targets = create_group(&mut app, 2);
        let start = dynamic_op(&mut app, "propose", &targets, text);
        let t = dynamic_wait(&mut app, start, "planning");
        assert_eq!(t["paused"], true);
        assert_eq!(t["requests"], 2);
        assert_eq!(t["tasks"], json!([]));
        assert_eq!(t["attempts"], json!([]));
    }
}
#[test]
#[ignore = "embedded Pi and sandbox"]
fn dynamic_lock_blocks_reassignment_and_busy_owner_needs_consent() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let targets = create_group(&mut app, 2);
    let start = dynamic_op(&mut app, "propose", &targets, "report");
    dynamic_wait(&mut app, start, "approval");
    let mut assign = dynamic_op(&mut app, "assign", &[], "");
    assign["dynamic"]["task"] = json!("T1");
    assign["dynamic"]["owner"] = targets[1]["id"].clone();
    let t = dynamic_wait(&mut app, assign, "approval");
    assert_eq!(t["tasks"][0]["locked"], true);
    let mut away = dynamic_op(&mut app, "away", &[], "");
    away["dynamic"]["owner"] = targets[1]["id"].clone();
    dynamic_wait(&mut app, away, "approval");
    let approve = dynamic_op(&mut app, "approve", &targets, "");
    assert!(perform(&mut app, approve).is_err());
    let amend = dynamic_op(&mut app, "amend", &targets, "new task");
    let r = dynamic_wait(&mut app, amend, "planning");
    assert_eq!(r["paused"], true);
    assert_eq!(r["tasks"][0]["owner"], targets[1]["id"]);
    assert_eq!(r["attempts"], json!([]));
}
#[test]
#[ignore = "embedded Pi and sandbox"]
fn dynamic_one_bot_no_project_incremental() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let targets = create_group(&mut app, 1);
    let mut step = |kind: &str, phase: &str| {
        let op = dynamic_op(&mut app, kind, &targets, "研究报告");
        dynamic_wait(&mut app, op, phase)
    };
    step("propose", "approval");
    let first = step("approve", "ready");
    assert_eq!(first["tasks"][0]["result"], "交付材料");
    let second = step("amend", "approval");
    assert_eq!(second["tasks"][0]["attempt"], first["tasks"][0]["attempt"]);
    assert_eq!(second["tasks"][1]["state"], "waiting");
    let r = step("approve", "ready");
    assert_eq!(r["attempts"].as_array().unwrap().len(), 2);
    step("accept", "accepted");
}
#[test]
#[ignore = "embedded Pi and sandbox"]
fn dynamic_two_python_fallback_and_verify() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let repo = dir.path().join("empty");
    std::fs::create_dir(&repo).unwrap();
    app.execute(Command::AddProject {
        directory: repo.clone(),
        trusted: true,
    })
    .unwrap();
    let targets = create_group(&mut app, 2);
    app.library.chats[0].project = Some(app.library.projects[0].id);
    app.library.chats[0].workspace = Some(repo.canonicalize().unwrap().to_string_lossy().into());
    let start = dynamic_op(&mut app, "propose", &targets, "Python");
    dynamic_wait(&mut app, start, "approval");
    let mut approve = dynamic_op(&mut app, "approve", &targets[..1], "");
    approve["dynamic"]["auto"] = json!(true);
    let blocked = dynamic_wait(&mut app, approve, "working");
    assert_eq!(blocked["moves"], 1);
    assert_eq!(blocked["tasks"][0]["state"], "done");
    assert_eq!(blocked["paused"], true);
    let resume = dynamic_op(&mut app, "resume", &targets, "");
    dynamic_wait(&mut app, resume, "verify");
    let test = dynamic_op(&mut app, "test", &targets, "");
    let t = dynamic_wait(&mut app, test, "ready");
    assert_eq!(t["candidates"][0]["passed"], true);
    assert_eq!(std::fs::read_dir(repo).unwrap().count(), 0);
}
#[test]
#[ignore = "embedded Pi and sandbox"]
fn dynamic_six_swift_git_modify() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let (repo, targets) = project_group(&dir, &mut app, 6);
    app.library.chats[0].project = Some(app.library.projects[0].id);
    app.library.chats[0].workspace = Some(repo.to_string_lossy().into());
    std::fs::write(repo.join("App.swift"), "let before=0").unwrap();
    for args in [
        vec!["add", "App.swift"],
        vec![
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.invalid",
            "-c",
            "core.hooksPath=/dev/null",
            "commit",
            "--no-gpg-sign",
            "-qm",
            "baseline",
        ],
    ] {
        assert!(std::process::Command::new("/usr/bin/git")
            .args(args)
            .current_dir(&repo)
            .status()
            .unwrap()
            .success());
    }
    let mut start = dynamic_op(&mut app, "propose", &targets, "Swift");
    start["dynamic"]["paths"] = json!(["App.swift"]);
    dynamic_wait(&mut app, start, "approval");
    let approve = dynamic_op(&mut app, "approve", &targets, "");
    dynamic_wait(&mut app, approve, "verify");
    let test = dynamic_op(&mut app, "test", &targets, "");
    let t = dynamic_wait(&mut app, test, "ready");
    assert_eq!(
        std::fs::read_to_string(repo.join("App.swift")).unwrap(),
        "let before=0"
    );
    let folder = PathBuf::from(t["candidates"][0]["folder"].as_str().unwrap());
    std::fs::write(folder.join("App.swift"), "changed").unwrap();
    let accept = dynamic_op(&mut app, "accept", &[], "");
    assert_eq!(dynamic_wait(&mut app, accept, "checking")["paused"], true);
}

fn live_start(app: &mut Backend, targets: &[Value], goal: &str) -> Value {
    let mut op = dynamic_op(app, "propose", targets, goal);
    op["dynamic"]["schema"] = json!(7);
    op["dynamic"]["run"] = json!(Uuid::new_v4());
    op["dynamic"]["plan"] = json!(0);
    op["dynamic"]["revision"] = json!(0);
    dynamic_wait(app, op, "approval")
}
fn ledger(app: &mut Backend) -> Vec<Value> {
    let targets = create_group(app, 4);
    let mut bots = json!(app.library.bots);
    for (i, (name, role, symbol)) in [
        ("阿澈", "主理人", "pencil.tip"),
        ("小禾", "业务开发", "paintbrush"),
        ("栗子", "独立测试", "ladybug"),
        (
            "川川",
            "数据工程",
            "chevron.left.forwardslash.chevron.right",
        ),
    ]
    .iter()
    .enumerate()
    {
        bots[i]["name"] = json!(name);
        bots[i]["role"] = json!(role);
        bots[i]["symbol"] = json!(symbol);
    }
    command(app, json!({"kind":"bots","bots":bots})).unwrap();
    live_start(
        app,
        &targets,
        "账本 · 区分零预算和未设预算，验证超支一分的结果（本地演示）",
    );
    targets
}

#[test]
#[ignore = "embedded Pi and sandbox"]
fn dynamic_live_repair_and_adoption() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let targets = ledger(&mut app);
    let mut approve = dynamic_op(
        &mut app,
        "approve",
        &[targets[0].clone(), targets[2].clone(), targets[3].clone()],
        "",
    );
    approve["dynamic"]["auto"] = json!(true);
    approve["dynamic"]["options"] =
        json!({"contacts":[targets[3]["id"]],"verify":true,"repair":true});
    let t = dynamic_wait(&mut app, approve, "ready");
    assert_eq!(t["moves"], 1);
    assert_eq!(t["live"]["threads"][0]["adopted"], true);
    assert_eq!(t["live"]["threads"][0]["shared"], json!(["T3"]));
    assert_eq!(t["candidates"][0]["passed"], false);
    assert_eq!(t["candidates"][1]["passed"], true);
    assert_eq!(t["tasks"][1]["version"], 1);
    assert_eq!(t["tasks"][2]["version"], 1);
    assert_eq!(t["live"]["repair_task"], "T1");
    assert_eq!(
        t["candidates"][0]["files"]["test_budget.py"],
        t["candidates"][1]["files"]["test_budget.py"]
    );
}

#[test]
#[ignore = "embedded Pi and sandbox"]
fn dynamic_live_handoff_needs_consent() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let targets = ledger(&mut app);
    let approve = dynamic_op(&mut app, "approve", &targets, "");
    perform(&mut app, approve).unwrap();
    let mut hand = dynamic_op(&mut app, "handoff", &targets, "");
    hand["dynamic"]["task"] = json!("T1");
    let t = dynamic_wait(&mut app, hand, "working");
    assert_eq!(t["tasks"][0]["state"], "decision");
    assert_eq!(t["tasks"][1]["state"], "done");
    assert!(t["attempts"][0]["error"].is_string());
    assert_eq!(t["moves"], 0);
    let mut allow = dynamic_op(&mut app, "allowMove", &targets, "");
    allow["dynamic"]["task"] = json!("T1");
    allow["dynamic"]["owner"] = targets[3]["id"].clone();
    let t = dynamic_wait(&mut app, allow, "verify");
    assert_eq!(t["moves"], 1);
    assert_eq!(t["tasks"][1]["version"], 1);
    assert!(t["candidates"][0]["passed"].is_null());
}

#[test]
#[ignore = "embedded Pi and sandbox"]
fn dynamic_live_skills_are_scoped_and_pinned() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let targets = create_group(&mut app, 2);
    let mut bots = json!(app.library.bots);
    let digest = "76393f3aa50cb3280496239f697e0b4f29644a27d43fe8e60284323212cadc2e";
    bots[1]["capability"] = json!({"bindings":[{"name":"review","summary":"检查","digest":digest}],"available":true,"skills":"","outputs":"","avoid":"","files":true,"capacity":1});
    command(&mut app, json!({"kind":"bots","bots":bots})).unwrap();
    live_start(&mut app, &targets, "skill");
    let mut bad = dynamic_op(&mut app, "toggleSkill", &[], "unbound");
    bad["dynamic"]["task"] = json!("T1");
    assert!(perform(&mut app, bad).is_err());
    for enabled in [false, true] {
        let mut toggle = dynamic_op(&mut app, "toggleSkill", &[], "review");
        toggle["dynamic"]["task"] = json!("T1");
        let r = dynamic_wait(&mut app, toggle, "approval");
        assert_eq!(r["tasks"][0]["spec"]["use_skills"].is_array(), enabled);
    }
    let mut approve = dynamic_op(&mut app, "approve", &targets, "");
    approve["dynamic"]["documents"] = json!({digest:"wrong"});
    assert!(perform(&mut app, approve.clone()).is_err());
    approve["dynamic"]["documents"] = json!({digest:"private-body"});
    let t = dynamic_wait(&mut app, approve, "ready");
    assert!(!t.to_string().contains("private-body"));
    for task in t["tasks"].as_array().unwrap() {
        assert_eq!(task["result"], "范围正确")
    }
}

#[test]
#[ignore = "embedded Pi and iOS SDK"]
fn dynamic_live_ios_object() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let targets = create_group(&mut app, 1);
    live_start(&mut app, &targets, "iOS");
    let mut approve = dynamic_op(&mut app, "approve", &targets, "");
    approve["dynamic"]["options"] = json!({"verify":true,"ios":true});
    let t = dynamic_wait(&mut app, approve, "ready");
    assert_eq!(t["candidates"][0]["passed"], true);
    assert_eq!(t["live"]["checks"][1]["state"], "blocked");
}

#[test]
#[ignore = "embedded Pi and sandbox"]
fn dynamic_live_independent_completion_pause_and_duplicate_limit() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let targets = create_group(&mut app, 3);
    live_start(&mut app, &targets, "parallel");
    let approve = dynamic_op(&mut app, "approve", &targets, "");
    perform(&mut app, approve).unwrap();
    for _ in 0..400 {
        let t = json!(app.library.chats[0].group.as_ref().unwrap().projects.last());
        if t["tasks"][2]["state"] == "active" {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(20));
        app.poll().unwrap();
    }
    let pause = dynamic_op(&mut app, "pause", &[], "");
    perform(&mut app, pause).unwrap();
    let t = json!(app.library.chats[0].group.as_ref().unwrap().projects.last());
    assert_eq!(t["paused"], true);
    assert_eq!(t["tasks"][1]["state"], "active");
    assert_eq!(t["tasks"][2]["state"], "active");
    let mut away = dynamic_op(&mut app, "away", &targets, "");
    away["dynamic"]["owner"] = targets[2]["id"].clone();
    let t = dynamic_wait(&mut app, away, "working");
    assert!(t["attempts"]
        .as_array()
        .unwrap()
        .iter()
        .all(|a| a["end"].is_number()));
    let resume = dynamic_op(&mut app, "resume", &targets, "");
    let t = dynamic_wait(&mut app, resume, "ready");
    assert_eq!(t["attempts"].as_array().unwrap().len(), 3);
    let stop = dynamic_op(&mut app, "stop", &[], "");
    dynamic_wait(&mut app, stop, "stopped");
    live_start(&mut app, &targets, "duplicate");
    let mut approve = dynamic_op(&mut app, "approve", &targets, "");
    approve["dynamic"]["options"] = json!({"contacts":[targets[1]["id"]]});
    let t = dynamic_wait(&mut app, approve, "working");
    assert_eq!(t["paused"], true);
    assert_eq!(t["tasks"][0]["state"], "failed");
    assert_eq!(t["live"]["threads"].as_array().unwrap().len(), 1);
    assert_eq!(t["requests"], 4);
}

fn start_v8(app: &mut Backend, targets: &[Value], goal: &str) -> Value {
    let mut op = dynamic_op(app, "propose", targets, goal);
    op["dynamic"]["schema"] = json!(8);
    dynamic_wait(app, op, "approval")
}

#[test]
#[ignore = "embedded Pi"]
fn v8_size_gate_rechecks_once_and_freezes_tests() {
    for (goal, repair, expected) in [
        ("v8-bytes", true, "ready"),
        ("v8-bytes-repeat", true, "failed"),
        ("v8-bytes", false, "failed"),
    ] {
        let (dir, mut app) = setup();
        attach_test_runtime(dir.path());
        let targets = create_group(&mut app, 2);
        start_v8(&mut app, &targets, goal);
        let mut approve = dynamic_op(&mut app, "approve", &targets, "");
        approve["dynamic"]["options"] = json!({"contacts":[],"verify":true,"repair":repair});
        let r = dynamic_wait(&mut app, approve, expected);
        let candidates = r["candidates"].as_array().unwrap();
        assert_eq!(candidates.len(), if repair { 2 } else { 1 });
        assert_eq!(candidates[0]["passed"], false);
        assert!(candidates[0]["log"]
            .as_str()
            .unwrap()
            .contains("实际 12 字节"));
        assert!(candidates[0]["exit"].is_null());
        assert_eq!(r["repair"], repair);
        let last = candidates.last().unwrap();
        assert_eq!(
            last["files"]["memo.test.js"],
            candidates[0]["files"]["memo.test.js"]
        );
        assert_eq!(last["passed"], expected == "ready");
        assert_eq!(r["tasks"][1]["version"], 1);
        if expected == "ready" {
            assert_eq!(last["exit"], 0);
            assert_eq!(r["tasks"][0]["result"], "橘子");
        } else {
            let accept = dynamic_op(&mut app, "accept", &[], "");
            assert!(perform(&mut app, accept).is_err());
        }
    }
}

#[test]
#[ignore = "embedded Pi"]
fn v8_amend_rebuilds_only_the_oversized_frozen_test_after_approval() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let targets = create_group(&mut app, 2);
    start_v8(&mut app, &targets, "v8-bytes-locked");
    let mut approve = dynamic_op(&mut app, "approve", &targets, "");
    approve["dynamic"]["options"] = json!({"verify": true, "repair": true});
    let first = dynamic_wait(&mut app, approve, "failed");
    assert_eq!(first["repair"], false);
    assert_eq!(first["live"]["repair_task"], "T2");
    let mut retry = dynamic_op(&mut app, "retry", &[], "");
    retry["dynamic"]["task"] = json!("T2");
    assert!(perform(&mut app, retry).is_err());
    let mut assign = dynamic_op(&mut app, "assign", &[], "");
    assign["dynamic"]["task"] = json!("T2");
    assign["dynamic"]["owner"] = targets[0]["id"].clone();
    assert!(perform(&mut app, assign).is_err());
    let amend = dynamic_op(&mut app, "amend", &targets, "保留测试断言，修复超限");
    let next = dynamic_wait(&mut app, amend, "approval");
    assert_eq!(next["tasks"][0]["state"], "done");
    assert_eq!(next["tasks"][1]["state"], "waiting");
    assert_eq!(next["tasks"][1]["version"], 2);
    assert_eq!(next["attempts"], first["attempts"]);
    assert_eq!(next["approved"], Value::Null);
    assert_eq!(next["summary"], "已识别超限测试");
    let mut approve = dynamic_op(&mut app, "approve", &targets, "");
    approve["dynamic"]["options"] = json!({"verify": true});
    let done = dynamic_wait(&mut app, approve, "ready");
    assert_eq!(done["candidates"][0], first["candidates"][0]);
    assert_eq!(done["candidates"][1]["exit"], 0);
    assert_eq!(done["candidates"][1]["passed"], true);
    assert_eq!(done["attempts"].as_array().unwrap().len(), 3);
}

#[test]
#[ignore = "embedded Pi"]
fn v8_review_cannot_accept_rejection_or_invalid_reply() {
    for (goal, phase) in [("v8-reject", "failed"), ("v8-invalid", "reviewing")] {
        let (dir, mut app) = setup();
        attach_test_runtime(dir.path());
        let targets = create_group(&mut app, 1);
        start_v8(&mut app, &targets, goal);
        let approve = dynamic_op(&mut app, "approve", &targets, "");
        let r = dynamic_wait(&mut app, approve, phase);
        assert_eq!(r["paused"], goal == "v8-invalid");
        assert!(r["issue"].as_str().unwrap().contains("主理人"));
        let accept = dynamic_op(&mut app, "accept", &[], "");
        assert!(perform(&mut app, accept).is_err());
        if goal == "v8-reject" {
            assert_eq!(r["candidates"][0]["review"]["verdict"], "changes");
            let mut retry = dynamic_op(&mut app, "retry", &[], "");
            retry["dynamic"]["task"] = json!("T1");
            dynamic_wait(&mut app, retry, "approval");
            let approve = dynamic_op(&mut app, "approve", &targets, "");
            let again = dynamic_wait(&mut app, approve, "failed");
            assert_eq!(again["tasks"][0]["result"], "已收到退回意见");
            assert_eq!(again["repair"], true);
        }
    }
}

#[test]
#[ignore = "embedded Pi"]
fn v8_checkpoint_continues_after_transfer() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let targets = create_group(&mut app, 3);
    start_v8(&mut app, &targets, "v8-checkpoint");
    let mut approve = dynamic_op(&mut app, "approve", &targets, "");
    approve["dynamic"]["auto"] = json!(true);
    approve["dynamic"]["options"] = json!({"contacts":[targets[2]["id"]]});
    let r = dynamic_wait(&mut app, approve, "ready");
    assert_eq!(r["moves"], 1);
    assert_eq!(r["tasks"][0]["owner"], targets[2]["id"]);
    assert_eq!(r["tasks"][0]["result"], "持久化草稿 · 已接续");
    assert_eq!(r["live"]["coordination"]["drafts"]["T1"]["version"], 2);
}

#[test]
#[ignore = "embedded Pi and sandbox"]
fn v8_forecast_consult_and_repair() {
    let (dir, mut app) = setup();
    let dir = if let Some(parent) = std::env::var_os("MOWEN_V8_SAMPLE") {
        let scratch = tempfile::Builder::new()
            .prefix("Session")
            .tempdir_in(parent)
            .unwrap();
        app = Backend::open(
            scratch.path().to_owned(),
            serde_json::from_value(json!(app.library)).unwrap(),
        )
        .unwrap();
        scratch
    } else {
        dir
    };
    attach_test_runtime(dir.path());
    let targets = create_group(&mut app, 6);
    let mut bots = json!(app.library.bots);
    for (i, (name, role, symbol)) in [
        ("知行", "主理人", "person.2"),
        ("南星", "业务工程师", "magnifyingglass"),
        ("青禾", "接口设计", "paintbrush"),
        (
            "阿栈",
            "应用工程师",
            "chevron.left.forwardslash.chevron.right",
        ),
        ("小羽", "全栈工程师", "lightbulb"),
        ("明镜", "质量工程师", "ladybug"),
    ]
    .iter()
    .enumerate()
    {
        bots[i]["name"] = json!(name);
        bots[i]["role"] = json!(role);
        bots[i]["symbol"] = json!(symbol);
    }
    command(&mut app, json!({"kind":"bots","bots":bots})).unwrap();
    start_v8(&mut app, &targets, "橘子账本 · v0.8 本地演示");
    let mut approve = dynamic_op(&mut app, "approve", &targets, "");
    approve["dynamic"]["auto"] = json!(true);
    approve["dynamic"]["options"] =
        json!({"contacts":[targets[4]["id"]],"verify":true,"repair":true});
    perform(&mut app, approve).unwrap();
    let mut away = dynamic_op(&mut app, "away", &targets, "");
    away["dynamic"]["owner"] = targets[3]["id"].clone();
    let r = dynamic_wait(&mut app, away, "ready");
    let a = r["attempts"].as_array().unwrap();
    let start = |kind: &str| {
        a.iter().find(|x| x["kind"] == kind).unwrap()["start"]
            .as_f64()
            .unwrap()
    };
    assert!(start("forecast") < start("route"));
    assert_eq!(r["moves"], 1);
    assert_eq!(r["tasks"][2]["owner"], targets[4]["id"]);
    let q = &r["live"]["threads"][0];
    assert_eq!(q["evidence"], "T2 · 0 元为有效预算");
    assert_eq!(q["applied"]["task"], "T4");
    assert_eq!(q["receipts"].as_array().unwrap().len(), 2);
    assert_eq!(q["receipts"][0]["task"], "T1");
    assert_eq!(q["shared"], json!(["T3", "T4"]));
    assert_eq!(r["candidates"][0]["passed"], false);
    assert_eq!(r["candidates"][1]["passed"], true);
    assert_eq!(
        r["candidates"][0]["files"]["test_home.py"],
        r["candidates"][1]["files"]["test_home.py"]
    );
    assert_eq!(q["verified"], r["candidates"][1]["digest"]);
    assert_eq!(
        r["events"].as_array().unwrap().last().unwrap()["text"],
        "本候选协作与验证证据齐全"
    );
    if std::env::var_os("MOWEN_V8_SAMPLE").is_some() {
        let path = dir.keep();
        std::fs::write(path.join("sample.json"), r.to_string()).unwrap();
        println!("本地演示目录 {}", path.display());
    }
}

#[test]
#[ignore = "embedded Pi"]
fn v8_parallel_inspection_converges() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let targets = create_group(&mut app, 3);
    start_v8(&mut app, &targets, "v8-inspect");
    let approve = dynamic_op(&mut app, "approve", &targets, "");
    let r = dynamic_wait(&mut app, approve, "ready");
    let a = r["attempts"].as_array().unwrap();
    let review = a.iter().find(|a| a["kind"] == "inspect").unwrap();
    assert!(a.iter().any(|x| x["kind"] == "work"
        && x["start"].as_f64().unwrap() < review["end"].as_f64().unwrap()
        && x["end"].as_f64().unwrap() > review["start"].as_f64().unwrap()));
    assert_eq!(r["live"]["threads"].as_array().unwrap().len(), 1);
    assert_eq!(r["live"]["threads"][0]["from"], targets[2]["id"]);
    assert_eq!(r["tasks"][0]["result"], "改为判断空值");
    assert_eq!(r["live"]["threads"][0]["adopted"], false);
    assert_eq!(r["live"]["threads"][0]["delivered"], true);
    assert!(r["requests"].as_i64().unwrap() < 12);
}

fn start_chat(app: &mut Backend, dest: Value, group: Value) -> Result<Value> {
    app.execute(
        serde_json::from_value(json!({"op":"startchat","destination":dest,"group":group})).unwrap(),
    )
}

#[test]
fn create_workspace_group_commits_once_and_revalidates_directory() {
    let (dir, mut app) = setup();
    let ids = create_group(&mut app, 2);
    let name = "开发";
    let folder = dir.path().join("work");
    std::fs::create_dir(&folder).unwrap();
    let path = folder.canonicalize().unwrap();
    let fp = model::Project::fingerprint(path.to_str().unwrap()).unwrap();
    let dest = json!({"kind":"new","directory":path,"trusted":true,"fingerprint":fp});
    let group = json!({"name":name,"config":{"members":[ids[1]["id"]],"lead":ids[1]["id"],"all":true,"read":true,"goal":"测试"}});
    let n = app.library.chats.len();
    let original = app.library.selected;
    for mut bad in [group.clone(), group.clone(), group.clone()]
        .into_iter()
        .enumerate()
    {
        match bad.0 {
            0 => bad.1["name"] = json!("   "),
            1 => bad.1["config"]["members"] = json!([]),
            _ => bad.1["config"]["lead"] = json!(Uuid::new_v4()),
        }
        assert!(start_chat(&mut app, dest.clone(), bad.1).is_err());
        assert_eq!(app.library.selected, original);
        assert!(app.library.projects.is_empty());
    }
    start_chat(&mut app, dest.clone(), group.clone()).unwrap();
    let pid = app.library.projects[0].id;
    let created = app.library.selected;
    assert_eq!(app.library.chats.len(), n + 1);
    assert_eq!(app.library.chats[0].project, Some(pid));
    assert_eq!(app.library.projects[0].identity.as_ref(), Some(&fp));
    assert!(start_chat(&mut app, dest.clone(), group.clone()).is_err());
    let alias = dir.path().join("alias");
    std::os::unix::fs::symlink(&path, &alias).unwrap();
    let mut alternate = dest;
    alternate["directory"] = json!(alias);
    assert!(start_chat(&mut app, alternate, group.clone()).is_err());
    drop(app);
    let mut app = Backend::open(dir.path().to_owned(), setup().1.library).unwrap();
    assert_eq!(app.library.selected, created);
    let c = app.library.chat(created).unwrap();
    assert_eq!(c.name, name);
    let g = json!(c.group);
    assert_eq!(g["config"]["lead"], ids[1]["id"]);
    assert_eq!(g["config"]["read"], false);
    assert_eq!(g["config"]["all"], false);
    assert_eq!(app.library.chats.len(), n + 1);
    let existing = json!({"kind":"existing","id":pid,"fingerprint":fp});
    start_chat(&mut app, existing.clone(), group.clone()).unwrap();
    assert_eq!(app.library.chats[0].project, Some(pid));
    std::fs::rename(&path, dir.path().join("moved")).unwrap();
    std::fs::create_dir(&path).unwrap();
    assert!(start_chat(&mut app, existing, group.clone()).is_err());
    start_chat(&mut app, json!({"kind":"independent"}), group).unwrap();
    assert_eq!(app.library.chats[0].project, None);
    assert_eq!(app.library.chats.len(), n + 3);
}

#[test]
fn create_workspace_rollback_and_retry() {
    let (dir, mut app) = setup();
    let ids = create_group(&mut app, 1);
    let path = dir.path().canonicalize().unwrap();
    let fp = model::Project::fingerprint(path.to_str().unwrap()).unwrap();
    let dest = json!({"kind":"new","directory":path,"trusted":false,"fingerprint":fp});
    let group = json!({"name":"讨论","config":{"members":[ids[0]["id"]],"lead":ids[0]["id"],"read":false,"all":false,"goal":""}});
    let n = app.library.chats.len();
    let original = app.library.selected;
    std::fs::rename(&app.file, dir.path().join("previous")).unwrap();
    std::fs::create_dir(&app.file).unwrap();
    for target in [dest.clone(), json!({"kind":"independent"})] {
        start_chat(&mut app, target, group.clone()).unwrap();
        assert!(app.storage_error.is_some());
        assert_eq!(app.library.selected, original);
        assert_eq!(app.library.chats.len(), n);
        assert!(app.library.projects.is_empty());
    }
    std::fs::remove_dir(&app.file).unwrap();
    start_chat(&mut app, dest, group).unwrap();
    assert!(app.storage_error.is_none());
    assert_eq!(app.library.chats.len(), n + 1);
    assert!(app.library.projects[0].identity.is_none());
}

#[test]
fn archive_chat_is_atomic_and_bound_to_selection() {
    let (dir, mut app) = setup();
    let original = app.library.selected;
    let path = dir.path().canonicalize().unwrap();
    let fp = model::Project::fingerprint(path.to_str().unwrap()).unwrap();
    let dest = json!({"kind":"new","directory":path,"trusted":true,"fingerprint":fp});
    let archive = |app: &mut Backend, id: Uuid, destination: &Value| {
        app.execute(
            serde_json::from_value(json!({"op":"archivechat","id":id,"destination":destination}))
                .unwrap(),
        )
    };
    app.library.chat(original).unwrap().name = "保留记录".into();
    assert!(archive(&mut app, Uuid::new_v4(), &dest).is_err());
    assert!(archive(&mut app, original, &json!({"kind":"independent"})).is_err());
    app.full_access.insert(original);
    std::fs::rename(&app.file, dir.path().join("previous")).unwrap();
    std::fs::create_dir(&app.file).unwrap();
    archive(&mut app, original, &dest).unwrap();
    assert!(app.storage_error.is_some());
    assert!(app.library.projects.is_empty());
    assert!(app.library.chat(original).unwrap().workspace.is_none());
    assert!(app.library.chat(original).unwrap().project.is_none());
    assert!(app.full_access.contains(&original));
    std::fs::remove_dir(&app.file).unwrap();
    archive(&mut app, original, &dest).unwrap();
    assert!(app.storage_error.is_none());
    assert!(!app.full_access.contains(&original));
    assert!(app.library.projects[0].identity.is_none());
    let pid = app.library.projects[0].id;
    let existing = json!({"kind":"existing","id":pid,"fingerprint":fp});
    assert!(archive(&mut app, original, &existing).is_err());
    app.execute(Command::Create).unwrap();
    let second = app.library.selected;
    archive(&mut app, second, &existing).unwrap();
    drop(app);
    let mut app = Backend::open(dir.path().to_owned(), setup().1.library).unwrap();
    assert_eq!(app.library.projects.len(), 1);
    assert_eq!(app.library.chats.len(), 2);
    assert_eq!(app.library.chat(original).unwrap().name, "保留记录");
    assert_eq!(app.library.selected, second);
    assert!(app.library.chats.iter().all(|c| c.project == Some(pid)));
}

#[test]
fn failed_model_override_preserves_assistant_and_authorization() {
    let (dir, mut app) = setup();
    let id = app.library.selected;
    let bot = Uuid::new_v4();
    let original = app.library.chat(id).unwrap().service.clone();
    command(
        &mut app,
        json!({"kind":"bots","bots":[{
            "id":bot,"name":"南星","symbol":"book","role":"开发者","prompt":"核对金额",
            "service":original,"read":true
        }]}),
    )
    .unwrap();
    app.execute(Command::SelectBot { id, bot: Some(bot) })
        .unwrap();
    let mut other = original.clone();
    other.model = "alternative".into();
    app.full_access.insert(id);
    let backup = dir.path().join("previous");
    std::fs::rename(&app.file, &backup).unwrap();
    std::fs::create_dir(&app.file).unwrap();
    let configure = || Command::Configure {
        service: other.clone(),
    };
    app.execute(configure()).unwrap();
    assert!(app.storage_error.is_some());
    let chat = app.library.chat(id).unwrap();
    assert!(chat.service == original);
    assert!(chat.assistant.as_ref().unwrap().bot.name == "南星");
    assert!(!app.library.services.contains(&other));
    assert!(app.full_access.contains(&id));
    std::fs::remove_dir(&app.file).unwrap();
    std::fs::rename(backup, &app.file).unwrap();
    app.execute(configure()).unwrap();
    assert!(app.storage_error.is_none());
    assert!(!app.full_access.contains(&id));
    assert!(app.library.chat(id).unwrap().service == other);
    assert!(app.library.services.contains(&other));
    assert!(app.library.bots[0].service == original);
}

#[test]
#[ignore = "requires bundled Pi"]
fn direct_bot_keeps_history_and_scopes_skills() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let id = app.library.selected;
    let bot = Uuid::new_v4();
    let service = json!({"endpoint":"https://mowen.invalid/v1/chat/completions","model":"test"});
    app.execute(Command::Configure {
        service: serde_json::from_value(service.clone()).unwrap(),
    })
    .unwrap();
    command(&mut app, json!({"kind":"bots","bots":[{
        "id":bot,"name":"阿栈","symbol":"book","role":"开发者","prompt":"DIRECT_ROLE_MARKER",
        "service":service,"read":true,
        "capability":{"skills":"","outputs":"","avoid":"","available":true,"capacity":1,"files":true,
        "bindings":[{"name":"test","summary":"Skill","digest":"67e6e94d26d8315b48c5a24b51a8218bc3aca21ba92774794d2a046652b6f1db"}]}
    }]})).unwrap();
    let turn = |app: &mut Backend, text: &str, skill: bool| {
        let mut documents = HashMap::new();
        if skill {
            documents.insert("test".into(), "DIRECT_SKILL_MARKER".into());
        }
        app.execute(Command::Send {
            text: text.into(),
            key: "test".into(),
            images: vec![],
            files: vec![],
            documents,
        })
        .unwrap();
        assert!(app.execute(Command::SelectBot { id, bot: None }).is_err());
        for _ in 0..600 {
            std::thread::sleep(std::time::Duration::from_millis(20));
            app.poll().unwrap();
            if app.runs.is_empty() {
                break;
            }
        }
        assert!(
            app.runs.is_empty() && app.failures.is_empty(),
            "{:?}",
            app.failures
        );
        std::fs::read_to_string(
            dir.path()
                .join("Sessions")
                .join(id.to_string())
                .join("request.json"),
        )
        .unwrap()
    };
    turn(&mut app, "before-bot", false);
    app.execute(Command::SelectBot { id, bot: Some(bot) })
        .unwrap();
    assert!(app
        .execute(Command::Send {
            text: "reject".into(),
            key: "test".into(),
            images: vec![],
            files: vec![],
            documents: HashMap::new()
        })
        .is_err());
    assert_eq!(app.library.chat(id).unwrap().messages.len(), 2);
    let req = turn(&mut app, "during-bot", true);
    assert!(
        req.contains("before-bot")
            && req.contains("DIRECT_ROLE_MARKER")
            && req.contains("DIRECT_SKILL_MARKER")
    );
    assert!(!app
        .response(true, vec![])
        .to_string()
        .contains("DIRECT_SKILL_MARKER"));
    app.execute(Command::SelectBot { id, bot: None }).unwrap();
    let req = turn(&mut app, "after-bot", false);
    assert!(
        req.contains("during-bot")
            && !req.contains("DIRECT_ROLE_MARKER")
            && !req.contains("DIRECT_SKILL_MARKER")
    );
    let messages = &app.library.chat(id).unwrap().messages;
    assert_eq!(messages[3].bot_name.as_deref(), Some("阿栈"));
    assert!(messages[5].bot_name.is_none());
    drop(app);
    let mut reopened = Backend::open(dir.path().to_owned(), setup().1.library).unwrap();
    assert_eq!(
        reopened.library.chat(id).unwrap().messages[3]
            .bot_name
            .as_deref(),
        Some("阿栈")
    );
}

#[test]
#[ignore = "embedded Pi"]
fn submission_checks_and_contract_changes_are_bounded() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let targets = create_group(&mut app, 2);
    start_v8(&mut app, &targets, "v8-bytes-locked");
    let mut invalid = dynamic_op(&mut app, "approve", &targets, "");
    invalid["dynamic"]["options"] = json!({"materials":{"T1":["other.txt"],"T2":[]}});
    assert!(perform(&mut app, invalid).is_err());
    let mut approve = dynamic_op(&mut app, "approve", &targets, "");
    approve["dynamic"]["options"] =
        json!({"verify":true,"preflight":true,"materials":{"T1":[],"T2":[]}});
    let done = dynamic_wait(&mut app, approve, "ready");
    assert_eq!(done["candidates"].as_array().unwrap().len(), 1);
    assert_eq!(done["attempts"].as_array().unwrap().len(), 3);
    assert_eq!(done["repair"], false);
    assert_eq!(done["candidates"][0]["passed"], true);
    let amend = dynamic_op(&mut app, "amend", &targets, "调整限制");
    let plan = dynamic_wait(&mut app, amend, "approval");
    assert!(plan["live"]["changes"][0].as_str().unwrap().contains("320"));
    let mut approve = dynamic_op(&mut app, "approve", &targets, "");
    assert!(perform(&mut app, approve.clone()).is_err());
    approve["dynamic"]["options"] = json!({"verify":true,"preflight":true,"confirm_changes":true});
    let next = dynamic_wait(&mut app, approve, "ready");
    assert_eq!(next["candidates"][0], done["candidates"][0]);
}

#[test]
#[ignore = "embedded Pi"]
fn submission_peer_review_and_load_balancing() {
    for goal in ["v8-auto-review", "v8-balance"] {
        let (dir, mut app) = setup();
        attach_test_runtime(dir.path());
        let targets = create_group(&mut app, 3);
        start_v8(&mut app, &targets, goal);
        let mut approve = dynamic_op(&mut app, "approve", &targets, "");
        approve["dynamic"]["auto"] = json!(goal == "v8-balance");
        approve["dynamic"]["options"] =
            json!({"contacts":[targets[2]["id"]],"peer_review":goal=="v8-auto-review"});
        let r = dynamic_wait(&mut app, approve, "ready");
        let attempts = r["attempts"].as_array().unwrap();
        let kind = if goal == "v8-balance" {
            "balance"
        } else {
            "inspect"
        };
        assert_eq!(attempts.iter().filter(|a| a["kind"] == kind).count(), 1);
        assert_eq!(r["tasks"][1]["owner"], targets[2]["id"]);
        assert_eq!(r["moves"], i32::from(goal == "v8-balance"));
        assert!(attempts.len() < 7);
    }
}

#[test]
#[ignore = "embedded Pi"]
fn submission_materials_are_filtered_at_execution() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let folder = dir.path().canonicalize().unwrap().join("materials");
    std::fs::create_dir(&folder).unwrap();
    std::fs::write(folder.join("brief.txt"), "任务说明").unwrap();
    std::fs::write(folder.join("other.txt"), "只供规划").unwrap();
    app.execute(Command::AddProject {
        directory: folder.clone(),
        trusted: true,
    })
    .unwrap();
    let targets = create_group(&mut app, 2);
    app.library.chats[0].project = Some(app.library.projects[0].id);
    app.library.chats[0].workspace = Some(folder.to_string_lossy().into_owned());
    let mut start = dynamic_op(&mut app, "propose", &targets, "v8-materials");
    start["dynamic"]["schema"] = json!(8);
    start["dynamic"]["paths"] = json!(["brief.txt", "other.txt"]);
    let plan = dynamic_wait(&mut app, start, "approval");
    assert_eq!(plan["input"]["files"]["other.txt"], "只供规划");
    let mut approve = dynamic_op(&mut app, "approve", &targets, "");
    approve["dynamic"]["options"] = json!({"materials":{"T1":["brief.txt"],"T2":[]}});
    let done = dynamic_wait(&mut app, approve, "ready");
    assert_eq!(done["tasks"][0]["result"], r#"{"brief.txt":"任务说明"}"#);
    assert_eq!(done["tasks"][1]["result"], "{}");
}

#[test]
#[ignore = "embedded Pi"]
fn v10_format_recovery_then_scoped_amendment() {
    let (dir, mut app) = setup();
    attach_test_runtime(dir.path());
    let targets = create_group(&mut app, 2);
    start_v8(&mut app, &targets, "v10-edit");
    let go = dynamic_op(&mut app, "approve", &targets, "");
    let r = dynamic_wait(&mut app, go, "ready");
    assert_eq!(r["repair"], false);
    assert_eq!(r["attempts"].as_array().unwrap().len(), 2);
    assert_eq!(r["tasks"][0]["result"], "标题\n旧版\n结尾\n");
    let change = dynamic_op(&mut app, "amend", &targets, "只改第二行");
    let next = dynamic_wait(&mut app, change, "approval");
    assert_eq!(next["tasks"][0]["version"], 2);
    let mut go = dynamic_op(&mut app, "approve", &targets, "");
    go["dynamic"]["options"] = json!({"edits":{"T1":{"digest":"stale","lines":[[2,2]]}}});
    assert!(perform(&mut app, go).is_err());
    let mut go = dynamic_op(&mut app, "approve", &targets, "");
    go["dynamic"]["options"] = json!({"edits":{"T1":{"digest":"b30baf747ca3046219f898f1170c715461479c845f83704d84ee93a3b98f843d","lines":[[2,2]]}}});
    let done = dynamic_wait(&mut app, go, "ready");
    assert_eq!(done["tasks"][0]["result"], "标题\n新版\n结尾\n");
    assert_eq!(done["repair"], false);
    assert_eq!(done["attempts"].as_array().unwrap().len(), 4);
    assert_eq!(done["candidates"][0], r["candidates"][0]);
    assert!(done["live"]["checks"]
        .as_array()
        .unwrap()
        .iter()
        .any(|x| x["id"] == "scope-T1" && x["state"] == "passed"));
}

#[test]
#[ignore = "embedded Pi"]
fn v10_repeated_failure_routes_once_or_stops_for_materials() {
    for (goal, phase) in [("v10-route", "ready"), ("v10-material", "working")] {
        let (dir, mut app) = setup();
        attach_test_runtime(dir.path());
        let targets = create_group(&mut app, 3);
        start_v8(&mut app, &targets, goal);
        let mut go = dynamic_op(&mut app, "approve", &targets, "");
        go["dynamic"]["auto"] = json!(true);
        go["dynamic"]["options"] = json!({"contacts":[targets[2]["id"]]});
        let r = dynamic_wait(&mut app, go, phase);
        assert_eq!(r["repair"], false);
        if goal == "v10-route" {
            assert_eq!(r["tasks"][0]["result"], "接手完成");
            assert_eq!(r["moves"], 1);
            assert_eq!(r["tasks"][0]["owner"], targets[2]["id"]);
        } else {
            assert_eq!(r["paused"], true);
            assert_eq!(r["moves"], 0);
            assert_eq!(r["tasks"][0]["state"], "held");
            assert_eq!(r["tasks"][0]["requested_file"], "private.md");
            assert_eq!(r["requests"], 2);
        }
    }
}

#[test]
#[ignore = "embedded Pi"]
fn v10_review_quotes_approved_interface_and_bounds_invalid_evidence() {
    for goal in ["quote-interface", "quote-invalid"] {
        let (dir, mut app) = setup();
        attach_test_runtime(dir.path());
        let targets = create_group(&mut app, 3);
        start_v8(&mut app, &targets, goal);
        let approve = dynamic_op(&mut app, "approve", &targets, "");
        let valid = goal == "quote-interface";
        let r = dynamic_wait(&mut app, approve, if valid { "ready" } else { "working" });
        assert_eq!(r["repair"], false);
        let attempts = r["attempts"].as_array().unwrap();
        assert_eq!(
            attempts.iter().filter(|x| x["kind"] == "inspect").count(),
            if valid { 1 } else { 2 }
        );
        if valid {
            assert_eq!(
                r["live"]["threads"][0]["evidence"],
                "任务说明 · 只生成本任务的结果"
            );
            assert_eq!(r["tasks"][0]["result"], "改为判断空值");
        } else {
            assert_eq!(r["tasks"][0]["state"], "held");
            assert_eq!(r["paused"], true);
            assert!(r["live"]["threads"].as_array().unwrap().is_empty());
        }
    }
}

#[test]
#[ignore = "embedded Pi"]
fn v10_replan_preserves_authorized_conclusions_not_receipts_or_withdrawn_materials() {
    for retained in [true, false] {
        let (dir, mut app) = setup();
        attach_test_runtime(dir.path());
        let folder = dir.path().canonicalize().unwrap().join("history");
        std::fs::create_dir(&folder).unwrap();
        std::fs::write(folder.join("brief.txt"), "预算约定").unwrap();
        app.execute(Command::AddProject {
            directory: folder.clone(),
            trusted: true,
        })
        .unwrap();
        let targets = create_group(&mut app, 2);
        app.library.chats[0].project = Some(app.library.projects[0].id);
        app.library.chats[0].workspace = Some(folder.to_string_lossy().into_owned());
        let mut start = dynamic_op(&mut app, "propose", &targets, "v10-history");
        start["dynamic"]["schema"] = json!(8);
        start["dynamic"]["paths"] = json!(["brief.txt"]);
        dynamic_wait(&mut app, start, "approval");
        let go = dynamic_op(&mut app, "approve", &targets, "");
        let r = dynamic_wait(&mut app, go, "ready");
        assert_eq!(r["live"]["threads"][0]["adopted"], true);
        let change = dynamic_op(&mut app, "amend", &targets, "核对历史");
        dynamic_wait(&mut app, change, "approval");
        let mut go = dynamic_op(&mut app, "approve", &targets, "");
        if !retained {
            go["dynamic"]["options"] = json!({"materials":{"T1":[]}});
        }
        let done = dynamic_wait(&mut app, go, "ready");
        let data: Value =
            serde_json::from_str(done["tasks"][0]["result"].as_str().unwrap()).unwrap();
        assert_eq!(data["decisions"], json!([]));
        assert_eq!(
            data["previousDecisions"].as_array().unwrap().len(),
            usize::from(retained)
        );
        assert_eq!(data["previous"].as_str(), retained.then_some("零预算有效"));
        if !retained {
            assert_eq!(data["inputs"], json!({}));
        }
    }
}
