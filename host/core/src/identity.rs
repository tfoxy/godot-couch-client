//! The host's identifier: picked at random once per installation and kept in `couch-host.json`
//! in the mod's settings folder. It comes from nothing about the hardware or an account.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::Path;
use std::sync::OnceLock;

use serde_json::{json, Value};

use crate::codec;

const FILE: &str = "couch-host.json";
/// The file the library writes is far smaller than this.
const MAX_BYTES: u64 = 4096;

/// The identifier of every folder that cannot be written, until the process ends.
static FOR_THIS_PROCESS: OnceLock<String> = OnceLock::new();

/// The identifier kept in `folder`. A missing, unreadable or malformed file is replaced. When it
/// cannot be, the identifier lasts for this process only. `None` when the system gives no random
/// bytes.
pub(crate) fn load(folder: &Path) -> Option<String> {
    let file = folder.join(FILE);
    if let Some(id) = read(&file) {
        return Some(id);
    }
    let id = random()?;
    match replace(folder, &file, &id) {
        // Another game that shares the folder may have put its own there instead.
        Ok(()) => read(&file).or(Some(id)),
        Err(_) => Some(FOR_THIS_PROCESS.get_or_init(|| id).clone()),
    }
}

fn read(file: &Path) -> Option<String> {
    // Opening a pipe would block.
    if !fs::metadata(file).ok()?.is_file() {
        return None;
    }
    let mut text = String::new();
    // One byte past the limit shows that there is more.
    File::open(file)
        .ok()?
        .take(MAX_BYTES + 1)
        .read_to_string(&mut text)
        .ok()?;
    if text.len() as u64 > MAX_BYTES {
        return None;
    }
    let kept: Value = serde_json::from_str(&text).ok()?;
    codec::id(kept.get("id")).map(str::to_owned)
}

fn random() -> Option<String> {
    let mut bytes = [0u8; 16];
    getrandom::fill(&mut bytes).ok()?;
    Some(bytes.iter().map(|byte| format!("{byte:02x}")).collect())
}

/// Writes the file under another name first, so that a reader never sees half of it, and then
/// puts it in place. A good file that another game made meanwhile is left as it is.
fn replace(folder: &Path, file: &Path, id: &str) -> io::Result<()> {
    fs::create_dir_all(folder)?;
    let temporary = folder.join(format!("{FILE}.{id}.tmp"));
    let written = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temporary)
        .and_then(|mut out| {
            out.write_all(json!({ "id": id }).to_string().as_bytes())?;
            out.sync_all()
        })
        .and_then(|()| place(&temporary, file));
    // A rename has taken it already.
    let _ = fs::remove_file(&temporary);
    written
}

/// A link, unlike a rename, fails when the file exists, so that of two games that start together
/// only one makes it. A malformed file, or a file system without links, is renamed over.
fn place(temporary: &Path, file: &Path) -> io::Result<()> {
    if fs::hard_link(temporary, file).is_ok() || read(file).is_some() {
        return Ok(());
    }
    fs::rename(temporary, file)
}

#[cfg(test)]
mod tests;
