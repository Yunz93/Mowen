// SPDX-License-Identifier: MPL-2.0
// One durable transaction per change. The old JSON is read only during migration.
use crate::model::{Library, Message, Result, CORRUPT, WRITE};
use base64::{engine::general_purpose::STANDARD, Engine};
use rusqlite::{params, Connection};
use serde_json::json;
use std::{
    collections::HashSet,
    fs,
    os::unix::fs::{DirBuilderExt, OpenOptionsExt},
    path::Path,
};
use uuid::Uuid;

fn connect(path: &Path) -> Result<Connection> {
    let dir = path.parent().ok_or(WRITE)?;
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(dir)
        .map_err(|_| WRITE)?;
    fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .custom_flags(libc::O_NOFOLLOW)
        .mode(0o600)
        .open(path)
        .map_err(|_| WRITE)?;
    let db = Connection::open(path).map_err(|_| WRITE)?;
    db.busy_timeout(std::time::Duration::from_millis(150))
        .map_err(|_| WRITE)?;
    Ok(db)
}

pub fn load(path: &Path, initial: Library) -> Result<(Library, bool)> {
    let legacy = path.with_file_name("chats.json");
    if !path.try_exists().map_err(|_| CORRUPT)? {
        return Ok((Library::load(&legacy, initial)?, false));
    }
    let db = connect(path)?;
    if !db.table_exists(None, "state").map_err(|_| CORRUPT)? {
        // An interrupted first transaction can leave an empty database.
        if db
            .query_row("SELECT count(*) FROM sqlite_master", [], |r| {
                r.get::<_, i64>(0)
            })
            .map_err(|_| CORRUPT)?
            != 0
        {
            return Err(CORRUPT);
        }
        return Ok((Library::load(&legacy, initial)?, false));
    }
    let (header, selected): (String, String) = db
        .query_row("SELECT header,selected FROM state WHERE id=1", [], |r| {
            Ok((r.get(0)?, r.get(1)?))
        })
        .map_err(|_| CORRUPT)?;
    let mut lib: Library = serde_json::from_str(&header).map_err(|_| CORRUPT)?;
    lib.selected = Uuid::parse_str(&selected).map_err(|_| CORRUPT)?;
    let mut query = db
        .prepare("SELECT body FROM messages WHERE chat=? ORDER BY pos")
        .map_err(|_| CORRUPT)?;
    let mut images = db
        .prepare("SELECT bytes FROM images WHERE chat=? AND msg=? ORDER BY pos")
        .map_err(|_| CORRUPT)?;
    for chat in &mut lib.chats {
        let id = chat.id.to_string();
        if let Some(group) = &mut chat.group {
            let mut turns = db
                .prepare("SELECT body FROM group_turns WHERE chat=? ORDER BY pos")
                .map_err(|_| CORRUPT)?;
            let mut rows = turns.query([&id]).map_err(|_| CORRUPT)?;
            while let Some(row) = rows.next().map_err(|_| CORRUPT)? {
                group.turns.push(
                    serde_json::from_slice(&row.get::<_, Vec<u8>>(0).map_err(|_| CORRUPT)?)
                        .map_err(|_| CORRUPT)?,
                );
            }
        }
        let mut rows = query.query([&id]).map_err(|_| CORRUPT)?;
        while let Some(row) = rows.next().map_err(|_| CORRUPT)? {
            let mut msg: Message =
                serde_json::from_slice(&row.get::<_, Vec<u8>>(0).map_err(|_| CORRUPT)?)
                    .map_err(|_| CORRUPT)?;
            let mut blobs = images
                .query(params![id, msg.id.to_string()])
                .map_err(|_| CORRUPT)?;
            while let Some(blob) = blobs.next().map_err(|_| CORRUPT)? {
                msg.images
                    .push(STANDARD.encode(blob.get::<_, Vec<u8>>(0).map_err(|_| CORRUPT)?));
            }
            chat.messages.push(msg);
        }
    }
    Ok((lib.validate()?, true))
}

pub fn select(path: &Path, id: Uuid) -> Result<()> {
    let db = connect(path)?;
    match db.execute("UPDATE state SET selected=? WHERE id=1", [id.to_string()]) {
        Ok(1) => Ok(()),
        _ => Err(WRITE),
    }
}

