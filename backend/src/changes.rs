// SPDX-License-Identifier: MPL-2.0
// Compare workspace state around a Pi turn. Never send these snapshots to Pi.
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    io::{Read, Write},
    os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt},
    path::{Path, PathBuf},
};
use uuid::Uuid;

#[derive(Default)]
struct Scan {
    entries: BTreeMap<String, (String, Option<String>, u32)>,
    partial: bool,
    skipped: BTreeSet<String>,
    count: usize,
    used: usize,
}

fn excluded(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    name.starts_with('.')
        || matches!(
            lower.as_str(),
            "node_modules"
                | "target"
                | "vendor"
                | "dist"
                | "build"
                | "deriveddata"
                | "pods"
                | "auth.json"
                | "id_rsa"
                | "id_ed25519"
        )
        || [
            "credential",
            "secret",
            "token",
            "password",
            "private_key",
            "keychain",
            "apikey",
            "api_key",
        ]
        .iter()
        .any(|x| lower.contains(x))
        || [
            ".key",
            ".p8",
            ".p12",
            ".pem",
            ".pfx",
            ".keystore",
            ".mobileprovision",
        ]
        .iter()
        .any(|ext| lower.ends_with(ext))
}

fn identity(path: &Path) -> Option<String> {
    let meta = fs::symlink_metadata(path).ok()?;
    meta.is_dir()
        .then(|| format!("{}:{}", meta.dev(), meta.ino()))
}
fn stamp(meta: &fs::Metadata) -> String {
    format!(
        "{}:{}:{}:{}:{}",
        meta.dev(),
        meta.ino(),
        meta.len(),
        meta.ctime(),
        meta.ctime_nsec()
    )
}
// Recheck both the path and file descriptor after reading. A later edit
// must never be displayed as the version that completed this turn.
fn read_text(path: &Path, version: &str, budget: usize) -> Option<String> {
    let file = fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)
        .ok()?;
    let meta = file.metadata().ok()?;
    if !meta.is_file()
        || meta.nlink() != 1
        || meta.len() > budget.min(524288) as u64
        || stamp(&meta) != version
        || path.canonicalize().ok()? != path
    {
        return None;
    }
    let mut text = String::new();
    (&file)
        .take(meta.len() + 1)
        .read_to_string(&mut text)
        .ok()?;
    (text.len() as u64 == meta.len()
        && !text.contains('\0')
        && stamp(&file.metadata().ok()?) == version
        && stamp(&fs::symlink_metadata(path).ok()?) == version
        && path.canonicalize().ok()? == path)
        .then_some(text)
}

impl Scan {
    fn visit(&mut self, root: &Path, dir: &Path, copy: bool, depth: u8) {
        if depth > 24 || dir.canonicalize().ok().as_deref() != Some(dir) {
            self.partial = true;
            return;
        }
        let Ok(entries) = fs::read_dir(dir) else {
            self.partial = true;
            return;
        };
        for entry in entries {
            if self.count >= 5000 {
                self.partial = true;
                break;
            }
            let Ok(entry) = entry else {
                self.partial = true;
                continue;
            };
            let path = entry.path();
            let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
                continue;
            };
            if excluded(&name) {
                continue;
            }
            self.count += 1;
            let Ok(meta) = fs::symlink_metadata(&path) else {
                self.partial = true;
                continue;
            };
            if meta.is_dir() {
                self.visit(root, &path, copy, depth + 1);
                continue;
            }
            let Some(relative) = path.strip_prefix(root).ok().and_then(Path::to_str) else {
                continue;
            };
            if !meta.is_file() || meta.nlink() != 1 {
                self.skipped.insert(relative.to_owned());
                continue;
            }
            let version = stamp(&meta);
            let mut original = None;
            if copy && meta.len() <= 524288 && self.used + meta.len() as usize <= 8 * 1024 * 1024 {
                original = read_text(&path, &version, 524288);
                if let Some(text) = &original {
                    self.used += text.len();
                }
            }
            self.entries.insert(
                relative.to_owned(),
                (version, original, meta.mode() & 0o777),
            );
        }
    }
}

pub struct Watch {
    folder: PathBuf,
    identity: String,
    output: PathBuf,
    marker: PathBuf,
    consent: Option<String>,
    before: Scan,
}

fn consent(marker: &Path, id: &str) -> Option<String> {
    let meta = marker.symlink_metadata().ok()?;
    if !safe_directory(marker.parent()?)
        || !meta.is_file()
        || meta.nlink() != 1
        || meta.len() != id.len() as u64
    {
        return None;
    }
    (fs::read_to_string(marker).ok()? == id).then(|| stamp(&meta))
}

