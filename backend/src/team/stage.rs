// SPDX-License-Identifier: MPL-2.0
use super::*;
use workspace::FILES;

const PROTOCOL: &str = "成员回复未匹配当前问题或分工格式，未派发新任务。";
const SPEC:&str="一刻松间：中文离线计时器，专注25分钟、休息5分钟，开始/暂停/继续/重置、今日专注次数，跨午夜按完成日计数。不得联网或依赖外部库。index.html 用内联样式和原创插画，末尾经典脚本 app.js。按钮 id=focus,rest,toggle,reset，文字 id=time(mm:ss),status,count(仅数字)，进度环 id=ring，用 CSS 变量 --progress，0~1 已过比例。app.js 同时支持浏览器及 Node CommonJS：无 DOM 也可 require，module.exports={remaining,record}，纯函数 remaining(endMs,nowMs) 返回向上取整的非负剩余秒数；record(previous,day) 返回新对象 {day,count}，previous 可为 null 或 {day,count}，day 是本地 YYYY-MM-DD，跨日归一，同日加一。界面实际调用这两个函数。测试用 node:test、node:assert/strict 及 import timer from './app.js' 验证这两个函数。";
const ROLES: [&str; 4] = ["主理人", "界面", "逻辑", "测试"];
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Proposal {
    kind: String,
    text: String,
    to: Option<usize>,
    parent: Option<Uuid>,
}

impl Context {
    async fn ask(&self, b: &Bot, tag: &str, instruction: &str, question: String) -> Result<String> {
        super::super::dynamic::request(
            &self.root,
            &self.keys,
            &self.routes,
            &self.usage,
            b,
            tag,
            &format!("{SPEC}\n{instruction}"),
            question,
        )
        .await
    }
}

impl Team {
    fn brief(&self) -> String {
        let mut s = format!("用户需求：{}\n固定分工：{}主持和审查，{}写index.html，{}写app.js，{}写timer.test.mjs。不得改派。\n", self.goal,self.bots[0].name,self.bots[1].name,self.bots[2].name,self.bots[3].name);
        for e in &self.entries {
            if let Some(i) = e.speaker {
                s.push_str(&format!("{}：{}\n", ROLES[i], e.text))
            }
        }
        s
    }
    fn pending(&self) -> Option<&Entry> {
        let id = self.questions.last()?;
        self.entries.iter().find(|e| e.id == *id)
    }
    fn receive(&mut self, p: Proposal) -> Result<()> {
        let i = self.next;
        if !valid_text(&p.text, 1500) {
            return Err(PROTOCOL);
        }
        let id = Uuid::new_v4();
        let parent = self.pending();
        let normalized = |s: &str| {
            s.chars()
                .filter(|c| c.is_alphanumeric())
                .collect::<String>()
                .to_lowercase()
        };
        let repeated = self.entries.iter().any(|e| {
            e.speaker.is_some() && e.to == p.to && normalized(&p.text) == normalized(&e.text)
        });
        let mut blocked = false;
        match p.kind.as_str() {
            "ask" | "requestReview" => {
                let to = p.to.filter(|&to| to < 4 && to != i).ok_or(PROTOCOL)?;
                if repeated
                    || self.questions.len() >= 3
                    || p.parent != parent.map(|e| e.id)
                    || self.questions.iter().any(|q| {
                        self.entries
                            .iter()
                            .any(|e| e.id == *q && e.speaker == Some(to))
                    })
                {
                    return Err("重复提问或达到追问上限，已停止派发。");
                }
                self.questions.push(id);
                self.next = to;
            }
            "reply" => {
                let q = parent.ok_or(PROTOCOL)?;
                if q.to != Some(i) || q.speaker != p.to || Some(q.id) != p.parent {
                    return Err(PROTOCOL);
                }
                self.next = q.speaker.ok_or(PROTOCOL)?;
                self.questions.pop();
            }
            "finish" | "proposePlan"
                if i == 0 && parent.is_none() && p.to.is_none() && p.parent.is_none() =>
            {
                self.phase = Approval
            }
            "reportBlocker" => blocked = true,
            _ => return Err(PROTOCOL),
        }
        self.entries.push(Entry {
            id,
            phase: Discuss,
            kind: p.kind,
            text: p.text,
            speaker: Some(i),
            to: p.to,
            parent: p.parent,
        });
        if repeated
            && self
                .entries
                .iter()
                .rev()
                .filter(|e| e.speaker.is_some())
                .nth(1)
                .is_some_and(|last| {
                    self.entries.iter().any(|e| {
                        e.id != last.id
                            && e.id != id
                            && e.speaker.is_some()
                            && normalized(&e.text) == normalized(&last.text)
                    })
                })
        {
            self.block("连续两次没有新信息，已暂停讨论。")
        } else if blocked {
            self.block("成员报告阻塞，请检查讨论。")
        }
        Ok(())
    }
    async fn discuss(&mut self, ctx: &Context) -> Result<()> {
        let i = self.next;
        let (tag, prompt) = if let Some(q) = self.pending() {
            let id = q.id;
            let target = q.speaker.ok_or(PROTOCOL)?;
            let ask = if self.questions.len() < 3
                && !self.entries.iter().any(|e| e.speaker == Some(i))
            {
                format!("有跨职责细节时优先追问尚未发言的成员（1界面、2逻辑、3测试），例如界面向逻辑明确未约定的按钮状态和文案，逻辑向测试核对跨日边界。此时仅返回 {{\"kind\":\"ask\",\"to\":成员数字,\"parent\":\"{id}\",\"text\":\"一个具体问题\"}}。")
            } else {
                String::new()
            };
            ("reply",format!("你是成员{i}（{}），请答复「{}」。只返回 JSON {{\"kind\":\"reply\",\"to\":{target},\"parent\":\"{id}\",\"text\":\"具体答复，100字内\"}}。{ask}",ROLES[i],q.text))
        } else if self.entries.iter().all(|e| e.speaker.is_none()) {
            ("ask","你是成员0主理人。针对三个成员（1界面、2逻辑、3测试）选一人，优先向界面询问需和逻辑协调的细节。只返回 JSON {\"kind\":\"ask\",\"to\":1,\"text\":\"一个具体问题\"}。".into())
        } else {
            ("plan","你是主理人，只负责协调和审查。系统会列出固定分工，无需复述人员和文件归属。只返回 JSON {\"kind\":\"proposePlan\",\"text\":\"接口约定和验收条件，中文250字内\"}。".into())
        };
        let answer = ctx.ask(&self.bots[i], tag, &prompt, self.brief()).await?;
        self.receive(serde_json::from_str(&answer).map_err(|_| PROTOCOL)?)
    }