pub fn save(
    path: &Path,
    library: &mut Library,
    changed: Option<&HashSet<Uuid>>,
    deleted: &[Uuid],
) -> Result<()> {
    let mut db = connect(path)?;
    let tx = db.transaction().map_err(|_| WRITE)?;
    tx.execute_batch("CREATE TABLE IF NOT EXISTS state(id INTEGER PRIMARY KEY,header TEXT NOT NULL,selected TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS messages(chat TEXT,pos INTEGER,msg TEXT,body BLOB,PRIMARY KEY(chat,pos));
        CREATE TABLE IF NOT EXISTS group_turns(chat TEXT,pos INTEGER,body BLOB,PRIMARY KEY(chat,pos));
        CREATE TABLE IF NOT EXISTS images(chat TEXT,msg TEXT,pos INTEGER,bytes BLOB,PRIMARY KEY(chat,msg,pos));").map_err(|_|WRITE)?;
    // Serialize the small header directly, without building and cloning a JSON tree.
    let bodies: Vec<_> = library
        .chats
        .iter_mut()
        .map(|c| {
            (
                std::mem::take(&mut c.messages),
                c.group.as_mut().map(|g| std::mem::take(&mut g.turns)),
            )
        })
        .collect();
    let header = serde_json::to_string(&library);
    for (chat, (body, turns)) in library.chats.iter_mut().zip(bodies) {
        chat.messages = body;
        if let (Some(g), Some(t)) = (&mut chat.group, turns) {
            g.turns = t;
        }
    }
    let header = header.map_err(|_| WRITE)?;
    tx.execute(
        "INSERT OR REPLACE INTO state VALUES(1,?,?)",
        params![header, library.selected.to_string()],
    )
    .map_err(|_| WRITE)?;
    if changed.is_none() {
        tx.execute_batch("DELETE FROM messages;DELETE FROM images;DELETE FROM group_turns;")
            .map_err(|_| WRITE)?;
    } else {
        for id in deleted {
            for table in ["messages", "images", "group_turns"] {
                tx.execute(
                    &format!("DELETE FROM {table} WHERE chat=?"),
                    [id.to_string()],
                )
                .map_err(|_| WRITE)?;
            }
        }
    }
    for chat in &library.chats {
        if changed.is_some_and(|ids| !ids.contains(&chat.id)) {
            continue;
        }
        let id = chat.id.to_string();
        if let Some(g) = &chat.group {
            let start = if changed.is_none() {
                0
            } else {
                g.turns.len().saturating_sub(2)
            };
            for (pos, turn) in g.turns.iter().enumerate().skip(start) {
                let body = serde_json::to_vec(turn).map_err(|_| WRITE)?;
                tx.execute(
                    "INSERT OR REPLACE INTO group_turns VALUES(?,?,?)",
                    params![id, pos as i64, body],
                )
                .map_err(|_| WRITE)?;
            }
            continue;
        }
        // Only the latest prompt/reply pair is mutable. A fork has no rows yet.
        let count = tx
            .query_row("SELECT MAX(pos) FROM messages WHERE chat=?", [&id], |r| {
                r.get::<_, Option<i64>>(0)
            })
            .map_err(|_| WRITE)?
            .map_or(0, |v| v as usize + 1);
        let start = count
            .saturating_sub(2)
            .min(chat.messages.len().saturating_sub(2));
        tx.execute("DELETE FROM images WHERE chat=?1 AND msg IN (SELECT msg FROM messages WHERE chat=?1 AND pos>=?2)",params![id,start as i64]).map_err(|_|WRITE)?;
        tx.execute(
            "DELETE FROM messages WHERE chat=? AND pos>=?",
            params![id, start as i64],
        )
        .map_err(|_| WRITE)?;
        for (pos, msg) in chat.messages.iter().enumerate().skip(start) {
            let key = msg.id.to_string();
            let body = json!({"id":msg.id,"role":msg.role,"text":msg.text,"steps":msg.steps,"images":[],"files":msg.files,"interrupted":msg.interrupted,"model":msg.model,"botName":msg.bot_name});
            tx.execute(
                "INSERT INTO messages VALUES(?,?,?,?)",
                params![id, pos as i64, key, body.to_string().as_bytes()],
            )
            .map_err(|_| WRITE)?;
            for (i, image) in msg.images.iter().enumerate() {
                tx.execute(
                    "INSERT INTO images VALUES(?,?,?,?)",
                    params![
                        id,
                        key,
                        i as i64,
                        STANDARD.decode(image).map_err(|_| WRITE)?
                    ],
                )
                .map_err(|_| WRITE)?;
            }
        }
    }
    tx.commit().map_err(|_| WRITE)
}
