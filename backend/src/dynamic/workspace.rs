// SPDX-License-Identifier: MPL-2.0
use super::super::team::workspace::{bounded, compile, git, link, tap_passed, PROFILE};
use super::*;
use std::{
    fs,
    io::Write,
    os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt},
    path::Path,
    process::Stdio,
};
use tokio::process::Command;

const BAD: &str = "只支持项目内的普通 UTF-8 文本。请检查相对路径、敏感文件、大小和符号链接。";
const CHANGED: &str = "项目基线或交付文件发生变化，请核对后重试。";
const CONFLICT: &str = "已有同名文件未授权为输入，或多个任务写入相同路径。";
pub(super) const ENV: &str = "该验证环境不可用，已保留候选。";
type Files = BTreeMap<String, String>;

#[derive(Clone, Serialize, Deserialize)]
pub(super) struct Input {
    pub directory: String,
    pub identity: String,
    pub base: String,
    pub(super) paths: Vec<String>,
    pub files: Files,
}
pub(super) fn path(name: &str) -> Result<()> {
    let lower = name.to_lowercase();
    if name.len() > 300
        || name.contains(['\\', ':'])
        || name.chars().any(char::is_control)
        || lower.split('/').any(|c| {
            c.is_empty()
                || c.starts_with(['.', '-'])
                || c.trim() != c
                || [
                    "node_modules",
                    "credentials",
                    "secrets",
                    "id_rsa",
                    "id_ed25519",
                    "auth.json",
                    "keychain",
                    "passwd",
                ]
                .iter()
                .any(|x| c.contains(x))
                || [".key", ".p12", ".pem", ".pfx", ".env"]
                    .iter()
                    .any(|x| c.ends_with(x))
        })
    {
        return Err(BAD);
    }
    Ok(())
}
fn read(root: &Path, name: &str) -> Result<String> {
    path(name)?;
    let file = root.join(name);
    let m = file.symlink_metadata().map_err(|_| BAD)?;
    if !m.is_file()
        || m.nlink() != 1
        || m.len() > 256000
        || file.canonicalize().map_err(|_| BAD)? != file
    {
        return Err(BAD);
    }
    let text = fs::read_to_string(file).map_err(|_| BAD)?;
    if text.contains('\0') || text.contains("PRIVATE KEY-----") {
        return Err(BAD);
    }
    Ok(text)
}
fn write(root: &Path, name: &str, value: &str) -> Result<()> {
    path(name)?;
    let mut parent = root.to_owned();
    let file = root.join(name);
    for component in Path::new(name).parent().ok_or(BAD)?.components() {
        parent.push(component);
        if !parent.try_exists().map_err(|_| BAD)? {
            fs::create_dir(&parent).map_err(|_| BAD)?
        }
        if parent.canonicalize().map_err(|_| BAD)? != parent {
            return Err(BAD);
        }
    }
    let mut fd = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o644)
        .custom_flags(libc::O_NOFOLLOW)
        .open(file)
        .map_err(|_| CONFLICT)?;
    fd.write_all(value.as_bytes())
        .and_then(|_| fd.set_permissions(fs::Permissions::from_mode(0o644)))
        .map_err(|_| BAD)
}
pub(super) fn digest(payload: &impl Serialize) -> Result<String> {
    hash(&serde_json::to_vec(payload).map_err(|_| BAD)?)
}
pub(super) fn hash(data: &[u8]) -> Result<String> {
    extern "C" {
        fn CC_SHA256(data: *const std::ffi::c_void, len: u32, out: *mut u8) -> *mut u8;
    }
    let mut hash = [0u8; 32];
    // CommonCrypto consumes the slice synchronously and writes exactly 32 bytes.
    unsafe {
        CC_SHA256(
            data.as_ptr().cast(),
            data.len().try_into().map_err(|_| BAD)?,
            hash.as_mut_ptr(),
        );
    }
    Ok(hash.iter().map(|b| format!("{b:02x}")).collect())
}
impl Input {
    pub fn new(directory: String, identity: String, paths: &[String]) -> Result<Self> {
        if directory.is_empty() && !paths.is_empty() {
            return Err(BAD);
        }
        for p in paths {
            path(p)?
        }
        Ok(Self {
            directory,
            identity,
            paths: paths.to_vec(),
            base: String::new(),
            files: Files::new(),
        })
    }
    pub async fn capture(&mut self) -> Result<()> {
        if self.directory.is_empty() {
            return Ok(());
        }
        if model::Project::fingerprint(&self.directory)? != self.identity {
            return Err(SCOPE);
        }
        let dir = Path::new(&self.directory);
        if dir
            .join(".git")
            .symlink_metadata()
            .is_ok_and(|m| m.is_dir())
        {
            self.base = git(dir, &["rev-parse", "--verify", "HEAD"])
                .await
                .unwrap_or_default()
                .trim()
                .into();
        }
        let mut bytes = 0;
        for p in &self.paths {
            let text = read(dir, p)?;
            bytes += text.len();
            if bytes > 44000 {
                return Err("选定材料超过 44 KB，请缩小范围。");
            }
            if !self.base.is_empty() {
                let committed = git(dir, &["show", &format!("{}:{p}", self.base)])
                    .await
                    .map_err(|_| CHANGED)?;
                if committed != text {
                    return Err("所选项目文件未提交或已更改。只支持读取基线版本。");
                }
            }
            self.files.insert(p.clone(), text);
        }
        Ok(())
    }
    pub async fn check(&self) -> Result<()> {
        let mut now = Self::new(self.directory.clone(), self.identity.clone(), &self.paths)?;
        now.capture().await?;
        if now.base != self.base || now.files != self.files {
            return Err(CHANGED);
        }
        Ok(())
    }
    pub fn validate_spec(&self, s: &Spec, used: &mut HashSet<String>) -> Result<()> {
        match s.op.as_str() {
            "content" if s.path.is_empty() && s.source.is_empty() => return Ok(()),
            "write" if !s.path.is_empty() && s.source.is_empty() => (),
            "delete" if self.files.contains_key(&s.path) && s.source.is_empty() => (),
            "rename"
                if !s.path.is_empty()
                    && self.files.contains_key(&s.source)
                    && !self.files.contains_key(&s.path) =>
            {
                ()
            }
            _ => return Err(BAD),
        }
        for p in [&s.path, &s.source].into_iter().filter(|p| !p.is_empty()) {
            path(p)?;
            let key = p.to_lowercase();
            if self
                .files
                .keys()
                .any(|other| other != p && other.to_lowercase() == key)
            {
                return Err(CONFLICT);
            }
            if used.iter().any(|other| {
                other.starts_with(&format!("{key}/")) || key.starts_with(&format!("{other}/"))
            }) || !used.insert(key)
            {
                return Err(CONFLICT);
            }
            if !self.directory.is_empty()
                && !self.files.contains_key(p)
                && Path::new(&self.directory)
                    .join(p)
                    .symlink_metadata()
                    .is_ok()
            {
                return Err(CONFLICT);
            }
        }
        Ok(())
    }
}
fn fresh(root: &Path, run: Uuid, sub: &str) -> Result<PathBuf> {
    let root = root.canonicalize().map_err(|_| BAD)?;
    let mut dir = root;
    for part in ["Projects", &run.to_string(), sub] {
        dir.push(part);
        if !dir.exists() {
            fs::create_dir(&dir).map_err(|_| BAD)?
        }
        if dir.canonicalize().map_err(|_| BAD)? != dir {
            return Err(BAD);
        }
    }
    Ok(dir.join(Uuid::new_v4().to_string()))
}
impl ProjectRun {
    pub(super) async fn deliver(
        &self,
        root: &Path,
        files: &Files,
        deleted: &[String],
        kind: &str,
    ) -> Result<String> {
        self.input.check().await?;
        let dir = fresh(root, self.id, kind)?;
        let folder = dir.to_str().ok_or(BAD)?.to_owned();
        let source = Path::new(&self.input.directory);
        if !self.input.directory.is_empty() && dir.starts_with(source) {
            return Err(BAD);
        }
        if self.input.base.is_empty() {
            fs::create_dir(&dir).map_err(|_| BAD)?;
        } else {
            git(
                source,
                &[
                    "worktree",
                    "add",
                    "--quiet",
                    "--detach",
                    &folder,
                    &self.input.base,
                ],
            )
            .await?;
        }
        if dir.canonicalize().map_err(|_| BAD)? != dir {
            return Err(BAD);
        }
        for p in files.keys().chain(deleted) {
            if let Some(original) = self.input.files.get(p) {
                if !self.input.base.is_empty() {
                    if read(&dir, p)? != *original {
                        return Err(CHANGED);
                    }
                    // Only a verified file in this fresh, unshared checkout can be replaced.
                    fs::remove_file(dir.join(p)).map_err(|_| BAD)?;
                }
            } else if !self.input.directory.is_empty() && source.join(p).symlink_metadata().is_ok()
            {
                return Err(CONFLICT);
            }
        }
        for (p, v) in files {
            write(&dir, p, v)?
        }
        Ok(folder)
    }
    pub(super) async fn assemble(&mut self, root: &Path) -> Result<()> {
        let mut files = Files::new();
        let mut deleted = vec![];
        self.validate_graph()?;
        for t in &self.tasks {
            if t.state != "done" {
                return Err(STALE);
            }
            let s = &t.spec;
            if s.op == "content" {
                continue;
            }
            let dir = Path::new(t.folder.as_ref().ok_or(STALE)?);
            if s.op != "delete" {
                let text = read(dir, &s.path)?;
                if Some(&text) != t.result.as_ref() {
                    return Err(CHANGED);
                }
                files.insert(s.path.clone(), text);
            }
            if s.op == "delete" {
                deleted.push(s.path.clone())
            }
            if s.op == "rename" {
                deleted.push(s.source.clone())
            }
        }
        if self.input.base.is_empty() && (!files.is_empty() || !deleted.is_empty()) {
            for (path, text) in &self.input.files {
                if !deleted.contains(path) {
                    files.entry(path.clone()).or_insert_with(|| text.clone());
                }
            }
        }
        let folder = if files.is_empty() && deleted.is_empty() {
            String::new()
        } else {
            self.deliver(root, &files, &deleted, "Candidates").await?
        };
        let identity = if folder.is_empty() {
            String::new()
        } else {
            model::Project::fingerprint(&folder)?
        };
        let mut c = Candidate {
            id: Uuid::new_v4(),
            plan: self.plan,
            folder,
            identity,
            files,
            digest: digest(&(&self.input.base, &self.tasks))?,
            command: String::new(),
            exit: None,
            log: String::new(),
            passed: None,
            review: None,
        };
        if !self.test.is_empty() {
            c.command = if self.schema == 8 && self.live.options.ios {
                "iOS 17 模拟器构建与链接 · 独立业务检查 · 设备交互需另行授权".into()
            } else if self.schema == 8 && self.test.ends_with("Checks.swift") {
                "隔离编译并执行 Swift 业务断言".into()
            } else if self.schema >= 7 && self.live.options.ios {
                format!("swift-frontend -emit-object -target {CPU}-apple-ios17.0-simulator（全部 Swift 源文件，排除 Checks.swift）")
            } else {
                command(&self.test)?.join(" ")
            }
        }
        self.candidates.push(c);
        self.verify().await?;
        self.phase = if self.test.is_empty() {
            "reviewing"
        } else {
            "verify"
        }
        .into();
        self.note(None, "已汇集并核对交付内容。");
        Ok(())
    }
    pub(super) async fn verify(&self) -> Result<()> {
        self.input.check().await?;
        self.validate_graph()?;
        let c = self
            .candidates
            .last()
            .filter(|c| c.plan == self.plan)
            .ok_or(STALE)?;
        if c.digest != digest(&(&self.input.base, &self.tasks))? {
            return Err(CHANGED);
        }
        if c.folder.is_empty() {
            return Ok(());
        }
        let dir = Path::new(&c.folder);
        if model::Project::fingerprint(&c.folder)? != c.identity {
            return Err(CHANGED);
        }
        let mut allowed = HashSet::new();
        for (p, v) in &c.files {
            if read(dir, p)? != *v
                || dir.join(p).metadata().map_err(|_| BAD)?.mode() & 0o7777 != 0o644
            {
                return Err(CHANGED);
            }
            allowed.insert(p.clone());
        }
        for t in &self.tasks {
            let p = match t.spec.op.as_str() {
                "delete" => &t.spec.path,
                "rename" => &t.spec.source,
                _ => continue,
            };
            if dir.join(p).symlink_metadata().is_ok() {
                return Err(CHANGED);
            }
            allowed.insert(p.clone());
        }
        if self.input.base.is_empty() {
            check_extra(dir, dir, &allowed)?
        } else {
            if git(dir, &["rev-parse", "HEAD"]).await?.trim() != self.input.base {
                return Err(CHANGED);
            }
            let status = git(
                dir,
                &[
                    "status",
                    "--no-renames",
                    "--porcelain=v1",
                    "--ignored",
                    "--untracked-files=all",
                    "-z",
                ],
            )
            .await?;
            for entry in status.split_terminator('\0') {
                if !["?? ", " M ", " D "].iter().any(|p| entry.starts_with(*p))
                    || !entry.get(3..).is_some_and(|p| allowed.contains(p))
                {
                    return Err(CHANGED);
                }
            }
        }
        Ok(())
    }
    pub(super) async fn run_test(&mut self) -> Result<()> {
        self.verify().await?;
        let c = self.candidates.last().ok_or(STALE)?;
        let mut files = self.input.files.clone();
        for t in &self.tasks {
            match t.spec.op.as_str() {
                "delete" => {
                    files.remove(&t.spec.path);
                }
                "rename" => {
                    files.remove(&t.spec.source);
                }
                _ => (),
            }
        }
        files.extend(c.files.clone());
        let (exit, log, passed) = sandbox(
            &self.test,
            &files,
            self.schema >= 7 && self.live.options.ios,
            self.schema == 8,
            false,
        )
        .await?;
        self.verify().await?;
        let c = self.candidates.last_mut().unwrap();
        c.exit = Some(exit);
        c.log = log;
        c.passed = Some(passed);
        self.phase = if passed { "reviewing" } else { "failed" }.into();
        self.note(
            None,
            if passed {
                "隔离验证通过。"
            } else {
                "验证未通过。请查看证据，并选择需要返工的任务。"
            },
        );
        Ok(())
    }
}
fn check_extra(root: &Path, dir: &Path, allowed: &HashSet<String>) -> Result<()> {
    for e in fs::read_dir(dir).map_err(|_| BAD)? {
        let p = e.map_err(|_| BAD)?.path();
        let ty = p.symlink_metadata().map_err(|_| BAD)?.file_type();
        if ty.is_dir() {
            check_extra(root, &p, allowed)?
        } else if !ty.is_file()
            || !allowed.contains(p.strip_prefix(root).map_err(|_| BAD)?.to_str().ok_or(BAD)?)
        {
            return Err(CHANGED);
        }
    }
    Ok(())
}
pub(super) fn command(file: &str) -> Result<Vec<String>> {
    path(file)?;
    let mut args = if file.ends_with(".test.mjs") || file.ends_with(".test.js") {
        vec![
            "node",
            "--test",
            "--test-isolation=none",
            "--test-reporter=tap",
        ]
    } else if file.ends_with(".py")
        && Path::new(file)
            .file_name()
            .unwrap()
            .to_string_lossy()
            .starts_with("test_")
    {
        vec![
            "python3", "-I", "-B", "-S", "-m", "unittest", "discover", "-s", ".", "-p",
        ]
    } else if file.ends_with(".swift") {
        vec!["swiftc", "-frontend", "-parse"]
    } else {
        return Err("验证入口不受支持。请改为人工审查或提供受支持的测试文件。");
    };
    if file.ends_with(".py") && file.contains('/') {
        return Err("Python 测试入口请置于根目录。");
    }
    args.push(file);
    Ok(args.iter().map(|s| s.to_string()).collect())
}
const CPU: &str = if cfg!(target_arch = "x86_64") {
    "x86_64"
} else {
    "arm64"
};