    fn latest(&self, i: usize) -> Result<&Artifact> {
        self.artifacts
            .iter()
            .rev()
            .find(|a| a.owner == i)
            .ok_or(STALE)
    }
    fn files(&self) -> Result<Vec<(usize, &str)>> {
        (0..3)
            .map(|i| Ok((i, self.latest(i + 1)?.text.as_str())))
            .collect()
    }
    async fn make(&self, ctx: &Context, i: usize) -> Result<Artifact> {
        let label = FILES[i - 1];
        let mut prompt = self.brief();
        if self.phase == Repair {
            prompt.push_str(&format!(
                "\n修复原逻辑，保持接口及测试不变。\n{}\n原测试：{}\n{}",
                self.latest(2)?.text,
                self.latest(3)?.text,
                self.report()?
            ));
        }
        let tag = if self.phase == Repair {
            "repair"
        } else {
            label
        };
        let text=ctx.ask(&self.bots[i],tag,&format!("你仅负责 {label}，返回完整可直接使用的文件正文，不要解释或 Markdown 围栏。控制在 8000 字内。"),prompt).await?;
        let tree = Tree::prepare(&ctx.root, self, tag, &[(i - 1, &text)]).await?;
        Ok(Artifact {
            id: Uuid::new_v4(),
            owner: i,
            text,
            tree,
        })
    }
    async fn build_part(&self, ctx: &Context, i: usize) -> Result<Option<Artifact>> {
        if let Ok(a) = self.latest(i) {
            a.tree.verify(self, &[(i - 1, &a.text)]).await?;
            return Ok(None);
        }
        let a = self.make(ctx, i).await?;
        let _ = ctx.parts.try_send(a.clone());
        Ok(Some(a))
    }
    fn report(&self) -> Result<String> {
        Ok(self
            .candidates
            .last()
            .and_then(|c| c.evidence.as_ref())
            .ok_or(STALE)?
            .report())
    }
    async fn verify(&self) -> Result<()> {
        let c = self.candidates.last().ok_or(STALE)?;
        let files = self.files()?;
        c.tree.verify(self, &files).await?;
        if workspace::digest(self, &files).await? != c.digest {
            return Err(STALE);
        }
        Ok(())
    }
    pub(super) async fn step(&mut self, ctx: &Context) -> Result<()> {
        if self.phase == Prepare {
            self.base = workspace::baseline(self).await?;
            self.phase = Discuss;
            self.note("基线就绪，开始定向讨论");
            return Ok(());
        }
        workspace::baseline(self).await?;
        if matches!(self.phase, Test | Repair | Review | Check) {
            self.verify().await?
        }
        match self.phase {
            Discuss => self.discuss(ctx).await?,
            Build => {
                let (ui, js) = tokio::join!(self.build_part(ctx, 1), self.build_part(ctx, 2));
                let mut error = None;
                for result in [ui, js] {
                    match result {
                        Ok(Some(a)) => self.artifacts.push(a),
                        Ok(None) => (),
                        Err(e) => error = Some(e),
                    }
                }
                if let Some(e) = error {
                    return Err(e);
                }
                self.note("界面与计时逻辑分别写入独立工作树");
                self.phase = Qa;
            }
            Qa | Repair => {
                let i = if self.phase == Qa { 3 } else { 2 };
                let a = self.make(ctx, i).await?;
                self.artifacts.push(a);
                self.note(if i == 3 {
                    "测试用例已写入"
                } else {
                    "逻辑已返工，准备新候选"
                });
                self.phase = Assemble;
            }
            Assemble => {
                let files = self.files()?;
                let mut artifacts = vec![];
                for &(i, text) in &files {
                    let a = self.latest(i + 1)?;
                    a.tree.verify(self, &[(i, text)]).await?;
                    artifacts.push(a.id);
                }
                let tree = Tree::prepare(&ctx.root, self, "candidate", &files).await?;
                let digest = workspace::digest(self, &files).await?;
                self.candidates.push(Candidate {
                    id: Uuid::new_v4(),
                    tree,
                    digest,
                    artifacts,
                    evidence: None,
                });
                self.note("已核对文件清单并创建独立候选");
                self.phase = if self.auto { Test } else { Authorize };
            }
            Test => {
                let evidence = workspace::test(&self.files()?).await?;
                workspace::baseline(self).await?;
                self.verify().await?;
                self.phase = if evidence.passed { Review } else { Failed };
                self.candidates.last_mut().ok_or(STALE)?.evidence = Some(evidence);
                self.note(if self.phase == Review {
                    "自动测试通过，等待主理人审查"
                } else {
                    "测试未通过，请查看输出。可交给逻辑负责人修复。"
                });
            }
            Review => {
                let mut prompt = format!("{}\n{}", self.brief(), self.report()?);
                for (i, s) in self.files()? {
                    prompt.push_str(&format!("\n{}:\n{}", FILES[i], s))
                }
                let text = ctx
                    .ask(
                        &self.bots[0],
                        "review",
                        "仅以中文简述交付、已测和未验证风险，200字以内。不执行、不代用户验收。",
                        prompt,
                    )
                    .await?;
                self.verify().await?;
                self.entries.push(Entry {
                    id: Uuid::new_v4(),
                    phase: Review,
                    kind: "finish".into(),
                    speaker: Some(0),
                    to: None,
                    parent: None,
                    text,
                });
                self.phase = Accept;
            }
            Check => {
                if !self
                    .candidates
                    .last()
                    .and_then(|c| c.evidence.as_ref())
                    .is_some_and(|e| e.passed)
                {
                    return Err(STALE);
                }
                self.phase = Accepted;
                self.note("已人工验收当前候选，未合入主目录");
            }
            _ => return Err(STALE),
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn team() -> Team {
        serde_json::from_value(json!({
            "id":Uuid::new_v4(),"revision":0,"goal":"test","bots":[],"project":Uuid::new_v4(),
            "directory":"","identity":"","base":"","phase":"discuss","paused":false,"auto":false,"repaired":false,
            "requests":0,"tools":0,"speeches":[0,0,0,0],"next":0,"entries":[],"questions":[],"artifacts":[],"candidates":[]
        })).unwrap()
    }
    fn message(kind: &str, to: usize, parent: Option<Uuid>, text: &str) -> Proposal {
        Proposal {
            kind: kind.into(),
            text: text.into(),
            to: Some(to),
            parent,
        }
    }
    #[test]
    fn team_direct_questions_require_the_right_parent_and_stop_at_three() {
        let mut t = team();
        t.receive(message("ask", 1, None, "询问进度？")).unwrap();
        let a = t.pending().unwrap().id;
        assert!(t.receive(message("reply", 0, None, "错误")).is_err());
        assert!(t.receive(message("reply", 2, Some(a), "错人")).is_err());
        assert!(t.receive(message("ask", 0, Some(a), "返回上游")).is_err());
        t.receive(message("ask", 2, Some(a), "单位")).unwrap();
        let b = t.pending().unwrap().id;
        t.receive(message("ask", 3, Some(b), "验收")).unwrap();
        let c = t.pending().unwrap().id;
        assert!(t.receive(message("ask", 1, Some(c), "不会派发")).is_err());
        for (recipient, parent) in [(2, c), (1, b), (0, a)] {
            t.receive(message(
                "reply",
                recipient,
                Some(parent),
                "@所有人 只展示文本",
            ))
            .unwrap();
        }
        assert!(t.questions.is_empty());
        assert_eq!(t.next, 0);
        assert!(t.receive(message("ask", 1, None, " 询问 进度！")).is_err());
    }
    #[test]
    fn team_hard_budgets_are_prepaid_even_on_interruption() {
        let mut t = team();
        for _ in 0..3 {
            t.reserve().unwrap()
        }
        assert!(t.reserve().is_err());
        t.interrupt();
        assert!(t.paused);
        assert_eq!(t.requests, 3);
        t.phase = Build;
        t.requests = 29;
        assert!(t.reserve().is_err());
        assert_eq!(t.tools, 0);
        t.requests = 0;
        t.tools = 59;
        assert!(t.reserve().is_err());
        assert_eq!(t.requests, 0);
    }
}
