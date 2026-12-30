// SPDX-License-Identifier: MPL-2.0
//! Derive recovery state from durable attempts, never from a view's lifetime.
use super::*;

pub(super) const FORMAT: &str = "协作响应格式无效，未写入产物。";
pub(super) const SCOPE_EDIT: &str = "修改范围不符，请只返回获准行的替换内容。";
pub(super) const REFRESH: &str = "已重新附上获准材料，请核对 inputs、previous 及 dependencies。";
pub(super) const MATERIAL: &str = "需要补充材料，请核对任务获准读取的文件。";
pub(super) const LIMITS: &str = "隔离验收只提供候选文件。Node 使用 --test-isolation=none，Python 使用隔离 unittest。禁止联网、安装依赖、创建子进程和调用外部命令。时区测试在本进程完成并恢复环境。Swift 默认仅语法检查，编译、业务断言及模拟器需另行授权。";

// Keep the failure and the summary even when thousands of successful cases precede it.
pub(super) fn evidence(log: &str, limit: usize) -> String {
    if log.chars().count() <= limit {
        return log.into();
    }
    let focus = log.lines().find(|s| {
        let s = s.trim_start();
        s.starts_with("not ok ")
            || s.starts_with("FAIL:")
            || s.starts_with("ERROR:")
            || s.contains(": error:")
            || s.contains("AssertionError")
            || s.contains("EPERM")
    });
    let head = focus
        .and_then(|line| log.find(line))
        .map_or(log, |offset| &log[offset..]);
    let tail_size = limit / 6;
    let tail = log
        .chars()
        .rev()
        .take(tail_size)
        .collect::<Vec<_>>()
        .into_iter()
        .rev()
        .collect::<String>();
    let first = head.chars().take(limit - tail_size - 5).collect::<String>();
    if head.chars().count() <= limit {
        return head.into();
    }
    format!("{first}\n…\n{tail}")
}

pub(super) fn environment_error(log: &str) -> bool {
    log.lines().any(|line| {
        (line.contains("EPERM") || line.contains("Operation not permitted"))
            && (line.contains("spawn") || line.contains("execFile") || line.contains("connect"))
    })
}

impl ProjectRun {
    // Only follow the uninterrupted lineage of this task. A matching path alone
    // is insufficient: reassignment and narrower permissions end inheritance.
    pub(super) fn previous_for(&self, task: &Task, options: &live::Options) -> Option<&Task> {
        let permitted = options
            .materials
            .as_ref()
            .and_then(|m| m.get(&task.spec.id));
        for rev in self.history.iter().rev() {
            let old = rev.tasks.iter().find(|x| x.spec.id == task.spec.id)?;
            if old.owner != task.owner
                || old.spec.path != task.spec.path
                || old.spec.op != task.spec.op
                || old.spec.source != task.spec.source
                || old.spec.deps.iter().any(|d| !task.spec.deps.contains(d))
                || old
                    .spec
                    .use_skills
                    .iter()
                    .any(|s| !task.spec.use_skills.contains(s))
            {
                return None;
            }
            if let Some(text) = &old.result {
                if let Some(paths) = permitted {
                    let before = rev
                        .materials
                        .as_ref()
                        .and_then(|m| m.get(&task.spec.id))
                        .unwrap_or(&self.input.paths);
                    if before.iter().any(|p| !paths.contains(p)) {
                        return None;
                    }
                }
                if self.schema != 8 && old.spec != task.spec {
                    return None;
                }
                if old.spec.op == "write" {
                    if let Some(c) = self.candidates.iter().rev().find(|c| c.plan == rev.plan) {
                        if c.files.get(&old.spec.path) != Some(text) {
                            return None;
                        }
                    }
                }
                return Some(old);
            }
        }
        None
    }

    pub(super) fn retryable(&self, a: &Attempt, error: &str) -> bool {
        self.schema == 8
            && a.kind == "work"
            && self.requests + 3 < 30
            && self.tools + 2 < 60
            && matches!(error, FORMAT | SCOPE_EDIT | REFRESH | transport::UNSENT)
            && !self.attempts.iter().any(|old| {
                old.id != a.id
                    && old.task == a.task
                    && old.version == a.version
                    && old.error.as_deref() == Some(error)
            })
    }
}

/// Approved one-based inclusive ranges, always relative to the exact source bytes.
/// A local splice avoids having the model reproduce unrelated tests.
#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct EditWindow {
    pub digest: String,
    pub lines: Vec<[usize; 2]>,
}
impl EditWindow {
    fn segments<'a>(&self, source: &'a str) -> Result<Vec<&'a str>> {
        if self.lines.is_empty()
            || self.lines.len() > 32
            || workspace::hash(source.as_bytes())? != self.digest
        {
            return Err(SCOPE);
        }
        let mut offsets = vec![0];
        for line in source.split_inclusive('\n') {
            offsets.push(offsets.last().unwrap() + line.len());
        }
        let mut parts = Vec::new();
        let mut cursor = 0;
        for &[start, end] in &self.lines {
            if start == 0 || end < start || end >= offsets.len() || offsets[start - 1] < cursor {
                return Err(SCOPE);
            }
            parts.push(&source[cursor..offsets[start - 1]]);
            parts.push(&source[offsets[start - 1]..offsets[end]]);
            cursor = offsets[end];
        }
        parts.push(&source[cursor..]);
        Ok(parts)
    }

    pub(super) fn splice(&self, source: &str, changes: &[String]) -> Result<String> {
        if self.lines.len() != changes.len() {
            return Err(SCOPE_EDIT);
        }
        let parts = self.segments(source)?;
        let mut out = String::new();
        for (i, value) in changes.iter().enumerate() {
            if !value.is_empty() && parts[2 * i + 1].ends_with('\n') && !value.ends_with('\n') {
                return Err(SCOPE_EDIT);
            }
            out.push_str(parts[2 * i]);
            out.push_str(value);
        }
        out.push_str(parts.last().unwrap());
        Ok(out)
    }
}

