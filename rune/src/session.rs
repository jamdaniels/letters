//! Session persistence (OS app config/data dir) and explicit disk file I/O.
//!
//! Safety invariant: `save_session` ONLY ever writes to the app's session file in the OS config/data
//! directory. Disk-backed files (`tab.file_path`) are NEVER written automatically — only when the
//! user explicitly invokes Save or Save As.

use std::borrow::Cow;
use std::fs::{self, File};
use std::io::{self, BufWriter, Read, Write};
use std::path::{Path, PathBuf};

use rune::WindowPlacement;
use rune::time::{LocalTime, UNIX_EPOCH};
use serde::{Deserialize, Serialize};

use crate::model::{INLINE_CLEAN_FILE_LIMIT, Settings, Tab, system_time_to_unix_secs};

#[cfg(any(target_os = "macos", target_os = "windows"))]
const APP_DIR_NAME: &str = "Letters";
#[cfg(not(any(target_os = "macos", target_os = "windows")))]
const APP_DIR_NAME: &str = "letters";

const SESSION_FILENAME: &str = "session.json";

/// Closed disk-file references kept for Reopen Closed Tab. Closed scratchpads are never dropped:
/// the history holds their only copy.
pub const CLOSED_FILE_LIMIT: usize = 20;

// --- Text files ---

/// How a disk file's text is stored, so Save writes it back the way it was read.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TextEncoding {
    #[default]
    Utf8,
    Utf8Bom,
    Utf16Le,
    Utf16Be,
}

const UTF8_BOM: [u8; 3] = [0xEF, 0xBB, 0xBF];
const UTF16_LE_BOM: [u8; 2] = [0xFF, 0xFE];
const UTF16_BE_BOM: [u8; 2] = [0xFE, 0xFF];
const NOT_TEXT: &str = "not a plain-text file";
const UNSUPPORTED: &str = "only UTF-8 and UTF-16 files are supported";

/// Decodes a file's bytes: UTF-8 (with or without BOM) or UTF-16 with a BOM. Files containing
/// NUL are rejected as binary.
pub fn decode(bytes: &[u8]) -> Result<(String, TextEncoding), &'static str> {
    let utf16 = |rest: &[u8], unit: fn([u8; 2]) -> u16| {
        let (pairs, odd) = rest.as_chunks::<2>();
        if !odd.is_empty() {
            return Err(UNSUPPORTED);
        }
        let units = pairs.iter().map(|&pair| unit(pair));
        char::decode_utf16(units)
            .collect::<Result<String, _>>()
            .map_err(|_| UNSUPPORTED)
    };
    let utf8 = |rest: &[u8]| {
        std::str::from_utf8(rest)
            .map(str::to_owned)
            .map_err(|_| UNSUPPORTED)
    };
    let (text, encoding) = if let Some(rest) = bytes.strip_prefix(&UTF16_LE_BOM) {
        (utf16(rest, u16::from_le_bytes)?, TextEncoding::Utf16Le)
    } else if let Some(rest) = bytes.strip_prefix(&UTF16_BE_BOM) {
        (utf16(rest, u16::from_be_bytes)?, TextEncoding::Utf16Be)
    } else if bytes.contains(&0) {
        return Err(NOT_TEXT);
    } else if let Some(rest) = bytes.strip_prefix(&UTF8_BOM) {
        (utf8(rest)?, TextEncoding::Utf8Bom)
    } else {
        (utf8(bytes)?, TextEncoding::Utf8)
    };
    if text.contains('\0') {
        return Err(NOT_TEXT);
    }
    Ok((text, encoding))
}

pub fn encode(text: &str, encoding: TextEncoding) -> Cow<'_, [u8]> {
    match encoding {
        TextEncoding::Utf8 => Cow::Borrowed(text.as_bytes()),
        TextEncoding::Utf8Bom => Cow::Owned([&UTF8_BOM[..], text.as_bytes()].concat()),
        TextEncoding::Utf16Le => {
            let mut out = Vec::with_capacity(2 + text.len() * 2);
            out.extend_from_slice(&UTF16_LE_BOM);
            for unit in text.encode_utf16() {
                out.extend_from_slice(&unit.to_le_bytes());
            }
            Cow::Owned(out)
        }
        TextEncoding::Utf16Be => {
            let mut out = Vec::with_capacity(2 + text.len() * 2);
            out.extend_from_slice(&UTF16_BE_BOM);
            for unit in text.encode_utf16() {
                out.extend_from_slice(&unit.to_be_bytes());
            }
            Cow::Owned(out)
        }
    }
}

