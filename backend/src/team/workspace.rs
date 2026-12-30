// SPDX-License-Identifier: MPL-2.0
use super::*;
use std::{
    fs,
    io::Write,
    os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt},
    path::Path,
    process::Stdio,
};
use tokio::{
    io::AsyncReadExt,
    process::Command,
    time::{timeout, Duration},
};

const DRIFT: &str = "基线、工作树或文件清单已变化。请查看候选并重新发起协作。";
const GIT: &str = "无法准备工作树。请检查主仓库、磁盘和目录权限。";
const ISOLATION: &str = "测试隔离不可用或输出异常，已保留候选。";
pub(super) const FILES: [&str; 3] = ["index.html", "app.js", "timer.test.mjs"];
const TEST: &str = "node --test --test-isolation=none --test-reporter=tap timer.test.mjs";

#[derive(Clone, Serialize, Deserialize)]
pub struct Tree {
    pub directory: String,
    identity: String,
    branch: String,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Evidence {
    command: String,
    version: String,
    exit: i32,
    log: String,
    pub passed: bool,
}

pub(in crate::groups) async fn git(path: &Path, args: &[&str]) -> Result<String> {
    let out = Command::new("/usr/bin/git")
        .current_dir(path)
        .env_clear()
        .env("PATH", "/usr/bin:/bin")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .args([
            "--no-optional-locks",
            "-c",
            "core.hooksPath=/dev/null",
            "-c",
            "core.fsmonitor=false",
            "-c",
            "core.untrackedCache=false",
        ])
        .args(args)
        .stdin(Stdio::null())
        .kill_on_drop(true)
        .output()
        .await
        .map_err(|_| GIT)?;
    if !out.status.success() {
        return Err(GIT);
    }
    String::from_utf8(out.stdout).map_err(|_| GIT)
}

pub(super) async fn baseline(t: &Team) -> Result<String> {
    let dir = Path::new(&t.directory);
    if model::Project::fingerprint(&t.directory)? != t.identity
        || !dir
            .join(".git")
            .symlink_metadata()
            .is_ok_and(|m| m.is_dir())
        || git(dir, &["rev-parse", "--show-toplevel"])
            .await?
            .trim_end()
            != t.directory
    {
        return Err(DRIFT);
    }
    let base = git(dir, &["rev-parse", "--verify", "HEAD"])
        .await
        .map_err(|_| "请先给项目创建初始提交。")?
        .trim()
        .to_owned();
    if !t.base.is_empty() && base != t.base {
        return Err(DRIFT);
    }
    if !git(
        dir,
        &[
            "ls-tree",
            "--name-only",
            &base,
            "--",
            "index.html",
            "app.js",
            "timer.test.mjs",
        ],
    )
    .await?
    .is_empty()
        || FILES
            .iter()
            .any(|name| dir.join(name).symlink_metadata().is_ok())
    {
        return Err("试用版仅新增三个文件，请使用没有同名文件的 Git 项目。");
    }
    Ok(base)
}

fn write_new(dir: &Path, name: &str, text: &str) -> Result<()> {
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o644)
        .custom_flags(libc::O_NOFOLLOW)
        .open(dir.join(name))
        .map_err(|_| GIT)?;
    file.write_all(text.as_bytes())
        .and_then(|_| file.set_permissions(fs::Permissions::from_mode(0o644)))
        .map_err(|_| GIT)
}

impl Tree {
    pub async fn prepare(
        root: &Path,
        t: &Team,
        label: &str,
        files: &[(usize, &str)],
    ) -> Result<Self> {
        baseline(t).await?;
        let branch = format!("mowen/{}/{label}-{}", t.id, Uuid::new_v4());
        let folder = root
            .canonicalize()
            .map_err(|_| GIT)?
            .join("TeamWorktrees")
            .join(&branch);
        let parent = folder.parent().ok_or(GIT)?;
        fs::create_dir_all(parent).map_err(|_| GIT)?;
        if parent.canonicalize().map_err(|_| GIT)? != parent || folder.starts_with(&t.directory) {
            return Err(GIT);
        }
        let directory = folder.to_str().ok_or(GIT)?.to_string();
        git(
            Path::new(&t.directory),
            &[
                "worktree", "add", "--quiet", "-b", &branch, &directory, &t.base,
            ],
        )
        .await?;
        let identity = model::Project::fingerprint(&directory)?;
        let tree = Tree {
            directory,
            identity,
            branch,
        };
        for &(i, text) in files {
            write_new(&folder, FILES[i], text)?
        }
        tree.verify(t, files).await?;
        Ok(tree)
    }

