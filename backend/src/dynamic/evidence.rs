// SPDX-License-Identifier: MPL-2.0
use super::*;

#[derive(Clone, Serialize, Deserialize)]
pub(super) struct Check {
    id: String,
    pub(super) plan: u32,
    digest: String,
    contract: String,
    title: String,
    pub(super) state: String,
    detail: String,
    #[serde(default)]
    names: Vec<String>,
    #[serde(default)]
    exit: Option<i32>,
    #[serde(default)]
    started: Option<f64>,
    #[serde(default)]
    finished: Option<f64>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Diagnosis {
    task: Option<String>,
    reason: String,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Verdict {
    Review,
    Changes,
}

#[derive(Clone, Serialize, Deserialize)]
pub(super) struct Review {
    verdict: Verdict,
    summary: String,
}

impl Task {
    pub(super) fn size_failure(&self) -> Option<String> {
        let limit = self.spec.max_bytes?;
        let actual = self.result.as_ref()?.len();
        (actual > limit).then(|| size_detail(&self.spec.path, actual, limit))
    }
}

fn size_detail(path: &str, actual: usize, limit: usize) -> String {
    format!("{path} · 实际 {actual} 字节，上限 {limit} 字节（UTF-8）")
}

impl Candidate {
    pub(super) fn feedback(&self) -> Option<&String> {
        match &self.review {
            Some(r) if matches!(r.verdict, Verdict::Changes) => Some(&r.summary),
            _ if self.passed == Some(false) => Some(&self.log),
            _ => None,
        }
    }
}

impl ProjectRun {
    pub(super) fn finish_review(&mut self, answer: String) {
        if self.schema < 8 {
            self.note(Some(self.lead), answer);
            self.phase = "ready".into();
            return;
        }
        // A review is not an executable check. Never spend a repair on an
        // unverified suggestion and never infer a verdict from prose.
        let review = serde_json::from_str::<Review>(&answer)
            .ok()
            .filter(|r| valid_text(&r.summary, 4000));
        if let Some(candidate) = self.candidates.last_mut().filter(|c| c.plan == self.plan) {
            candidate.review = review.clone();
        }
        match review {
            Some(Review {
                verdict: Verdict::Review,
                summary,
            }) => {
                self.note(Some(self.lead), summary);
                self.phase = "ready".into();
            }
            Some(Review {
                verdict: Verdict::Changes,
                summary,
            }) => {
                self.issue = Some(format!("主理人要求修改：{summary}"));
                self.note(Some(self.lead), summary);
                self.phase = "failed".into();
            }
            None => {
                self.note(Some(self.lead), answer);
                self.block("主理人未返回有效的审查结论，请重试审查。");
            }
        }
    }
}

impl ProjectRun {
    pub(super) fn review_data(&self, c: &Candidate) -> Value {
        let outputs = self.tasks.iter().map(|t| {
            let body = t.result.as_deref().unwrap_or_default();
            let excerpt = body.chars().take(4000).collect::<String>();
            json!({"task":t.spec.id,"title":t.spec.title,"path":t.spec.path,"check":t.spec.check,
                "owner":t.owner.and_then(|id|self.bot(id).ok()).map(|b|&b.name),"moved":t.moved,
                "bytes":c.files.get(&t.spec.path).map(String::len),"max_bytes":t.spec.max_bytes,
                "truncated":excerpt.len()<body.len(),"result":excerpt})
        }).collect::<Vec<_>>();
        let checks = self
            .live
            .checks
            .iter()
            .filter(|x| x.plan == c.plan && x.digest == c.digest)
            .collect::<Vec<_>>();
        json!({"goal":self.goal,"outputs":outputs,"checks":checks,"collaboration":self.review_threads(c),
            "command":c.command,"exit":c.exit,"passed":c.passed,"log":recovery::evidence(&c.log, 1800)})
    }

    pub(super) fn guard_repair(&self, i: usize) -> Result<()> {
        if self.schema >= 7 && self.live.frozen.contains_key(&self.tasks[i].spec.path) {
            return Err("原验收用例已锁定，不能通过修改测试返工。");
        }
        Ok(())
    }
    // Register and freeze the test entry before looking for a repair. A size
    // failure must never allow the next plan to regenerate its own tests.
    pub(super) fn start_checks(&mut self) -> Result<()> {
        self.register_checks()?;
        if self.schema != 8 {
            return Ok(());
        }
        let c = self.candidates.last_mut().ok_or(STALE)?;
        let mut failures = Vec::new();
        for t in &self.tasks {
            let Some(limit) = t.spec.max_bytes else {
                continue;
            };
            let path = &t.spec.path;
            let actual = c.files.get(path).ok_or(STALE)?.len();
            let detail = size_detail(path, actual, limit);
            let passed = actual <= limit;
            self.live.checks.push(Check {
                id: format!("bytes-{}", t.spec.id),
                plan: c.plan,
                digest: c.digest.clone(),
                contract: self.live.contract.clone(),
                title: format!("文件大小 · {path}"),
                state: if passed { "passed" } else { "failed" }.into(),
                detail: detail.clone(),
                names: vec![],
                exit: None,
                started: None,
                finished: Some(model::now()),
            });
            if !passed {
                failures.push((t.spec.id.clone(), detail));
            }
        }
        if failures.is_empty() {
            return Ok(());
        }
        let reason = failures
            .iter()
            .map(|(_, detail)| detail.as_str())
            .collect::<Vec<_>>()
            .join("\n");
        c.passed = Some(false);
        c.log = reason.clone();
        for check in &mut self.live.checks {
            if check.plan == c.plan && check.digest == c.digest && check.state == "pending" {
                check.state = "skipped".into();
                check.detail = "文件大小检查未通过，尚未执行。".into();
            }
        }
        self.phase = "failed".into();
        self.note(None, reason.clone());
        if let [(id, _)] = failures.as_slice() {
            self.live.diagnosis = Some(reason);
            self.live.repair_task = Some(id.clone());
            if self.requests < 29 {
                self.try_repair(id)?;
            }
        }
        Ok(())
    }

    fn register_checks(&mut self) -> Result<()> {
        let c = self.candidates.last().ok_or(STALE)?;
        let mut checks = vec![];
        let item = |id: String, title: String, state: &str, detail: String| Check {
            id,
            plan: self.plan,
            digest: c.digest.clone(),
            contract: self.live.contract.clone(),
            title,
            state: state.into(),
            detail,
            names: vec![],
            exit: None,
            started: None,
            finished: None,
        };
        for t in &self.tasks {
            if let Some(rule) = self.live.options.edits.get(&t.spec.id) {
                checks.push(item(
                    format!("scope-{}", t.spec.id),
                    format!("修改范围 · {}", t.spec.path),
                    "passed",
                    format!(
                        "按批准的 {} 个行段在本地合成，保留其余原文。基线 {}",
                        rule.lines.len(),
                        rule.digest
                    ),
                ));
            }
            checks.push(item(
                format!("manual-{}", t.spec.id),
                t.spec.title.clone(),
                "manual",
                t.spec.check.clone(),
            ));
        }
        if !self.test.is_empty() {
            let swift = self.test.ends_with(".swift");
            if !swift || self.test.ends_with("Checks.swift") {
                let body = c
                    .files
                    .get(&self.test)
                    .or_else(|| self.input.files.get(&self.test))
                    .ok_or(STALE)?;
                let hash = workspace::hash(body.as_bytes())?;
                if self
                    .live
                    .frozen
                    .entry(self.test.clone())
                    .or_insert(hash.clone())
                    != &hash
                {
                    return Err("测试已变更，停止自动验收。");
                }
            }
            let ios = self.live.options.ios && swift;
            if self.schema == 8 && (ios || self.test.ends_with("Checks.swift")) {
                if ios {
                    checks.push(item(
                        "build".into(),
                        "iOS 应用构建与链接".into(),
                        "pending",
                        "只编译获准的 Swift 源文件".into(),
                    ));
                }
                let mut count = 0;
                for t in self
                    .tasks
                    .iter()
                    .filter(|t| t.spec.path.ends_with("Checks.swift") && t.spec.op == "write")
                {
                    let path = &t.spec.path;
                    let body = c.files.get(path).ok_or(STALE)?;
                    let hash = workspace::hash(body.as_bytes())?;
                    if self.live.frozen.entry(path.clone()).or_insert(hash.clone()) != &hash {
                        return Err("锁定的业务测试已改变，不能继续。");
                    }
                    count += 1;
                    checks.push(item(
                        format!("suite-{}", t.spec.id),
                        format!("业务断言 · {path}"),
                        "pending",
                        format!("已锁定 {} 项 · {}", t.spec.cases.len(), &hash[..12]),
                    ));
                }
                if count == 0 {
                    checks.push(item(
                        "missing".into(),
                        "独立业务测试".into(),
                        "blocked",
                        "计划中缺少独立的 *Checks.swift 入口，请补充需求。".into(),
                    ));
                }
                if ios {
                    let defined = self
                        .tasks
                        .iter()
                        .any(|t| t.spec.path == self.test && !t.spec.steps.is_empty());
                    let granted = self.live.options.device;
                    checks.push(item(
                        "device".into(),
                        "模拟器交互与重启".into(),
                        if !defined || !granted {
                            "blocked"
                        } else {
                            "pending"
                        },
                        if !defined {
                            "缺少已确认的设备动作和预期。"
                        } else if !granted {
                            "本轮未授权设备执行。"
                        } else {
                            "等待隔离环境。"
                        }
                        .into(),
                    ));
                }
                if self.live.options.verify {
                    self.phase = "testing".into()
                }
                self.live.checks.extend(checks);
                return Ok(());
            }
            if ios {
                checks.push(item(
                    "device".into(),
                    "模拟器交互与重启".into(),
                    "blocked",
                    "缺少隔离设备与可信交互用例，请人工核对。".into(),
                ));
            }
            checks.push(item(
                "test".into(),
                if ios {
                    "iOS 模拟器目标编译（对象文件）"
                } else if swift {
                    "Swift 语法预检"
                } else {
                    "隔离测试"
                }
                .into(),
                "pending",
                c.command.clone(),
            ));
            if self.live.options.verify {
                self.phase = "testing".into()
            }
        }
        self.live.checks.extend(checks);
        Ok(())
    }
    pub(super) async fn test_live(&mut self) -> Result<()> {
        if self.schema == 8 && (self.live.options.ios || self.test.ends_with("Checks.swift")) {
            return self.test_suite().await;
        }
        let out = self.run_test().await;
        let check = self
            .live
            .checks
            .iter_mut()
            .rev()
            .find(|x| x.plan == self.plan && x.id == "test")
            .ok_or(STALE)?;
        if let Err(e) = out {
            if e != workspace::ENV {
                return Err(e);
            }
            check.state = "blocked".into();
            check.detail = e.into();
            self.phase = "verify".into();
            self.note(None, e);
            return Ok(());
        }
        let c = self.candidates.last().ok_or(STALE)?;
        check.detail = format!("{} · 退出码 {}", c.command, c.exit.ok_or(STALE)?);
        check.state = if c.passed == Some(true) {
            "passed"
        } else {
            "failed"
        }
        .into();
        if self.schema == 8 {
            check.exit = c.exit;
            check.finished = Some(model::now());
            check
                .detail
                .push_str(&format!("\n{}", recovery::evidence(&c.log, 1200)));
        }
        if self.schema == 8 && c.passed == Some(false) && recovery::environment_error(&c.log) {
            let msg =
                "隔离环境拒绝了子进程或网络访问。请补充要求，保留原用例，改用进程内离线验证。";
            self.live.environment_failure = true;
            self.live.diagnosis = Some(msg.into());
            self.note(None, msg);
            return Ok(());
        } else if c.passed == Some(false) && !self.repair && self.requests < 29 {
            self.phase = "diagnosing".into()
        }
        if self.schema == 8 && c.passed == Some(true) {
            let names = if self.test.ends_with(".py") {
                c.log
                    .lines()
                    .filter(|line| line.ends_with(" ... ok"))
                    .filter_map(|line| line.split_once(" (").map(|(name, _)| name.to_owned()))
                    .collect::<Vec<_>>()
            } else if self.test.ends_with(".test.js") || self.test.ends_with(".test.mjs") {
                node_test_names(&c.log)
            } else {
                vec![]
            };
            check.names = names.clone();
            self.verify_receipts(&names.into_iter().collect());
        }
        Ok(())
    }
    pub(super) async fn diagnose(&mut self, ctx: &Context) -> Result<()> {
        self.verify().await?;
        let c = self.candidates.last().ok_or(STALE)?;
        let tasks = self
            .tasks
            .iter()
            .enumerate()
            .filter(|(i, t)| self.guard_repair(*i).is_ok() && t.spec.op == "write")
            .map(|(_, t)| &t.spec)
            .collect::<Vec<_>>();
        let data = json!({"goal":self.goal,"tasks":tasks,"command":c.command,"log":recovery::evidence(&c.log, 2400)});
        let reply=ctx.ask(self.bot(self.lead)?,"project-diagnose",r#"根据反例定位单个需要返工的实现任务，不能修改或绕过测试。不确定、涉及需求变化或环境问题用 null。只返回 {"task":"任务ID或null","reason":"具体原因与修复建议"}"#,data.to_string()).await;
        self.phase = "failed".into();
        let Some(d) = reply
            .ok()
            .and_then(|s| serde_json::from_str::<Diagnosis>(&s).ok())
            .filter(|d| valid_text(&d.reason, 800))
        else {
            self.note(None, "无法可靠定位失败原因，等待人工处理。");
            return Ok(());
        };
        let id = d.task.filter(|id| tasks.iter().any(|s| s.id == *id));
        self.live.diagnosis = Some(d.reason.clone());
        self.live.repair_task = id.clone();
        self.note(Some(self.lead), d.reason);
        if let Some(id) = id {
            self.verify().await?;
            self.try_repair(&id)?;
        }
        Ok(())
    }

    fn try_repair(&mut self, id: &str) -> Result<()> {
        if !self.live.options.verify
            || !self.live.options.repair
            || self.repair
            || self.approved != Some(self.plan)
        {
            return Ok(());
        }
        let t = self.tasks.iter().find(|t| t.spec.id == id).ok_or(STALE)?;
        if t.spec.op != "write" || self.live.frozen.contains_key(&t.spec.path) {
            return Ok(());
        }
        let auto = self.auto;
        self.archive();
        self.repair = true;
        self.invalidate(id);
        self.auto = auto;
        self.approved = Some(self.plan);
        self.phase = "working".into();
        self.note(
            None,
            format!("返工 {id} 与受影响任务，保留原测试，随后重新验收。"),
        );
        Ok(())
    }
}

fn confirmed_cases(expected: &[String], log: &str) -> Option<Vec<String>> {
    let found = log
        .lines()
        .filter_map(|l| l.strip_prefix("通过："))
        .map(str::to_owned)
        .collect::<Vec<_>>();
    if expected.is_empty()
        || found.len() != expected.len()
        || !expected.iter().all(|name| found.contains(name))
    {
        None
    } else {
        Some(found)
    }
}
impl ProjectRun {
    // Commit one stage at a time so an interrupted device run never erases
    // evidence from a completed build for the same candidate.
    async fn test_suite(&mut self) -> Result<()> {
        self.verify().await?;
        let c = self.candidates.last().ok_or(STALE)?;
        let mut files = self.input.files.clone();
        for t in &self.tasks {
            if t.spec.op == "delete" {
                files.remove(&t.spec.path);
            }
            if t.spec.op == "rename" {
                files.remove(&t.spec.source);
            }
        }
        files.extend(c.files.clone());
        let current = |x: &&Check| {
            x.plan == self.plan
                && x.digest == c.digest
                && x.contract == self.live.contract
                && !x.id.starts_with("manual-")
        };
        let id = self
            .live
            .checks
            .iter()
            .filter(current)
            .find(|x| x.state != "passed")
            .ok_or(STALE)?
            .id
            .clone();
        let started = model::now();
        let mut names = vec![];
        let mut issue = "缺少隔离环境、可信工具或必要权限。".to_owned();
        let app = files
            .iter()
            .filter(|(p, _)| p.ends_with(".swift") && !p.ends_with("Checks.swift"))
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect::<BTreeMap<_, _>>();
        let result = if id == "build" {
            workspace::sandbox(&self.test, &app, true, true, false).await
        } else if let Some(task) = id.strip_prefix("suite-") {
            let spec = &self
                .tasks
                .iter()
                .find(|t| t.spec.id == task)
                .ok_or(STALE)?
                .spec;
            let mut sources = BTreeMap::new();
            for dep in self.tasks.iter().filter(|t| spec.deps.contains(&t.spec.id)) {
                if let Some(v) = app.get(&dep.spec.path) {
                    sources.insert(dep.spec.path.clone(), v.clone());
                }
            }
            sources.insert(
                spec.path.clone(),
                files.get(&spec.path).ok_or(STALE)?.clone(),
            );
            if spec.cases.is_empty() {
                issue = "尚未锁定用例名称，请补充验收条件。".into();
                Err(workspace::ENV)
            } else {
                match workspace::sandbox(&spec.path, &sources, false, true, true).await {
                    Ok((0, log, true)) => match confirmed_cases(&spec.cases, &log) {
                        Some(cases) => {
                            names = cases;
                            Ok((0, log, true))
                        }
                        None => {
                            issue = "执行数量或用例名称与批准的清单不符，不能判定通过。".into();
                            Err(workspace::ENV)
                        }
                    },
                    other => other,
                }
            }
        } else if id == "device" && self.live.options.device {
            let steps = &self
                .tasks
                .iter()
                .find(|t| t.spec.path == self.test)
                .ok_or(STALE)?
                .spec
                .steps;
            issue = "需要独立、无外网的 macOS 虚拟机、可用模拟器和已批准的交互动作。".into();
            device::run(&app, steps).await
        } else {
            issue = self
                .live
                .checks
                .iter()
                .rev()
                .find(|x| x.id == id)
                .ok_or(STALE)?
                .detail
                .clone();
            Err(workspace::ENV)
        };
        self.verify().await?;
        let x = self
            .live
            .checks
            .iter_mut()
            .rev()
            .find(|x| x.plan == self.plan && x.id == id)
            .ok_or(STALE)?;
        x.started = Some(started);
        x.finished = Some(model::now());
        let Ok((exit, log, passed)) = result else {
            x.state = "blocked".into();
            x.detail = issue.clone();
            self.phase = "verify".into();
            self.note(None, issue);
            return Ok(());
        };
        x.exit = Some(exit);
        x.state = if passed { "passed" } else { "failed" }.into();
        x.names = names;
        x.detail = format!(
            "退出码 {exit} · {:.1} 秒\n{}",
            model::now() - started,
            recovery::evidence(&log, 3000)
        );
        let message = format!("{} · {}", x.title, if passed { "通过" } else { "失败" });
        self.note(None, message);
        let c = self.candidates.last_mut().ok_or(STALE)?;
        c.log
            .push_str(&format!("{id} · {}\n", recovery::evidence(&log, 1500)));
        if !passed {
            c.log = format!("{id} · 退出码 {exit}\n{}", recovery::evidence(&log, 4000));
            c.exit = Some(exit);
            c.passed = Some(false);
            self.phase = if self.repair || self.requests >= 29 {
                "failed"
            } else {
                "diagnosing"
            }
            .into();
        } else if self
            .live
            .checks
            .iter()
            .filter(|x| {
                x.plan == self.plan
                    && x.digest == c.digest
                    && x.contract == self.live.contract
                    && !x.id.starts_with("manual-")
            })
            .all(|x| x.state == "passed")
        {
            c.exit = Some(0);
            c.passed = Some(true);
            self.phase = "reviewing".into();
            let names = self
                .live
                .checks
                .iter()
                .filter(|x| x.plan == self.plan && x.digest == c.digest)
                .flat_map(|x| x.names.clone())
                .collect();
            self.verify_receipts(&names);
        }
        Ok(())
    }
}

#[test]
fn exact_suite_required() {
    let names = vec!["甲".into(), "乙".into()];
    assert!(confirmed_cases(&names, "通过：乙\n通过：甲").is_some());
    for log in [
        "",
        "测试成功",
        "通过：甲",
        "通过：甲\n通过：甲",
        "通过：甲\n通过：乙\n通过：丙",
    ] {
        assert!(confirmed_cases(&names, log).is_none());
    }
}

// Only match complete, unambiguous leaf results from the embedded Node TAP reporter.
// Console diagnostics, suite labels and partial output are not test receipts.
fn node_test_names(log: &str) -> Vec<String> {
    let mut names = vec![];
    let mut seen = HashSet::new();
    let mut lines = log.lines().map(str::trim_start).peekable();
    while let Some(line) = lines.next() {
        let Some((number, name)) = line.strip_prefix("ok ").and_then(|s| s.split_once(" - "))
        else {
            continue;
        };
        if !number.parse::<u32>().is_ok_and(|n| n > 0) || lines.peek() != Some(&"---") {
            continue;
        }
        lines.next();
        let mut test = false;
        for meta in lines.by_ref() {
            if meta == "..." {
                if test && !name.is_empty() {
                    if !seen.insert(name) {
                        return vec![];
                    }
                    names.push(name.to_owned());
                }
                break;
            }
            test |= meta == "type: 'test'";
        }
    }
    let mut totals = log.lines().filter_map(|line| line.strip_prefix("# pass "));
    if totals.next().and_then(|value| value.parse().ok()) == Some(names.len())
        && totals.next().is_none()
    {
        names
    } else {
        vec![]
    }
}

#[test]
fn node_receipts_require_complete_named_tests() {
    let tap = "TAP version 13\n# ok 1 - 伪造\n# Subtest: 金额\n    ok 1 - 精确合计\n      ---\n      type: 'test'\n      ...\nok 1 - 金额\n  ---\n  type: 'suite'\n  ...\n# pass 1\n";
    assert_eq!(node_test_names(tap), ["精确合计"]);
    assert!(node_test_names(&tap.replace("# pass 1", "# pass 2")).is_empty());
    assert!(node_test_names(&format!("{tap}{tap}")).is_empty());
    assert!(node_test_names(&tap.replace("ok 1 - 精确", "not ok 1 - 精确")).is_empty());
    assert!(node_test_names(&tap.replace("type: 'test'", "type: 'suite'")).is_empty());
    assert!(node_test_names("ok 1 - 未完成\n  ---\n  type: 'test'\n# pass 1").is_empty());
}