// Hosted macOS and machines with several SDKs use versioned Xcode names.
// Accept only the selected system toolchain, never an arbitrary developer path.
fn xcode_root(exe: &Path) -> Option<PathBuf> {
    let name = exe
        .strip_prefix("/Applications")
        .ok()?
        .iter()
        .next()?
        .to_str()?;
    if name != "Xcode.app" {
        let suffix = name.strip_prefix("Xcode_")?.strip_suffix(".app")?;
        if suffix.is_empty()
            || !suffix
                .split('.')
                .all(|s| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit()))
        {
            return None;
        }
    }
    let root = Path::new("/Applications").join(name);
    exe.starts_with(root.join("Contents/Developer"))
        .then_some(root)
}

pub(super) async fn sandbox(
    file: &str,
    files: &Files,
    ios: bool,
    link: bool,
    business: bool,
) -> Result<(i32, String, bool)> {
    let mut args = command(file)?;
    let python = file.ends_with(".py");
    let swift = file.ends_with(".swift");
    if python && link {
        args.push("-v".into());
    }
    let mut xcode = PathBuf::from("/Applications/Xcode.app");
    let exe = if python || swift {
        let out = Command::new("/usr/bin/xcrun")
            .env_clear()
            .args(["--find", &args[0]])
            .output()
            .await
            .map_err(|_| ENV)?;
        let p = PathBuf::from(String::from_utf8_lossy(&out.stdout).trim())
            .canonicalize()
            .map_err(|_| ENV)?;
        if !p.starts_with("/Library/Developer/CommandLineTools") {
            xcode = xcode_root(&p).ok_or(ENV)?;
        }
        // The Xcode python3 launcher spawns a second executable. Enter the
        // signed framework executable directly, keeping process-fork denied.
        if python {
            let framework = p.parent().and_then(Path::parent).ok_or(ENV)?;
            let binary = framework
                .join("Resources/Python.app/Contents/MacOS/Python")
                .canonicalize()
                .map_err(|_| ENV)?;
            if !binary.starts_with(framework) {
                return Err(ENV);
            }
            binary
        } else if ios || business {
            let frontend = p
                .with_file_name("swift-frontend")
                .canonicalize()
                .map_err(|_| ENV)?;
            if frontend.parent() != p.parent() {
                return Err(ENV);
            }
            frontend
        } else {
            p
        }
    } else {
        transport::team_node()?
    };
    let temp = tempfile::tempdir().map_err(|_| ENV)?;
    let dir = temp.path().canonicalize().map_err(|_| ENV)?;
    for (p, text) in files {
        write(&dir, p, text)?
    }
    let mut profile=format!("{PROFILE}\n(allow file-read-metadata file-test-existence (literal \"/Applications\") (literal \"/Applications/Xcode.app\") (literal \"/Applications/Xcode.app/Contents\") (literal \"/Library\") (literal \"/Library/Developer\"))\n(allow file-read* file-map-executable (subpath \"/Applications/Xcode.app/Contents/Developer\") (subpath \"/Library/Developer/CommandLineTools\"))");

    profile = profile.replace("/Applications/Xcode.app", xcode.to_str().ok_or(ENV)?);
    let developer = xcode.join("Contents/Developer");
    if ios || business {
        let sdk = Command::new("/usr/bin/xcrun")
            .env_clear()
            .args([
                "--sdk",
                if ios { "iphonesimulator" } else { "macosx" },
                "--show-sdk-path",
            ])
            .output()
            .await
            .map_err(|_| ENV)?;
        let sdk = PathBuf::from(String::from_utf8_lossy(&sdk.stdout).trim())
            .canonicalize()
            .map_err(|_| ENV)?;
        if !sdk.starts_with(developer.join(if ios {
            "Platforms/iPhoneSimulator.platform"
        } else {
            "Platforms/MacOSX.platform"
        })) {
            return Err(ENV);
        }
        let sdk_name = sdk.file_name().ok_or(ENV)?.to_string_lossy().into_owned();
        let build = tempfile::tempdir_in(&dir).map_err(|_| ENV)?.keep();
        profile.push_str("\n(allow file-write* (subpath (param \"BUILD\")))");
        args = [
            "swift-frontend",
            "-emit-object",
            "-parse-as-library",
            "-module-name",
            "GroupApp",
            "-sdk",
            sdk.to_str().ok_or(ENV)?,
            "-target",
            &format!(
                "{CPU}-apple-{}",
                if ios {
                    "ios17.0-simulator"
                } else {
                    "macosx14.0"
                }
            ),
            "-module-cache-path",
            build.to_str().ok_or(ENV)?,
            "-o",
        ]
        .iter()
        .map(|s| s.to_string())
        .collect();
        args.push(build.join("App.o").display().to_string());
        // Only the SDK's own SwiftUI macros. Never discover or execute
        // project plug-ins, spawn a compiler server or read package caches.
        let host = developer.join("Platforms/iPhoneOS.platform/Developer/usr/lib/swift/host");
        let server = host.join("libSwiftInProcPluginServer.dylib");
        let macros = host.join("plugins/libSwiftUIMacros.dylib");
        if ios && server.is_file() && macros.is_file() {
            for path in [&server, &macros] {
                if path.canonicalize().map_err(|_| ENV)? != *path {
                    return Err(ENV);
                }
            }
            args.extend([
                "-in-process-plugin-server-path".into(),
                server.display().to_string(),
                "-load-plugin-library".into(),
                macros.display().to_string(),
            ]);
        }
        args.extend(
            files
                .keys()
                .filter(|s| {
                    s.ends_with(".swift")
                        && (business || s.rsplit('/').next() != Some("Checks.swift"))
                })
                .map(|s| format!("./{s}")),
        );
        let mut cmd = Command::new("/usr/bin/sandbox-exec");
        cmd.arg("-D")
            .arg(format!("BUILD={}", build.display()))
            .env_clear()
            .env("TMPDIR", &build)
            .env("HOME", &dir)
            .env("LANG", "en_US.UTF-8")
            .current_dir(&dir)
            .arg("-D")
            .arg(format!("NODE={}", exe.display()))
            .arg("-D")
            .arg(format!("WORK={}", dir.display()))
            .args(["-p", &profile])
            .arg(&exe)
            .args(&args[1..])
            .kill_on_drop(true)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        let (exit, log) = compile(cmd, &dir).await.map_err(|_| ENV)?;
        let artifact = fs::read(build.join("App.o")).unwrap_or_default();
        if exit != 0
            && (!log.contains(".swift:")
                || log.contains("plugin for module")
                || log.contains("failed to load plugin")
                || log.contains("could not build module"))
        {
            return Err(ENV);
        }
        let passed = exit == 0 && !artifact.is_empty();
        if passed && link {
            return link_object(&dir, &build, &profile, &sdk, &developer, ios).await;
        }
        return Ok((
            exit,
            format!(
                "{sdk_name} · {}\n{log}",
                if passed {
                    hash(&artifact)?
                } else {
                    "无目标文件".into()
                }
            ),
            passed,
        ));
    }
    let mut cmd = Command::new("/usr/bin/sandbox-exec");
    cmd.env_clear()
        .current_dir(&dir)
        .env("HOME", &dir)
        .env("LANG", "en_US.UTF-8")
        .arg("-D")
        .arg(format!("NODE={}", exe.display()))
        .arg("-D")
        .arg(format!("WORK={}", dir.display()))
        .args(["-p", &profile])
        .arg(&exe)
        .args(&args[1..])
        .kill_on_drop(true)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let (exit, log) = bounded(cmd, &dir).await?;
    let passed = exit == 0
        && if python {
            log.lines()
                .any(|l| l.starts_with("Ran ") && !l.starts_with("Ran 0 "))
                && log.trim_end().ends_with("OK")
        } else if swift {
            true
        } else {
            tap_passed(exit, &log)
                && log.lines().any(|l| l == "# skipped 0")
                && log.lines().any(|l| l == "# todo 0")
        };
    Ok((exit, log, passed))
}