    pub async fn verify(&self, t: &Team, files: &[(usize, &str)]) -> Result<()> {
        let dir = Path::new(&self.directory);
        if model::Project::fingerprint(&self.directory)? != self.identity
            || !dir
                .join(".git")
                .symlink_metadata()
                .is_ok_and(|m| m.is_file())
            || git(dir, &["rev-parse", "HEAD"]).await?.trim() != t.base
            || git(dir, &["branch", "--show-current"]).await?.trim() != self.branch
        {
            return Err(DRIFT);
        }
        let status = git(
            dir,
            &[
                "status",
                "--porcelain=v1",
                "--ignored",
                "--untracked-files=all",
                "-z",
            ],
        )
        .await?;
        let mut actual = status.split_terminator('\0').collect::<Vec<_>>();
        let mut expected = vec![];
        for &(i, text) in files {
            let file = dir.join(FILES[i]);
            let meta = file.symlink_metadata().map_err(|_| DRIFT)?;
            if !meta.is_file()
                || meta.nlink() != 1
                || meta.mode() & 0o7777 != 0o644
                || meta.len() != text.len() as u64
                || fs::read_to_string(&file).map_err(|_| DRIFT)? != text
            {
                return Err(DRIFT);
            }
            expected.push(format!("?? {}", FILES[i]));
        }
        expected.sort();
        actual.sort();
        if actual != expected {
            return Err(DRIFT);
        }
        Ok(())
    }
}

pub(super) async fn digest(t: &Team, files: &[(usize, &str)]) -> Result<String> {
    let mut manifest = tempfile::NamedTempFile::new().map_err(|_| GIT)?;
    for &(i, text) in files {
        write!(manifest, "100644 {} {}\0{}", FILES[i], text.len(), text).map_err(|_| GIT)?;
    }
    Ok(git(
        Path::new(&t.directory),
        &[
            "hash-object",
            "--no-filters",
            manifest.path().to_str().ok_or(GIT)?,
        ],
    )
    .await?
    .trim()
    .into())
}

// Test a byte-identical copy with no repository metadata, user environment,
// write grant, network, fork or access to the agent directory.
pub(in crate::groups) const PROFILE: &str = r#"(version 1)
(deny default)
(allow process-exec (literal (param "NODE")))
(allow sysctl-read)
(allow file-read-metadata file-test-existence (literal "/private") (literal "/private/var") (subpath "/private/var/folders"))
(allow process-info* signal (target same-sandbox))
(allow file-read* file-map-executable
    (literal (param "NODE")) (subpath (param "WORK"))
    (literal "/") (subpath "/usr/lib") (subpath "/usr/share")
    (subpath "/System/Library") (subpath "/System/Volumes/Preboot") (subpath "/Library/Apple")
    (subpath "/private/var/db/dyld") (subpath "/private/var/db/timezone")
    (literal "/private/etc/localtime") (literal "/dev/null") (literal "/dev/random") (literal "/dev/urandom"))
(allow file-write-data (literal "/dev/null"))"#;

pub(super) async fn test(files: &[(usize, &str)]) -> Result<Evidence> {
    let node = transport::team_node()?;
    let version = Command::new(&node)
        .env_clear()
        .arg("--version")
        .kill_on_drop(true)
        .output()
        .await
        .map_err(|_| ISOLATION)?;
    let version = String::from_utf8_lossy(&version.stdout).trim().to_owned();
    let temp = tempfile::tempdir().map_err(|_| ISOLATION)?;
    let dir = temp.path().canonicalize().map_err(|_| ISOLATION)?;
    for &(i, text) in files {
        write_new(&dir, FILES[i], text)?
    }
    let mut cmd = Command::new("/usr/bin/sandbox-exec");
    cmd.env_clear()
        .current_dir(&dir)
        .env("HOME", &dir)
        .arg("-D")
        .arg(format!("NODE={}", node.display()))
        .arg("-D")
        .arg(format!("WORK={}", dir.display()))
        .args(["-p", PROFILE])
        .arg(&node)
        .args(TEST.split_whitespace().skip(1))
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);
    let (exit, log) = bounded(cmd, &dir).await?;
    let tap = &log;
    if !tap.starts_with("TAP version") {
        return Err(ISOLATION);
    }
    let passed = tap_passed(exit, tap);
    Ok(Evidence {
        command: TEST.into(),
        version,
        log,
        exit,
        passed,
    })
}