impl Watch {
    pub fn begin(root: &Path, request: &Value) -> Option<Self> {
        let project = Uuid::parse_str(request["projectID"].as_str()?).ok()?;
        let reply = Uuid::parse_str(request["reply"].as_str()?).ok()?;
        if request["compact"] == true
            || request["mode"] == "chat"
            || request["policy"] == "disabled"
        {
            return None;
        }
        let folder = PathBuf::from(request["workspace"].as_str()?);
        if !folder.is_absolute() || folder.parent().is_none() || root.starts_with(&folder) {
            return None;
        }
        let identity = identity(&folder)?;
        let target = root.join("Changes").join(project.to_string());
        let marker = match request["worktreeID"].as_str() {
            Some(value) => target.join(format!("enabled-{}", Uuid::parse_str(value).ok()?)),
            None => target.join("enabled"),
        };
        let consent = consent(&marker, &identity);
        let output = target.join(format!("{reply}.json"));
        let mut before = Scan::default();
        before.visit(&folder, &folder, consent.is_some(), 0);
        Some(Self {
            folder,
            identity,
            marker,
            output,
            consent,
            before,
        })
    }

    pub fn finish(self) -> std::io::Result<()> {
        if identity(&self.folder).as_ref() != Some(&self.identity) {
            return Ok(());
        }
        let mut after = Scan::default();
        after.visit(&self.folder, &self.folder, false, 0);
        let partial = self.before.partial || after.partial;
        let copy = self.consent.is_some() && consent(&self.marker, &self.identity) == self.consent;
        let paths: BTreeSet<_> = self
            .before
            .entries
            .keys()
            .chain(after.entries.keys())
            .collect();
        // Reserve space for restores first. Before and after share a single 8 MiB cap.
        let retained: usize = self
            .before
            .entries
            .iter()
            .filter(|(path, old)| after.entries.get(*path).map(|e| &e.0) != Some(&old.0))
            .filter_map(|(_, old)| old.1.as_ref().map(String::len))
            .sum();
        let mut remaining = (8 * 1024 * 1024usize).saturating_sub(retained);
        let mut changes = vec![];
        for path in paths {
            if self.before.skipped.contains(path) || after.skipped.contains(path) {
                continue;
            }
            let old = self.before.entries.get(path);
            let new = after.entries.get(path);
            if old.map(|e| &e.0) == new.map(|e| &e.0) {
                continue;
            }
            let kind = if old.is_none() {
                "added"
            } else if new.is_none() {
                "deleted"
            } else {
                "modified"
            };
            let original = if copy && !partial {
                old.and_then(|e| e.1.as_ref())
            } else {
                None
            };
            let result = if copy && !partial && (old.is_none() || original.is_some()) {
                new.and_then(|entry| read_text(&self.folder.join(path), &entry.0, remaining))
            } else {
                None
            };
            remaining -= result.as_ref().map_or(0, String::len);
            changes.push(json!({"path":path,"kind":kind,"after":new.map(|e|&e.0),
                "mode":old.map(|e|e.2),"original":original,"result":result}));
        }
        if changes.is_empty() && !partial {
            return Ok(());
        }
        if copy && consent(&self.marker, &self.identity) != self.consent {
            return Ok(());
        }
        let dir = self.output.parent().unwrap();
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(dir)?;
        if !safe_directory(dir) {
            return Err(std::io::ErrorKind::PermissionDenied.into());
        }
        let mut file = tempfile::NamedTempFile::new_in(dir)?;
        serde_json::to_writer(
            &mut file,
            &json!({"identity":self.identity,"changes":changes,
            "copies":copy && !partial,"partial":partial}),
        )?;
        file.flush()?;
        file.persist(&self.output)?;
        Ok(())
    }
}

fn safe_directory(dir: &Path) -> bool {
    dir.parent()
        .is_some_and(|parent| parent.symlink_metadata().is_ok_and(|m| m.is_dir()))
        && dir.symlink_metadata().is_ok_and(|m| m.is_dir())
}

pub fn remove(root: &Path, project: Uuid, reply: Uuid) {
    let dir = root.join("Changes").join(project.to_string());
    if safe_directory(&dir) {
        let _ = fs::remove_file(dir.join(format!("{reply}.json")));
    }
}

// Keep unrelated files, even if they happen to be in our private directory.
pub fn remove_project(root: &Path, project: Uuid) -> std::io::Result<()> {
    let dir = root.join("Changes").join(project.to_string());
    if !dir.try_exists()? {
        return Ok(());
    }
    if !safe_directory(&dir) {
        return Err(std::io::ErrorKind::PermissionDenied.into());
    }
    for item in fs::read_dir(&dir)? {
        let item = item?;
        let name = item.file_name();
        let Some(name) = name.to_str() else { continue };
        if item.file_type()?.is_file()
            && (matches!(name, "enabled" | "actions.txt" | "templates.json")
                || name
                    .strip_prefix("enabled-")
                    .is_some_and(|id| Uuid::parse_str(id).is_ok())
                || name
                    .strip_suffix(".json")
                    .is_some_and(|id| Uuid::parse_str(id).is_ok()))
        {
            fs::remove_file(item.path())?;
        }
    }
    let _ = fs::remove_dir(dir);
    Ok(())
}
