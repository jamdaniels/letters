//! OS config path resolution, atomic JSON persistence, and backup/damaged-file recovery.

use std::env;
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufWriter, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use crate::model::SessionData;

const SESSION_FILENAME: &str = "core-session.json";
static TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

/// Load status matching `LETTERS_LOAD_*` in `letters_core.h`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum SessionLoadStatus {
    Fresh = 0,
    Loaded = 1,
    Recovered = 2,
    Failed = 3,
}

impl SessionLoadStatus {
    pub const fn to_u8(self) -> u8 {
        self as u8
    }
}

/// Detailed outcome of loading a session file at launch.
#[derive(Debug)]
pub struct SessionLoadOutcome {
    pub data: Option<SessionData>,
    pub status: SessionLoadStatus,
    pub skipped_entries: usize,
    pub damaged_copy_path: Option<PathBuf>,
    pub error_message: Option<String>,
    /// True if a damaged session file could not be copied aside, so autosave must not overwrite it.
    pub read_only: bool,
}

impl SessionLoadOutcome {
    pub fn fresh() -> Self {
        Self {
            data: None,
            status: SessionLoadStatus::Fresh,
            skipped_entries: 0,
            damaged_copy_path: None,
            error_message: None,
            read_only: false,
        }
    }
}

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

fn read_session_file(path: &Path) -> Result<SessionData, String> {
    let raw = fs::read(path).map_err(|e| e.to_string())?;
    SessionData::from_json_bytes(&raw)
}

fn unix_secs_now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

/// Copies a damaged session aside as `core-session.damaged-<timestamp>[-N].json`.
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

/// Loads the session from `path` with full backup and damaged-file recovery:
///
/// 1. Main file missing -> tries backup (`Recovered`) else `Fresh`.
/// 2. Main file read/parse error -> copies damaged file aside; if copy succeeds and backup parses ->
///    `Recovered` with `damaged_copy_path`; else `Failed` (`read_only = damaged_copy_path.is_none()`).
/// 3. Main file parses with `skipped_entries > 0` -> copies damaged file aside; if copy succeeds ->
///    `Recovered`; else `Failed` (`read_only = true`, keeps partial `data`).
/// 4. Main file parses cleanly (`skipped_entries == 0`) -> atomically updates backup if changed,
///    returns `Loaded`.
pub fn load_session(path: &Path) -> SessionLoadOutcome {
    let backup = backup_path(path);

    let raw = match fs::read(path) {
        Ok(raw) => raw,
        Err(e) if e.kind() == io::ErrorKind::NotFound => {
            if let Ok(backup_data) = read_session_file(&backup) {
                let skipped = backup_data.skipped_entries;
                return SessionLoadOutcome {
                    data: Some(backup_data),
                    status: SessionLoadStatus::Recovered,
                    skipped_entries: skipped,
                    damaged_copy_path: None,
                    error_message: None,
                    read_only: false,
                };
            }
            return SessionLoadOutcome::fresh();
        }
        Err(e) => {
            let err_msg = e.to_string();
            let copy = preserve_damaged(path).ok();
            if copy.is_some()
                && let Ok(backup_data) = read_session_file(&backup)
            {
                let skipped = backup_data.skipped_entries;
                return SessionLoadOutcome {
                    data: Some(backup_data),
                    status: SessionLoadStatus::Recovered,
                    skipped_entries: skipped,
                    damaged_copy_path: copy,
                    error_message: None,
                    read_only: false,
                };
            }
            return SessionLoadOutcome {
                data: None,
                status: SessionLoadStatus::Failed,
                skipped_entries: 0,
                read_only: copy.is_none(),
                damaged_copy_path: copy,
                error_message: Some(err_msg),
            };
        }
    };

    let data = match SessionData::from_json_bytes(&raw) {
        Ok(data) => data,
        Err(err_msg) => {
            let copy = preserve_damaged(path).ok();
            if copy.is_some()
                && let Ok(backup_data) = read_session_file(&backup)
            {
                let skipped = backup_data.skipped_entries;
                return SessionLoadOutcome {
                    data: Some(backup_data),
                    status: SessionLoadStatus::Recovered,
                    skipped_entries: skipped,
                    damaged_copy_path: copy,
                    error_message: None,
                    read_only: false,
                };
            }
            return SessionLoadOutcome {
                data: None,
                status: SessionLoadStatus::Failed,
                skipped_entries: 0,
                read_only: copy.is_none(),
                damaged_copy_path: copy,
                error_message: Some(err_msg),
            };
        }
    };

    if data.skipped_entries > 0 {
        let skipped = data.skipped_entries;
        return match preserve_damaged(path) {
            Ok(copy) => SessionLoadOutcome {
                data: Some(data),
                status: SessionLoadStatus::Recovered,
                skipped_entries: skipped,
                damaged_copy_path: Some(copy),
                error_message: None,
                read_only: false,
            },
            Err(err) => SessionLoadOutcome {
                data: Some(data),
                status: SessionLoadStatus::Failed,
                skipped_entries: skipped,
                damaged_copy_path: None,
                error_message: Some(err.to_string()),
                read_only: true,
            },
        };
    }

    let existing_matches = fs::read(&backup)
        .ok()
        .is_some_and(|existing| existing == raw);
    if !existing_matches {
        let _ = write_atomic(&backup, &raw);
    }

    SessionLoadOutcome {
        data: Some(data),
        status: SessionLoadStatus::Loaded,
        skipped_entries: 0,
        damaged_copy_path: None,
        error_message: None,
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

/// Sessions hold unsaved drafts, so only the user may read them.
fn create_private(path: &Path) -> io::Result<File> {
    let mut options = OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options.open(path)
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
    let write_res = create_private(&tmp)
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

/// Atomically persists `session` to `path` via a sibling temp file, `sync_all`, and rename.
pub fn save_session_to(path: &Path, session: &SessionData) -> Result<(), String> {
    write_atomic_with(path, |file| {
        let mut writer = BufWriter::new(file);
        serde_json::to_writer(&mut writer, session)
            .map_err(|e| format!("Could not serialize session: {e}"))?;
        writer
            .flush()
            .map_err(|e| format!("Could not flush session temp file: {e}"))?;
        let file = writer
            .into_inner()
            .map_err(|e| format!("Could not finalize session temp file: {e}"))?;
        file.sync_all()
            .map_err(|e| format!("Could not sync session temp file: {e}"))
    })
}

/// Atomically exports a copy of `data` to `path` (safe to use even when the primary session is read-only).
pub fn save_session_copy(path: &Path, data: &SessionData) -> Result<(), String> {
    save_session_to(path, data)
}

/// Atomically writes raw `bytes` to `path` via a sibling temp file, `sync_all`, and rename.
pub fn write_atomic(path: &Path, bytes: &[u8]) -> Result<(), String> {
    write_atomic_with(path, |mut file| {
        file.write_all(bytes)
            .map_err(|e| format!("Could not write session temp file: {e}"))?;
        file.flush()
            .map_err(|e| format!("Could not flush session temp file: {e}"))?;
        file.sync_all()
            .map_err(|e| format!("Could not sync session temp file: {e}"))
    })
}