// The compiler, linker and executable run under separate profiles. Never
// evaluate a project file, package manifest, plug-in or user build command.
async fn link_object(
    dir: &Path,
    build: &Path,
    profile: &str,
    sdk: &Path,
    developer: &Path,
    ios: bool,
) -> Result<(i32, String, bool)> {
    let ld = developer.join("Toolchains/XcodeDefault.xctoolchain/usr/bin/ld");
    if ld.canonicalize().map_err(|_| ENV)? != ld {
        return Err(ENV);
    }
    let app = build.join("Executable");
    let isolated = |exe: &Path, policy: &str| {
        let mut cmd = Command::new("/usr/bin/sandbox-exec");
        cmd.env_clear()
            .current_dir(dir)
            .env("HOME", dir)
            .env("TMPDIR", build)
            .env("LANG", "en_US.UTF-8")
            .arg("-D")
            .arg(format!("WORK={}", dir.display()))
            .arg("-D")
            .arg(format!("BUILD={}", build.display()))
            .arg("-D")
            .arg(format!("NODE={}", exe.display()))
            .args(["-p", policy])
            .arg(exe)
            .kill_on_drop(true)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        cmd
    };
    let mut cmd = isolated(&ld, profile);
    let (platform, minimum) = if ios {
        ("ios-simulator", "17.0")
    } else {
        ("macos", "14.0")
    };
    cmd.args([
        "-arch",
        CPU,
        "-platform_version",
        platform,
        minimum,
        minimum,
        "-syslibroot",
    ])
    .arg(sdk)
    .arg("-L")
    .arg(sdk.join("usr/lib/swift"))
    .args([
        "-lSystem",
        "-lswiftCore",
        "-lobjc",
        "-rpath",
        "/usr/lib/swift",
        "-o",
    ])
    .arg(&app)
    .arg(build.join("App.o"));
    if ios {
        let clang = ld
            .parent()
            .and_then(Path::parent)
            .ok_or(ENV)?
            .join("lib/clang");
        let rt = fs::read_dir(&clang)
            .map_err(|_| ENV)?
            .flatten()
            .filter_map(|entry| {
                let version = entry.file_name().to_str()?.parse::<u32>().ok()?;
                let lib = entry.path().join("lib/darwin/libclang_rt.iossim.a");
                (lib.canonicalize().ok()? == lib).then_some((version, lib))
            })
            .max()
            .ok_or(ENV)?;
        cmd.arg(rt.1);
    }
    let (exit, log) = link(cmd, dir).await.map_err(|_| ENV)?;
    if exit != 0 {
        if log.contains("Undefined symbols") || log.contains("duplicate symbol") {
            return Ok((exit, log, false));
        }
        #[cfg(test)]
        eprintln!("link: {}", log.chars().take(600).collect::<String>());
        return Err(ENV);
    }
    let bytes = fs::read(&app).map_err(|_| ENV)?;
    if bytes.len() < 32 {
        return Err(ENV);
    }
    let fingerprint = hash(&bytes)?;
    if ios {
        return Ok((0, format!("iOS 模拟器目标已链接 · {fingerprint}"), true));
    }
    let (code, output) = bounded(isolated(&app, PROFILE), dir)
        .await
        .map_err(|_| ENV)?;
    Ok((code, output, code == 0))
}