pub(in crate::groups) async fn bounded(cmd: Command, dir: &Path) -> Result<(i32, String)> {
    run_limited(cmd, dir, 12, 20).await
}

// Cold SDK module builds can exceed two minutes on Intel hosts. Do not
// extend the time available to the linker or the candidate executable.
fn compiler_limits(intel: bool) -> (libc::rlim_t, u64) {
    if intel {
        (240, 360)
    } else {
        (90, 120)
    }
}

pub(in crate::groups) async fn compile(cmd: Command, dir: &Path) -> Result<(i32, String)> {
    let (cpu, wall) = compiler_limits(cfg!(target_arch = "x86_64"));
    run_limited(cmd, dir, cpu, wall).await
}

pub(in crate::groups) async fn link(cmd: Command, dir: &Path) -> Result<(i32, String)> {
    run_limited(cmd, dir, 90, 120).await
}

#[test]
fn cold_sdk_budget_fits_within_the_step_deadline() {
    assert_eq!(compiler_limits(false), (90, 120));
    let (cpu, wall) = compiler_limits(true);
    assert!(cpu > 120 && cpu < wall);
    assert!(wall + 120 + 20 < 600);
}
async fn run_limited(
    mut cmd: Command,
    dir: &Path,
    cpu: libc::rlim_t,
    seconds: u64,
) -> Result<(i32, String)> {
    unsafe {
        cmd.pre_exec(move || {
            let limit = libc::rlimit {
                rlim_cur: cpu,
                rlim_max: cpu,
            };
            if libc::setrlimit(libc::RLIMIT_CPU, &limit) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
    let mut child = cmd.spawn().map_err(|_| ISOLATION)?;
    let mut stdout = child.stdout.take().ok_or(ISOLATION)?.take(65536);
    let mut stderr = child.stderr.take().ok_or(ISOLATION)?.take(65536);
    let (mut out, mut err) = (vec![], vec![]);
    let (status, _, _) = timeout(Duration::from_secs(seconds), async {
        tokio::try_join!(
            child.wait(),
            stdout.read_to_end(&mut out),
            stderr.read_to_end(&mut err)
        )
    })
    .await
    .map_err(|_| "测试超时。")?
    .map_err(|_| ISOLATION)?;
    if out.len() >= 65536 || err.len() >= 65536 {
        return Err(ISOLATION);
    }
    let tap = String::from_utf8_lossy(&out);
    let log = format!("{}{}", tap, String::from_utf8_lossy(&err))
        .replace(dir.to_string_lossy().as_ref(), "<sandbox>");
    let exit = status.code().ok_or(ISOLATION)?;
    Ok((exit, log))
}
pub(in crate::groups) fn tap_passed(exit: i32, tap: &str) -> bool {
    exit == 0
        && tap.lines().any(|l| l == "# fail 0")
        && tap.lines().any(|l| {
            l.strip_prefix("# pass ")
                .and_then(|s| s.parse::<u32>().ok())
                .is_some_and(|n| n > 0)
        })
}

impl Evidence {
    pub fn report(&self) -> String {
        format!(
            "{} 退出码 {}\n{}",
            self.command,
            self.exit,
            self.log.chars().take(3500).collect::<String>()
        )
    }
}

#[tokio::test]
#[ignore = "Requires embedded Node and macOS sandbox"]
async fn team_sandbox_denies_external_data_write_network_and_process() {
    let sample = tempfile::NamedTempFile::new().unwrap();
    let script = format!(
        r#"
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import cp from 'node:child_process';
import net from 'node:net';
test('isolated', async () => {{
    assert.throws(() => fs.readFileSync({}));
    assert.throws(() => fs.writeFileSync('new-file','data'));
    assert.equal(process.env.PI_CODING_AGENT_DIR, undefined);
    assert.ok(cp.spawnSync('/usr/bin/true').error);
    const err = await new Promise(resolve => net.connect(1,'127.0.0.1').on('error',resolve));
    assert.ok(['EPERM','EACCES'].includes(err.code));
}});"#,
        json!(sample.path())
    );
    let evidence = test(&[(2, script.as_str())]).await.unwrap();
    assert!(evidence.passed, "{}", evidence.log);
}