/// A file's on-disk state, to notice another app changing it before Save overwrites it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileVersion {
    pub modified_secs: i64,
    pub modified_nanos: u32,
    pub size: u64,
}

fn version_from_meta(meta: &fs::Metadata) -> Option<FileVersion> {
    let modified = meta.modified().ok()?.duration_since(UNIX_EPOCH).ok()?;
    Some(FileVersion {
        modified_secs: i64::try_from(modified.as_secs()).ok()?,
        modified_nanos: modified.subsec_nanos(),
        size: meta.len(),
    })
}

pub fn file_version(path: &Path) -> Option<FileVersion> {
    version_from_meta(&fs::metadata(path).ok()?)
}

#[derive(Clone, Debug, PartialEq)]
pub struct Document {
    pub text: String,
    pub encoding: TextEncoding,
    pub version: Option<FileVersion>,
}

fn file_label(path: &Path) -> String {
    path.file_name().map_or_else(
        || path.display().to_string(),
        |n| n.to_string_lossy().into_owned(),
    )
}

fn read_open_document(path: &Path, mut file: File) -> Result<Document, String> {
    let fail = |why: &dyn std::fmt::Display| format!("Couldn't open {}: {why}", file_label(path));
    // Stat before reading: a change in between then shows up as a conflict on Save.
    let meta = file.metadata().ok();
    let version = meta.as_ref().and_then(version_from_meta);
    let cap = meta
        .as_ref()
        .and_then(|m| usize::try_from(m.len()).ok())
        .unwrap_or(0);
    let mut bytes = Vec::with_capacity(cap);
    file.read_to_end(&mut bytes).map_err(|e| fail(&e))?;
    let (text, encoding) = decode(&bytes).map_err(|why| fail(&why))?;
    Ok(Document {
        text,
        encoding,
        version,
    })
}

/// Explicit disk file read (Open, Reload, Reopen and the launch check of restored tabs).
pub fn read_document(path: &Path) -> Result<Document, String> {
    let file = File::open(path).map_err(|e| format!("Couldn't open {}: {e}", file_label(path)))?;
    read_open_document(path, file)
}

/// Like `read_document`, returning `None` when the file does not exist (no `exists()` TOCTOU).
pub fn read_document_if_exists(path: &Path) -> Option<Result<Document, String>> {
    match File::open(path) {
        Ok(file) => Some(read_open_document(path, file)),
        Err(e) if e.kind() == io::ErrorKind::NotFound => None,
        Err(e) => Some(Err(format!("Couldn't open {}: {e}", file_label(path)))),
    }
}