#[cfg(test)]
mod swift_tests {
    use super::*;
    #[test]
    fn xcode_locations_are_narrow() {
        for name in ["Xcode", "Xcode_26.4.1"] {
            assert!(xcode_root(Path::new(&format!(
                "/Applications/{name}.app/Contents/Developer/usr/bin/swift"
            )))
            .is_some());
        }
        for p in [
            "/tmp/Xcode.app/Contents/Developer",
            "/Applications/Xcode_.app/Contents/Developer",
            "/Applications/Xcode_1a.app/Contents/Developer",
            "/Applications/Xcode.app/Contents/Other",
        ] {
            assert!(xcode_root(Path::new(p)).is_none());
        }
    }
    #[test]
    #[ignore = "Xcode and sandbox"]
    fn isolated_swift_link_and_run() {
        let rt = tokio::runtime::Runtime::new().unwrap();
        let f = Files::from([(
            "Checks.swift".into(),
            "import Foundation\n@main struct Suite { static func main(){print(\"通过：对账\")}}"
                .into(),
        )]);
        let (exit, log, passed) = rt
            .block_on(sandbox("Checks.swift", &f, false, true, true))
            .unwrap();
        assert!(exit == 0 && passed && log.contains("通过：对账"), "{log}");
        let f=Files::from([("Home.swift".into(),"import SwiftUI\n@main struct TestApp:App{var body:some Scene{WindowGroup{Text(\"账本\")}}}".into())]);
        let (exit, log, passed) = rt
            .block_on(sandbox("Home.swift", &f, true, true, false))
            .unwrap();
        assert!(exit == 0 && passed, "{log}");
    }
}
