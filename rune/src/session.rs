//! Session persistence (OS app config/data dir) and explicit disk file I/O.
//!
//! Safety invariant: `save_session` ONLY ever writes to the app's session file in the OS config/data
//! directory. Disk-backed files (`tab.file_path`) are NEVER written automatically — only when the
//! user explicitly invokes Save or Save As.

use std::fs;
use std::path::{Path, PathBuf};

use rune::WindowPlacement;
use serde::{Deserialize, Serialize};

use crate::model::{Settings, Tab, system_time_to_unix_secs};

#[cfg(any(target_os = "macos", target_os = "windows"))]
const APP_DIR_NAME: &str = "Letters";
#[cfg(not(any(target_os = "macos", target_os = "windows")))]
const APP_DIR_NAME: &str = "letters";

const SESSION_FILENAME: &str = "session.json";

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct PersistedTab {
    pub title: String,
    pub content: String,
    #[serde(default)]
    pub file_path: Option<PathBuf>,
    #[serde(default)]
    pub dirty: bool,
    #[serde(default)]
    pub last_edited: Option<i64>,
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

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct SessionData {
    pub tabs: Vec<PersistedTab>,
    pub active_tab: usize,
    pub settings: Settings,
    #[serde(default)]
    pub window_placement: Option<PersistedPlacement>,
}

impl SessionData {
    #[cfg(test)]
    pub fn from_tabs_and_settings(tabs: &[Tab], active_tab: usize, settings: &Settings) -> Self {
        Self::from_state(tabs, active_tab, settings, None)
    }

    pub fn from_state(
        tabs: &[Tab],
        active_tab: usize,
        settings: &Settings,
        window_placement: Option<WindowPlacement>,
    ) -> Self {
        let persisted_tabs = tabs
            .iter()
            .map(|t| PersistedTab {
                title: t.title.clone(),
                content: t.edit.text.clone(),
                file_path: t.file_path.clone(),
                dirty: t.file_path.is_some() && t.dirty,
                last_edited: t.last_edited,
            })
            .collect();
        let clamped_active = if tabs.is_empty() {
            0
        } else {
            active_tab.min(tabs.len() - 1)
        };
        Self {
            tabs: persisted_tabs,
            active_tab: clamped_active,
            settings: settings.clone(),
            window_placement: window_placement.map(PersistedPlacement::from),
        }
    }

    /// Reconstructs runtime tabs and clamped active index. Guarantees at least one tab exists.
    pub fn into_tabs_and_settings(mut self) -> (Vec<Tab>, usize, Settings) {
        self.settings.clamp_font_size();
        if self.tabs.is_empty() {
            return (vec![Tab::new_untitled(1)], 0, self.settings);
        }
        let tabs: Vec<Tab> = self
            .tabs
            .into_iter()
            .enumerate()
            .map(|(i, pt)| {
                let last_edited = pt
                    .last_edited
                    .or_else(|| pt.file_path.as_deref().and_then(file_modified_secs));
                let mut tab = Tab::from_content(
                    (i as u64) + 1,
                    pt.title,
                    pt.content,
                    pt.file_path,
                    pt.dirty,
                    last_edited,
                );
                // If this tab is linked to a disk file and was marked dirty, load the disk
                // snapshot if readable so undoing back to disk contents clears the dirty dot.
                if tab.dirty
                    && let Some(path) = &tab.file_path
                    && let Ok(disk_text) = fs::read_to_string(path)
                {
                    tab.disk_snapshot = Some(disk_text);
                    tab.sync_dirty_after_edit();
                }
                tab
            })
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

pub fn load_session_from(path: &Path) -> Option<SessionData> {
    let raw = fs::read_to_string(path).ok()?;
    serde_json::from_str(&raw).ok()
}

/// Atomically persists `session` to `path` (temp file + rename) without touching any user disk files.
pub fn save_session_to(path: &Path, session: &SessionData) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)
            .map_err(|e| format!("Could not create config directory: {e}"))?;
    }
    let json = serde_json::to_string_pretty(session)
        .map_err(|e| format!("Could not serialize session: {e}"))?;
    let tmp = path.with_extension("json.tmp");
    fs::write(&tmp, json.as_bytes())
        .map_err(|e| format!("Could not write session temp file: {e}"))?;
    fs::rename(&tmp, path).map_err(|e| {
        let _ = fs::remove_file(&tmp);
        format!("Could not commit session file: {e}")
    })
}

/// A file's text and modification time (Unix seconds), as read on Open or written on Save.
pub type DiskText = Result<(String, Option<i64>), String>;

/// Reads every regular file in `paths` for Open; other paths (folders, missing) are skipped.
pub fn read_files_for_open(paths: Vec<PathBuf>) -> Vec<(PathBuf, DiskText)> {
    paths
        .into_iter()
        .filter(|p| p.is_file())
        .map(|p| {
            let opened = read_disk_file(&p).map(|content| (content, file_modified_secs(&p)));
            (p, opened)
        })
        .collect()
}

/// Reads a disk file's modification timestamp as Unix seconds, if available.
pub fn file_modified_secs(path: &Path) -> Option<i64> {
    let modified = fs::metadata(path).ok()?.modified().ok()?;
    Some(system_time_to_unix_secs(modified))
}

/// Explicit disk file read (invoked only on Open).
pub fn read_disk_file(path: &Path) -> Result<String, String> {
    fs::read_to_string(path).map_err(|e| format!("Failed to open {}: {e}", path.display()))
}

/// Explicit disk file write (invoked only on Save / Save As).
pub fn write_disk_file(path: &Path, content: &str) -> Result<(), String> {
    if let Some(parent) = path.parent()
        && !parent.as_os_str().is_empty()
    {
        fs::create_dir_all(parent).map_err(|e| format!("Failed to create parent folder: {e}"))?;
    }
    fs::write(path, content.as_bytes())
        .map_err(|e| format!("Failed to save {}: {e}", path.display()))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::model::{FontPreset, ThemePref};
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
        write_disk_file(&disk_file, "original disk content").unwrap();
        let disk_mtime = file_modified_secs(&disk_file);
        assert!(disk_mtime.is_some());

        let mut tab = Tab::from_content(
            1,
            "important.txt".into(),
            read_disk_file(&disk_file).unwrap(),
            Some(disk_file.clone()),
            false,
            disk_mtime,
        );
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

        // Explicit Save writes to disk and clears dirty.
        write_disk_file(&disk_file, &tab.edit.text).unwrap();
        let saved_mtime = file_modified_secs(&disk_file);
        tab.mark_saved_to(disk_file.clone(), tab.edit.text.clone(), saved_mtime);
        assert!(!tab.dirty);
        assert_eq!(tab.last_edited, saved_mtime);
        assert_eq!(
            fs::read_to_string(&disk_file).unwrap(),
            "unsaved edits in memory"
        );

        // A background save that lands after further typing leaves the tab dirty.
        tab.edit.replace_text("typed while saving");
        tab.mark_saved_to(
            disk_file.clone(),
            "unsaved edits in memory".into(),
            saved_mtime,
        );
        assert!(tab.dirty);

        let _ = fs::remove_dir_all(&dir);
    }
}