impl ProjectRun {
    pub(super) fn edit_base<'a>(&'a self, t: &Task, opts: &live::Options) -> Result<&'a str> {
        let window = opts.edits.get(&t.spec.id).ok_or(SCOPE)?;
        let from_input = opts
            .materials
            .as_ref()
            .is_none_or(|m| m.get(&t.spec.id).is_some_and(|v| v.contains(&t.spec.path)));
        let input = self.input.files.get(&t.spec.path).filter(|_| from_input);
        // Use the frozen source even when business repair archives the first attempt.
        let source = input
            .or_else(|| {
                self.history
                    .iter()
                    .rev()
                    .map_while(|r| {
                        r.tasks.iter().find(|old| {
                            old.spec.id == t.spec.id
                                && old.spec.path == t.spec.path
                                && old.owner == t.owner
                                && old.spec.op == "write"
                        })
                    })
                    .filter_map(|old| old.result.as_ref())
                    .find(|v| workspace::hash(v.as_bytes()).ok().as_ref() == Some(&window.digest))
            })
            .ok_or(SCOPE)?;
        window.segments(source)?;
        Ok(source)
    }

    pub(super) fn validate_edits(&self, opts: &live::Options) -> Result<()> {
        for id in opts.edits.keys() {
            let t = self
                .tasks
                .iter()
                .find(|t| {
                    self.schema == 8
                        && &t.spec.id == id
                        && t.state != "done"
                        && t.spec.op == "write"
                })
                .ok_or(SCOPE)?;
            let base = self.edit_base(t, opts)?;
            if self.input.files.get(&t.spec.path).is_some() {
                if !opts
                    .materials
                    .as_ref()
                    .is_none_or(|m| m[id].contains(&t.spec.path))
                {
                    return Err(SCOPE);
                }
            } else if self
                .previous_for(t, opts)
                .and_then(|old| old.result.as_deref())
                != Some(base)
            {
                return Err(SCOPE);
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn v10_failure_context_keeps_assertion_and_totals() {
        let log = format!(
            "{}not ok 19 - 恢复\nExpected values\n+ 明天\n- 今天\n{}# fail 1",
            "ok - 测试通过\n".repeat(520),
            "more\n".repeat(600)
        );
        let detail = evidence(&log, 1200);
        assert!(
            detail.contains("not ok 19")
                && detail.contains("+ 明天")
                && detail.ends_with("# fail 1")
        );
        assert!(detail.chars().count() <= 1200);
        assert!(environment_error("Error: spawnSync node EPERM"));
        assert!(!environment_error("EPERM is not the expected string"));
    }
    #[test]
    fn v10_only_approved_lines_are_replaced() {
        let input = "一\r\n删\r\n三\r\n改\r\n五";
        let mut rule = EditWindow {
            digest: workspace::hash(input.as_bytes()).unwrap(),
            lines: vec![[2, 2], [4, 4]],
        };
        assert_eq!(
            rule.splice(input, &[String::new(), "四\n".into()]).unwrap(),
            "一\r\n三\r\n四\n五"
        );
        assert!(rule
            .splice(input, &["缺少换行".into(), "四\n".into()])
            .is_err());
        assert!(rule.splice("过期", &["".into(), "".into()]).is_err());
        for bad in [
            vec![[1, 3], [3, 4]],
            vec![[0, 1]],
            vec![[4, 3]],
            vec![[5, 6]],
            vec![],
        ] {
            rule.lines = bad;
            assert!(rule.segments(input).is_err())
        }
    }
}

/// Inform planning about host capabilities, without running candidate code or
/// sending local tool paths. The actual verifier always checks again.
pub(super) async fn environment() -> String {
    async fn tool(name: &str) -> bool {
        tokio::process::Command::new("/usr/bin/xcrun")
            .env_clear()
            .args(["--find", name])
            .kill_on_drop(true)
            .output()
            .await
            .is_ok_and(|o| o.status.success())
    }
    let (python, swift, guest) = tokio::join!(
        tool("python3"),
        tool("swiftc"),
        tokio::task::spawn_blocking(device::offline_guest)
    );
    let available = |ok| if ok { "已检测到" } else { "不可用" };
    format!(
        "Node {} · Python {} · Swift {} · 隔离设备环境 {}",
        available(transport::team_node().is_ok_and(|p| p.is_file())),
        available(python),
        available(swift),
        available(guest.unwrap_or(false))
    )
}