/// Reads every regular file in `paths` for Open; other paths (folders, missing) are skipped.
pub fn read_files_for_open(paths: Vec<PathBuf>) -> Vec<(PathBuf, Result<Document, String>)> {
    paths
        .into_iter()
        .filter_map(|p| match File::open(&p) {
            Ok(file) => {
                if !file.metadata().is_ok_and(|m| m.file_type().is_file()) {
                    return None;
                }
                let doc = read_open_document(&p, file);
                Some((p, doc))
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => None,
            Err(e) => Some((
                p.clone(),
                Err(format!("Couldn't open {}: {e}", file_label(&p))),
            )),
        })
        .collect()
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum WriteOutcome {
    Written(Option<FileVersion>),
    /// The file changed on disk since `expected`; nothing was written.
    Conflict,
}

/// Explicit disk file write (Save / Save As). Unless `overwrite`, an existing file whose version
/// isn't `expected` was changed by another app: it is left alone and reported as a conflict.
pub fn write_document(
    path: &Path,
    text: &str,
    encoding: TextEncoding,
    expected: Option<FileVersion>,
    overwrite: bool,
) -> Result<WriteOutcome, String> {
    if !overwrite
        && let Some(current) = file_version(path)
        && Some(current) != expected
    {
        return Ok(WriteOutcome::Conflict);
    }
    let fail = |e: std::io::Error| format!("Couldn't save {}: {e}", file_label(path));
    if let Some(parent) = path.parent()
        && !parent.as_os_str().is_empty()
    {
        fs::create_dir_all(parent).map_err(fail)?;
    }
    fs::write(path, encode(text, encoding)).map_err(fail)?;
    Ok(WriteOutcome::Written(file_version(path)))
}

// --- Session ---

fn is_false(v: &bool) -> bool {
    !*v
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct PersistedTab {
    pub title: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub content: String,
    #[serde(default)]
    pub file_path: Option<PathBuf>,
    #[serde(default)]
    pub dirty: bool,
    #[serde(default, skip_serializing_if = "is_false")]
    pub deferred_load: bool,
    #[serde(default)]
    pub last_edited: Option<i64>,
    #[serde(default)]
    pub encoding: TextEncoding,
    #[serde(default)]
    pub disk_version: Option<FileVersion>,
}

impl PersistedTab {
    fn from_tab(t: &Tab) -> Self {
        let dirty = t.file_path.is_some() && t.dirty;
        let defer = t.file_path.is_some()
            && !dirty
            && (t.deferred_load || t.edit.text.len() > INLINE_CLEAN_FILE_LIMIT);
        let (content, deferred_load) = if defer {
            (String::new(), true)
        } else {
            (t.edit.text.clone(), false)
        };
        Self {
            title: t.title.clone(),
            content,
            file_path: t.file_path.clone(),
            dirty,
            deferred_load,
            last_edited: t.last_edited,
            encoding: t.encoding,
            disk_version: t.disk_version,
        }
    }

    /// Restores a tab without reading its file: a dirty one gets its disk baseline later
    /// (`LettersState::refresh_restored_tabs`), and a deferred clean tab loads from disk on demand.
    pub fn into_tab(self, id: u64) -> Tab {
        let last_edited = self
            .last_edited
            .or(self.disk_version.map(|v| v.modified_secs));
        if self.deferred_load
            && let Some(path) = self.file_path
        {
            return Tab::from_deferred(
                id,
                self.title,
                path,
                last_edited,
                self.encoding,
                self.disk_version,
            );
        }
        let mut tab = Tab::from_content(
            id,
            self.title,
            self.content,
            self.file_path,
            self.dirty,
            last_edited,
        );
        tab.encoding = self.encoding;
        tab.disk_version = self.disk_version;
        tab
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct PersistedPlacement {
    pub position: (i32, i32),
    pub content_size: (u32, u32),
    pub scale: f64,
    pub maximized: bool,
    pub full_screen: bool,
    #[serde(default)]
    pub restore: Option<((i32, i32), (u32, u32))>,
}

impl From<WindowPlacement> for PersistedPlacement {
    fn from(p: WindowPlacement) -> Self {
        Self {
            position: p.position,
            content_size: p.content_size,
            scale: p.scale,
            maximized: p.maximized,
            full_screen: p.full_screen,
            restore: p.restore,
        }
    }
}

impl From<PersistedPlacement> for WindowPlacement {
    fn from(p: PersistedPlacement) -> Self {
        Self {
            position: p.position,
            content_size: p.content_size,
            scale: p.scale,
            maximized: p.maximized,
            full_screen: p.full_screen,
            restore: p.restore,
            ..WindowPlacement::default()
        }
    }
}

/// A closed tab and where it was, for Reopen Closed Tab.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct ClosedTab {
    /// Scratchpads keep their text; disk files are kept as a path (empty content).
    pub tab: PersistedTab,
    pub index: usize,
}

/// Recently closed tabs, most recent last.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(transparent)]
pub struct ClosedTabs(Vec<ClosedTab>);

impl ClosedTabs {
    /// Records a closed tab. Empty scratchpads aren't worth keeping.
    pub fn push(&mut self, tab: &Tab, index: usize) {
        let tab = if tab.file_path.is_some() {
            PersistedTab {
                title: tab.title.clone(),
                content: String::new(),
                file_path: tab.file_path.clone(),
                dirty: false,
                deferred_load: false,
                last_edited: tab.last_edited,
                encoding: tab.encoding,
                disk_version: None,
            }
        } else if !tab.edit.text.is_empty() {
            PersistedTab::from_tab(tab)
        } else {
            return;
        };
        self.0.push(ClosedTab { tab, index });
        let is_file = |e: &ClosedTab| e.tab.file_path.is_some();
        while self.0.iter().filter(|e| is_file(e)).count() > CLOSED_FILE_LIMIT {
            let oldest = self.0.iter().position(is_file).expect("a file reference");
            self.0.remove(oldest);
        }
    }

    pub fn pop(&mut self) -> Option<ClosedTab> {
        self.0.pop()
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct SessionData {
    pub tabs: Vec<PersistedTab>,
    pub active_tab: usize,
    pub settings: Settings,
    pub window_placement: Option<PersistedPlacement>,
    pub recently_closed: ClosedTabs,
}

impl SessionData {
    #[cfg(test)]
    pub fn from_tabs_and_settings(tabs: &[Tab], active_tab: usize, settings: &Settings) -> Self {
        Self::from_state(tabs, active_tab, settings, None, &ClosedTabs::default())
    }

    pub fn from_state(
        tabs: &[Tab],
        active_tab: usize,
        settings: &Settings,
        window_placement: Option<WindowPlacement>,
        recently_closed: &ClosedTabs,
    ) -> Self {
        let clamped_active = if tabs.is_empty() {
            0
        } else {
            active_tab.min(tabs.len() - 1)
        };
        Self {
            tabs: tabs.iter().map(PersistedTab::from_tab).collect(),
            active_tab: clamped_active,
            settings: settings.clone(),
            window_placement: window_placement.map(PersistedPlacement::from),
            recently_closed: recently_closed.clone(),
        }
    }

    /// Reconstructs runtime tabs and clamped active index without reading any file. Guarantees
    /// at least one tab exists.
    pub fn into_tabs_and_settings(mut self) -> (Vec<Tab>, usize, Settings) {
        self.settings.clamp_font_size();
        if self.tabs.is_empty() {
            return (vec![Tab::new_untitled(1)], 0, self.settings);
        }
        let tabs: Vec<Tab> = self
            .tabs
            .into_iter()
            .enumerate()
            .map(|(i, pt)| pt.into_tab((i as u64) + 1))
            .collect();
        let active = self.active_tab.min(tabs.len() - 1);
        (tabs, active, self.settings)
    }
}

/// Resolves the OS-standard session file path:
/// - macOS: `~/Library/Application Support/Letters/session.json`
/// - Windows: `%APPDATA%\Letters\session.json`
/// - Linux: `$XDG_CONFIG_HOME/letters/session.json` (fallback `~/.config/letters/session.json`)
///
/// Honors `RUNE_DIRS_ROOT` automatically for isolated test runs.
pub fn default_session_path() -> Option<PathBuf> {
    let dirs = rune::dirs::AppDirs::new(APP_DIR_NAME)?;
    Some(dirs.config().join(SESSION_FILENAME))
}

/// `session.json` -> `session.<suffix>.json`, beside it.
fn sibling(path: &Path, suffix: &str) -> PathBuf {
    let stem = path.file_stem().unwrap_or_default().to_string_lossy();
    let ext = path.extension().unwrap_or_default().to_string_lossy();
    path.with_file_name(format!("{stem}.{suffix}.{ext}"))
}

pub fn backup_path(path: &Path) -> PathBuf {
    sibling(path, "backup")
}

/// The session read at launch, and what to tell the user about it.
#[derive(Debug, Default)]
pub struct SessionLoad {
    pub data: Option<SessionData>,
    /// The bytes of a session that loaded cleanly, to keep as its backup.
    pub backup: Option<Vec<u8>>,
    /// A problem to report once after launch: message and detail.
    pub problem: Option<(&'static str, &'static str)>,
    /// A damaged session couldn't be copied aside, so autosave must not replace it.
    pub read_only: bool,
}

fn read_session(path: &Path) -> Option<SessionData> {
    serde_json::from_slice(&fs::read(path).ok()?).ok()
}

/// Copies a damaged session aside as `session.damaged-<time>.json`.
fn preserve_damaged(path: &Path) -> std::io::Result<PathBuf> {
    let now = LocalTime::at(system_time_to_unix_secs(rune::time::system_now()) * 1000);
    let stamp = format!(
        "{:04}{:02}{:02}T{:02}{:02}{:02}",
        now.year, now.month, now.day, now.hour, now.minute, now.second
    );
    let mut copy = sibling(path, &format!("damaged-{stamp}"));
    let mut attempt = 1;
    while copy.exists() {
        attempt += 1;
        copy = sibling(path, &format!("damaged-{stamp}-{attempt}"));
    }
    fs::copy(path, &copy)?;
    Ok(copy)
}

/// Reads the session. A damaged file is copied aside and the last good backup loads instead; if
/// the damaged file can't be copied, the session is read-only so autosave doesn't destroy it.
pub fn load_session(path: &Path) -> SessionLoad {
    let backup = backup_path(path);
    let raw = match fs::read(path) {
        Ok(raw) => Some(raw),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(_) => Some(Vec::new()),
    };
    let Some(raw) = raw else {
        return match read_session(&backup) {
            Some(data) => SessionLoad {
                data: Some(data),
                problem: Some((
                    "Session restored from backup",
                    "The session file was missing.",
                )),
                ..SessionLoad::default()
            },
            None => SessionLoad::default(),
        };
    };
    if let Ok(data) = serde_json::from_slice::<SessionData>(&raw) {
        return SessionLoad {
            data: Some(data),
            backup: Some(raw),
            ..SessionLoad::default()
        };
    }
    if preserve_damaged(path).is_err() {
        return SessionLoad {
            problem: Some((
                "Couldn't restore your session",
                "Letters won't overwrite it, so changes made now won't be kept.",
            )),
            read_only: true,
            ..SessionLoad::default()
        };
    }
    match read_session(&backup) {
        Some(data) => SessionLoad {
            data: Some(data),
            problem: Some((
                "Session restored from backup",
                "The session file was damaged. A copy was kept.",
            )),
            ..SessionLoad::default()
        },
        None => SessionLoad {
            problem: Some((
                "Couldn't restore your session",
                "A copy of the damaged session was kept.",
            )),
            ..SessionLoad::default()
        },
    }
}

#[cfg(test)]
pub fn load_session_from(path: &Path) -> Option<SessionData> {
    read_session(path)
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
    let tmp = path.with_extension("json.tmp");
    let write_res = File::create(&tmp)
        .map_err(|e| format!("Could not create session temp file: {e}"))
        .and_then(write_fn);
    if let Err(err) = write_res {
        let _ = fs::remove_file(&tmp);
        return Err(err);
    }
    fs::rename(&tmp, path).map_err(|e| {
        let _ = fs::remove_file(&tmp);
        format!("Could not commit session file: {e}")
    })
}

/// Atomically persists `session` to `path` (streaming compact JSON to a temp file + rename)
/// without touching any user disk files.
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

/// Writes `bytes` to `path` through a temp file and a rename, creating the folder.
pub fn write_atomic(path: &Path, bytes: &[u8]) -> Result<(), String> {
    write_atomic_with(path, |mut file| {
        file.write_all(bytes)
            .map_err(|e| format!("Could not write session temp file: {e}"))
    })
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::model::{FontPreset, ThemePref, content_fingerprint};
    use std::time::{SystemTime, UNIX_EPOCH};

    pub(crate) fn temp_dir(tag: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("letters-rune-test-{tag}-{nanos}"));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn session_round_trip_restores_tabs_active_and_settings() {
        let dir = temp_dir("roundtrip");
        let session_file = dir.join("session.json");

        let mut tab1 = Tab::from_content(
            1,
            "Notes".into(),
            "First tab body".into(),
            None,
            false,
            Some(1_797_170_400),
        );
        tab1.edit.replace_text("Updated first tab body");
        let tab2 = Tab::from_content(
            2,
            "draft.md".into(),
            "Draft body".into(),
            Some(dir.join("draft.md")),
            true,
            Some(1_797_080_000),
        );
        let settings = Settings {
            theme: ThemePref::Light,
            font_size: 18.0,
            font_preset: FontPreset::Serif,
            custom_font: "Charter".into(),
            spellcheck: false,
        };

        let saved = SessionData::from_tabs_and_settings(&[tab1, tab2], 1, &settings);
        save_session_to(&session_file, &saved).unwrap();

        let loaded = load_session_from(&session_file).unwrap();
        assert_eq!(loaded, saved);

        let (tabs, active, restored_settings) = loaded.into_tabs_and_settings();
        assert_eq!(tabs.len(), 2);
        assert_eq!(active, 1);
        assert_eq!(tabs[0].title, "Notes");
        assert_eq!(tabs[0].edit.text, "Updated first tab body");
        assert!(!tabs[0].dirty);
        assert_eq!(tabs[0].last_edited, Some(1_797_170_400));
        assert_eq!(tabs[1].title, "draft.md");
        assert_eq!(tabs[1].edit.text, "Draft body");
        assert!(tabs[1].dirty);
        assert_eq!(tabs[1].last_edited, Some(1_797_080_000));
        assert_eq!(restored_settings, settings);

        // Legacy session JSON without `last_edited` deserializes cleanly.
        let legacy_json = r#"{"tabs":[{"title":"Old","content":"hello"}],"active_tab":0}"#;
        let legacy: SessionData = serde_json::from_str(legacy_json).unwrap();
        let (legacy_tabs, _, _) = legacy.into_tabs_and_settings();
        assert_eq!(legacy_tabs[0].last_edited, None);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn autosave_never_overwrites_disk_backed_file() {
        let dir = temp_dir("safety");
        let session_file = dir.join("session.json");
        let disk_file = dir.join("important.txt");
        write_document(
            &disk_file,
            "original disk content",
            TextEncoding::Utf8,
            None,
            true,
        )
        .unwrap();

        let doc = read_document(&disk_file).unwrap();
        let disk_mtime = doc.version.map(|v| v.modified_secs);
        assert!(disk_mtime.is_some());
        let mut tab = Tab::from_document(1, disk_file.clone(), doc);
        assert!(!tab.dirty);

        // User edits the disk-backed tab.
        tab.edit.replace_text("unsaved edits in memory");
        tab.sync_dirty_after_edit();
        assert!(tab.dirty);

        // Auto-save writes ONLY to session.json; disk_file must remain untouched.
        let session = SessionData::from_tabs_and_settings(&[tab.clone()], 0, &Settings::default());
        save_session_to(&session_file, &session).unwrap();
        assert_eq!(
            fs::read_to_string(&disk_file).unwrap(),
            "original disk content",
            "session auto-save must never overwrite disk-backed files"
        );

        // Restoring session recovers unsaved edits and keeps dirty = true.
        let (restored, _, _) = load_session_from(&session_file)
            .unwrap()
            .into_tabs_and_settings();
        assert_eq!(restored[0].edit.text, "unsaved edits in memory");
        assert!(restored[0].dirty);
        assert_eq!(restored[0].last_edited, disk_mtime);
        assert_eq!(restored[0].disk_version, tab.disk_version);

        // Explicit Save writes to disk and clears dirty.
        let WriteOutcome::Written(version) = write_document(
            &disk_file,
            &tab.edit.text,
            tab.encoding,
            tab.disk_version,
            false,
        )
        .unwrap() else {
            panic!("unchanged file must not conflict");
        };
        let saved_at = version.map(|v| v.modified_secs);
        let written_hash = content_fingerprint(&tab.edit.text);
        tab.mark_saved_to(disk_file.clone(), written_hash, version, saved_at);
        assert!(!tab.dirty);
        assert_eq!(tab.last_edited, saved_at);
        assert_eq!(
            fs::read_to_string(&disk_file).unwrap(),
            "unsaved edits in memory"
        );

        // A background save that lands after further typing leaves the tab dirty.
        tab.edit.replace_text("typed while saving");
        tab.mark_saved_to(
            disk_file.clone(),
            content_fingerprint("unsaved edits in memory"),
            version,
            saved_at,
        );
        assert!(tab.dirty);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn damaged_session_is_kept_aside_and_the_backup_restores() {
        let dir = temp_dir("damaged");
        let path = dir.join("session.json");
        let tab = Tab::from_content(1, "Kept".into(), "good text".into(), None, false, None);
        let good = SessionData::from_tabs_and_settings(&[tab], 0, &Settings::default());
        save_session_to(&path, &good).unwrap();

        // A clean load hands back its bytes for the backup.
        let first = load_session(&path);
        assert_eq!(first.data.as_ref(), Some(&good));
        assert!(first.problem.is_none() && !first.read_only);
        write_atomic(&backup_path(&path), &first.backup.unwrap()).unwrap();

        // A damaged file is copied aside, the backup loads, and saving stays allowed.
        fs::write(&path, b"{\"tabs\": [ truncated").unwrap();
        let damaged = load_session(&path);
        assert_eq!(damaged.data.as_ref(), Some(&good));
        assert!(damaged.problem.is_some() && !damaged.read_only);
        let copies: Vec<PathBuf> = fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().path())
            .filter(|p| p.to_string_lossy().contains("session.damaged-"))
            .collect();
        assert_eq!(copies.len(), 1);
        assert_eq!(fs::read(&copies[0]).unwrap(), b"{\"tabs\": [ truncated");

        // Without a backup there is nothing to restore, but the damaged file is still kept.
        fs::remove_file(backup_path(&path)).unwrap();
        let lost = load_session(&path);
        assert!(lost.data.is_none() && lost.problem.is_some() && !lost.read_only);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn large_clean_disk_tab_omits_content_and_restores_deferred() {
        let dir = temp_dir("deferred-clean");
        let session_file = dir.join("session.json");
        let disk_file = dir.join("novel.txt");
        let large_text = "a".repeat(INLINE_CLEAN_FILE_LIMIT + 1024);
        let version = Some(FileVersion {
            modified_secs: 1_797_170_400,
            modified_nanos: 123,
            size: large_text.len() as u64,
        });
        let tab = Tab::from_document(
            1,
            disk_file.clone(),
            Document {
                text: large_text,
                encoding: TextEncoding::Utf8Bom,
                version,
            },
        );
        assert!(!tab.dirty);

        let saved = SessionData::from_tabs_and_settings(&[tab], 0, &Settings::default());
        assert!(saved.tabs[0].deferred_load);
        assert!(saved.tabs[0].content.is_empty());

        save_session_to(&session_file, &saved).unwrap();
        let raw = fs::read_to_string(&session_file).unwrap();
        assert!(!raw.contains("\"content\""));
        assert!(raw.contains("\"deferred_load\":true"));

        let loaded = load_session_from(&session_file).unwrap();
        assert_eq!(loaded, saved);
        let (restored, _, _) = loaded.into_tabs_and_settings();
        assert_eq!(restored.len(), 1);
        assert!(restored[0].deferred_load);
        assert!(!restored[0].dirty);
        assert!(restored[0].edit.text.is_empty());
        assert_eq!(restored[0].file_path, Some(disk_file));
        assert_eq!(restored[0].disk_hash, None);
        assert_eq!(restored[0].encoding, TextEncoding::Utf8Bom);
        assert_eq!(restored[0].disk_version, version);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn large_dirty_disk_tab_keeps_content_inline() {
        let dir = temp_dir("deferred-dirty");
        let session_file = dir.join("session.json");
        let disk_file = dir.join("unsaved.txt");
        let large_text = "b".repeat(INLINE_CLEAN_FILE_LIMIT + 512);
        let tab = Tab::from_content(
            1,
            "unsaved.txt".into(),
            large_text.clone(),
            Some(disk_file.clone()),
            true,
            Some(1_797_170_400),
        );
        assert!(tab.dirty);

        let saved = SessionData::from_tabs_and_settings(&[tab], 0, &Settings::default());
        assert!(!saved.tabs[0].deferred_load);
        assert_eq!(saved.tabs[0].content.len(), large_text.len());

        save_session_to(&session_file, &saved).unwrap();
        let raw = fs::read_to_string(&session_file).unwrap();
        assert!(!raw.contains("deferred_load"));

        let (restored, _, _) = load_session_from(&session_file)
            .unwrap()
            .into_tabs_and_settings();
        assert!(!restored[0].deferred_load);
        assert!(restored[0].dirty);
        assert_eq!(restored[0].edit.text, large_text);
        assert_eq!(restored[0].file_path, Some(disk_file));

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn save_session_streams_compact_json_atomically() {
        let dir = temp_dir("compact-stream");
        let session_file = dir.join("nested").join("session.json");
        let tab = Tab::from_content(1, "Draft".into(), "hello".into(), None, false, None);
        let saved = SessionData::from_tabs_and_settings(&[tab], 0, &Settings::default());

        save_session_to(&session_file, &saved).unwrap();
        assert!(!session_file.with_extension("json.tmp").exists());

        let raw = fs::read_to_string(&session_file).unwrap();
        assert!(
            !raw.contains('\n'),
            "compact JSON should not be pretty-printed"
        );
        let parsed: SessionData = serde_json::from_str(&raw).unwrap();
        assert_eq!(parsed, saved);

        let _ = fs::remove_dir_all(&dir);
    }
}
