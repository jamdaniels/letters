//! OS config path resolution, atomic JSON persistence, and backup/damaged-file recovery.

use std::env;
use std::fs::{self, File};
use std::io::{self, BufWriter, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use crate::model::SessionData;

const SESSION_FILENAME: &str = "core-session.json";
static TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

/// Resolves the OS-standard session file path without external dependencies:
/// - macOS: `$HOME/Library/Application Support/Letters/core-session.json`
/// - Windows: `%APPDATA%\Letters\core-session.json`
/// - Linux/other: `$XDG_CONFIG_HOME/letters/core-session.json` or `$HOME/.config/letters/core-session.json`
pub fn default_session_path() -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    {
        let home = env::var_os("HOME").filter(|v| !v.is_empty())?;
        Some(
            PathBuf::from(home)
                .join("Library")
                .join("Application Support")
                .join("Letters")
                .join(SESSION_FILENAME),
        )
    }

    #[cfg(target_os = "windows")]
    {
        let appdata = env::var_os("APPDATA").filter(|v| !v.is_empty())?;
        Some(
            PathBuf::from(appdata)
                .join("Letters")
                .join(SESSION_FILENAME),
        )
    }

    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        if let Some(xdg) = env::var_os("XDG_CONFIG_HOME").filter(|v| !v.is_empty()) {
            return Some(PathBuf::from(xdg).join("letters").join(SESSION_FILENAME));
        }
        let home = env::var_os("HOME").filter(|v| !v.is_empty())?;
        Some(
            PathBuf::from(home)
                .join(".config")
                .join("letters")
                .join(SESSION_FILENAME),
        )
    }
}

/// Builds a sibling path inserting `.<suffix>` before the extension:
/// `core-session.json` -> `core-session.<suffix>.json`.
fn sibling(path: &Path, suffix: &str) -> PathBuf {
    let stem = path.file_stem().unwrap_or_default().to_string_lossy();
    match path.extension() {
        Some(ext) if !ext.is_empty() => {
            path.with_file_name(format!("{stem}.{suffix}.{}", ext.to_string_lossy()))
        }
        _ => path.with_file_name(format!("{stem}.{suffix}")),
    }
}

/// Returns the backup path beside `path` (e.g. `core-session.backup.json`).
pub fn backup_path(path: &Path) -> PathBuf {
    sibling(path, "backup")
}

/// Outcome of loading a session file at launch.
#[derive(Debug, Default)]
pub struct SessionLoad {
    pub data: Option<SessionData>,
    /// Raw bytes of a session that loaded cleanly (also persisted to `backup_path`).
    pub backup: Option<Vec<u8>>,
    /// True if a damaged session could not be copied aside, so autosave must not overwrite it.
    pub read_only: bool,
}

fn read_session(path: &Path) -> Option<SessionData> {
    serde_json::from_slice(&fs::read(path).ok()?).ok()
}

fn unix_secs_now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

/// Copies a damaged session aside as `core-session.damaged-<timestamp>.json`.
fn preserve_damaged(path: &Path) -> io::Result<PathBuf> {
    let stamp = unix_secs_now();
    let mut copy = sibling(path, &format!("damaged-{stamp}"));
    let mut attempt = 1u32;
    while copy.exists() {
        attempt += 1;
        copy = sibling(path, &format!("damaged-{stamp}-{attempt}"));
    }
    fs::copy(path, &copy)?;
    Ok(copy)
}

/// Loads the session from `path`.
///
/// - If `path` is valid JSON, updates the backup atomically (when missing or changed) and returns
///   the parsed `SessionData` along with the raw backup bytes.
/// - If `path` is missing, falls back to `backup_path(path)`.
/// - If `path` is damaged, copies it aside as `core-session.damaged-<timestamp>.json` and falls
///   back to `backup_path(path)`. If copying aside fails, marks `read_only = true` so subsequent
///   saves do not overwrite the unreadable/damaged file.
pub fn load_session(path: &Path) -> SessionLoad {
    let backup = backup_path(path);
    let raw = match fs::read(path) {
        Ok(raw) => Some(raw),
        Err(e) if e.kind() == io::ErrorKind::NotFound => None,
        Err(_) => Some(Vec::new()),
    };

    let Some(raw) = raw else {
        return SessionLoad {
            data: read_session(&backup),
            ..SessionLoad::default()
        };
    };

    if let Ok(data) = serde_json::from_slice::<SessionData>(&raw) {
        let existing_matches = fs::read(&backup)
            .ok()
            .is_some_and(|existing| existing == raw);
        if !existing_matches {
            let _ = write_atomic(&backup, &raw);
        }
        return SessionLoad {
            data: Some(data),
            backup: Some(raw),
            read_only: false,
        };
    }

    if preserve_damaged(path).is_err() {
        return SessionLoad {
            data: None,
            backup: None,
            read_only: true,
        };
    }

    SessionLoad {
        data: read_session(&backup),
        backup: None,
        read_only: false,
    }
}

fn temp_path_for(path: &Path) -> PathBuf {
    let pid = std::process::id();
    let seq = TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let stem = path.file_stem().unwrap_or_default().to_string_lossy();
    path.with_file_name(format!("{stem}.{pid}.{seq}.json.tmp"))
}

fn rename_replacing(tmp: &Path, dest: &Path) -> io::Result<()> {
    match fs::rename(tmp, dest) {
        Ok(()) => Ok(()),
        #[cfg(target_os = "windows")]
        Err(_) if dest.exists() => {
            fs::remove_file(dest)?;
            fs::rename(tmp, dest)
        }
        Err(e) => Err(e),
    }
}

fn write_atomic_with(
    path: &Path,
    write_fn: impl FnOnce(File) -> Result<(), String>,
) -> Result<(), String> {
    if let Some(parent) = path.parent()
        && !parent.as_os_str().is_empty()
    {
        fs::create_dir_all(parent)
            .map_err(|e| format!("Could not create config directory: {e}"))?;
    }
    let tmp = temp_path_for(path);
    let write_res = File::create(&tmp)
        .map_err(|e| format!("Could not create session temp file: {e}"))
        .and_then(write_fn);
    if let Err(err) = write_res {
        let _ = fs::remove_file(&tmp);
        return Err(err);
    }
    rename_replacing(&tmp, path).map_err(|e| {
        let _ = fs::remove_file(&tmp);
        format!("Could not commit session file: {e}")
    })
}

/// Atomically persists `session` to `path` via a sibling temp file and rename.
pub fn save_session_to(path: &Path, session: &SessionData) -> Result<(), String> {
    write_atomic_with(path, |file| {
        let mut writer = BufWriter::new(file);
        serde_json::to_writer(&mut writer, session)
            .map_err(|e| format!("Could not serialize session: {e}"))?;
        writer
            .flush()
            .map_err(|e| format!("Could not flush session temp file: {e}"))
    })
}

/// Atomically writes raw `bytes` to `path` via a sibling temp file and rename.
pub fn write_atomic(path: &Path, bytes: &[u8]) -> Result<(), String> {
    write_atomic_with(path, |mut file| {
        file.write_all(bytes)
            .map_err(|e| format!("Could not write session temp file: {e}"))?;
        file.flush()
            .map_err(|e| format!("Could not flush session temp file: {e}"))
    })
}
