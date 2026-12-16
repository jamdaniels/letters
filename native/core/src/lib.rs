//! `letters-core`: Shared plain-text scratchpad state, invariants, and persistence.

pub mod ffi;
pub mod model;
pub mod session;

use std::path::{Path, PathBuf};

pub use model::{
    DEFAULT_FONT_SIZE, DEFAULT_TAB_TITLE, MAX_FONT_SIZE, MIN_FONT_SIZE, PersistedTab,
    SESSION_SCHEMA_VERSION, SessionData, Settings, Tab, ThemePref,
};

/// In-memory application state and session coordinator.
///
/// Invariants:
/// - `tabs.len() >= 1` always.
/// - `active_index < tabs.len()` always.
/// - `settings.font_size` is always in `MIN_FONT_SIZE..=MAX_FONT_SIZE`.
#[derive(Debug)]
pub struct Engine {
    tabs: Vec<Tab>,
    active_index: usize,
    next_tab_id: u64,
    settings: Settings,
    session_path: Option<PathBuf>,
    dirty_session: bool,
    read_only: bool,
}

impl Engine {
    /// Loads persisted session state from `session_path` (if provided and valid/recoverable),
    /// or initializes a fresh single-tab default engine.
    pub fn load_or_default(session_path: Option<PathBuf>) -> Self {
        let mut read_only = false;
        let loaded = if let Some(ref path) = session_path {
            let outcome = session::load_session(path);
            read_only = outcome.read_only;
            outcome.data
        } else {
            None
        };

        let (tabs, active_index, settings) = match loaded {
            Some(data) => data.into_tabs_and_settings(),
            None => (vec![Tab::new_untitled(1)], 0, Settings::default()),
        };

        let next_tab_id = tabs.iter().map(|t| t.id).max().unwrap_or(0) + 1;

        Self {
            tabs,
            active_index,
            next_tab_id,
            settings,
            session_path,
            dirty_session: false,
            read_only,
        }
    }

    pub fn tabs(&self) -> &[Tab] {
        &self.tabs
    }

    pub fn tab(&self, index: usize) -> Option<&Tab> {
        self.tabs.get(index)
    }

    pub fn tab_count(&self) -> usize {
        self.tabs.len()
    }

    pub fn active_index(&self) -> usize {
        self.active_index
    }

    pub fn active_tab(&self) -> &Tab {
        &self.tabs[self.active_index]
    }

    pub fn settings(&self) -> &Settings {
        &self.settings
    }

    pub fn is_dirty(&self) -> bool {
        self.dirty_session
    }

    pub fn session_path(&self) -> Option<&Path> {
        self.session_path.as_deref()
    }

    /// Appends a fresh `"Untitled"` tab, selects it, marks the session dirty, and returns its id.
    pub fn new_tab(&mut self) -> u64 {
        let id = self.next_tab_id;
        self.next_tab_id += 1;
        self.tabs.push(Tab::new_untitled(id));
        self.active_index = self.tabs.len() - 1;
        self.dirty_session = true;
        id
    }

    /// Selects `index`. Returns `true` if `index` is valid and changed the active tab.
    pub fn select_tab(&mut self, index: usize) -> bool {
        if index < self.tabs.len() && index != self.active_index {
            self.active_index = index;
            self.dirty_session = true;
            true
        } else {
            false
        }
    }

    /// Closes the tab at `index`.
    ///
    /// - Returns `false` if `index` is out of bounds.
    /// - If it is the last remaining tab, replaces it with a fresh empty `"Untitled"` tab
    ///   with a new id and `active_index = 0`.
    /// - Otherwise removes the tab and adjusts `active_index` to stay in bounds.
    pub fn close_tab(&mut self, index: usize) -> bool {
        if index >= self.tabs.len() {
            return false;
        }
        if self.tabs.len() == 1 {
            let id = self.next_tab_id;
            self.next_tab_id += 1;
            self.tabs[0] = Tab::new_untitled(id);
            self.active_index = 0;
            self.dirty_session = true;
            return true;
        }

        self.tabs.remove(index);
        if index < self.active_index {
            self.active_index -= 1;
        } else if self.active_index >= self.tabs.len() {
            self.active_index = self.tabs.len() - 1;
        }
        self.dirty_session = true;
        true
    }

    /// Updates the content of the tab matching `tab_id`.
    /// Marks the session dirty only if the content changed. Returns `true` if the tab was found.
    pub fn set_tab_content(&mut self, tab_id: u64, content: &str) -> bool {
        let Some(tab) = self.tabs.iter_mut().find(|t| t.id == tab_id) else {
            return false;
        };
        if tab.content != content {
            tab.content.clear();
            tab.content.push_str(content);
            self.dirty_session = true;
        }
        true
    }

    pub fn set_theme(&mut self, theme: ThemePref) {
        if self.settings.theme != theme {
            self.settings.theme = theme;
            self.dirty_session = true;
        }
    }

    /// Clamps `size` to `MIN_FONT_SIZE..=MAX_FONT_SIZE`, updates settings, and returns the clamped size.
    pub fn set_font_size(&mut self, size: u8) -> u8 {
        let clamped = size.clamp(MIN_FONT_SIZE, MAX_FONT_SIZE);
        if self.settings.font_size != clamped {
            self.settings.font_size = clamped;
            self.dirty_session = true;
        }
        clamped
    }

    pub fn zoom_in(&mut self) -> u8 {
        self.set_font_size(self.settings.font_size.saturating_add(1))
    }

    pub fn zoom_out(&mut self) -> u8 {
        self.set_font_size(self.settings.font_size.saturating_sub(1))
    }

    pub fn zoom_reset(&mut self) -> u8 {
        self.set_font_size(DEFAULT_FONT_SIZE)
    }

    pub fn snapshot(&self) -> SessionData {
        SessionData::from_tabs_and_settings(&self.tabs, self.active_index, &self.settings)
    }

    /// Atomically writes the current session to `session_path` (if set) and clears `dirty_session`.
    pub fn save_now(&mut self) -> Result<(), String> {
        if self.read_only {
            return Err(
                "Session is read-only because damaged session file could not be preserved"
                    .to_owned(),
            );
        }
        if let Some(path) = self.session_path.as_deref() {
            let data = self.snapshot();
            session::save_session_to(path, &data)?;
        }
        self.dirty_session = false;
        Ok(())
    }

    /// Saves only if the session has unsaved mutations.
    pub fn save_if_dirty(&mut self) -> Result<(), String> {
        if !self.dirty_session {
            return Ok(());
        }
        self.save_now()
    }

    /// Extracts a pending save job for off-lock disk I/O (used by thread-safe FFI `letters_core_save`).
    pub(crate) fn take_pending_save(&mut self) -> Result<Option<(PathBuf, SessionData)>, ()> {
        if !self.dirty_session {
            return Ok(None);
        }
        if self.read_only {
            return Err(());
        }
        self.dirty_session = false;
        match self.session_path.clone() {
            Some(path) => Ok(Some((path, self.snapshot()))),
            None => Ok(None),
        }
    }

    pub(crate) fn mark_dirty(&mut self) {
        self.dirty_session = true;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::time::{SystemTime, UNIX_EPOCH};

    static TEST_DIR_SEQ: AtomicU64 = AtomicU64::new(0);

    fn temp_dir(tag: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let seq = TEST_DIR_SEQ.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("letters-core-test-{tag}-{nanos}-{seq}"));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn always_has_at_least_one_tab_including_closing_last_tab() {
        let mut engine = Engine::load_or_default(None);
        assert_eq!(engine.tab_count(), 1);
        assert_eq!(engine.active_index(), 0);
        assert_eq!(engine.active_tab().title, DEFAULT_TAB_TITLE);
        assert_eq!(engine.active_tab().content, "");

        let first_id = engine.active_tab().id;
        assert!(engine.set_tab_content(first_id, "some scratch text"));
        assert!(engine.is_dirty());

        // Closing the last remaining tab replaces it with a fresh empty Untitled tab with a new id.
        assert!(engine.close_tab(0));
        assert_eq!(engine.tab_count(), 1);
        assert_eq!(engine.active_index(), 0);
        assert_ne!(engine.active_tab().id, first_id);
        assert_eq!(engine.active_tab().title, DEFAULT_TAB_TITLE);
        assert_eq!(engine.active_tab().content, "");

        // Out-of-bounds close returns false.
        assert!(!engine.close_tab(1));
        assert!(!engine.close_tab(99));
    }

    #[test]
    fn active_index_clamping_on_close_and_load() {
        let dir = temp_dir("active-clamp");
        let path = dir.join("core-session.json");

        // Write a session with an out-of-bounds active_tab and empty/whitespace tab title.
        let raw = r#"{
            "version": 1,
            "tabs": [
                {"title": "   ", "content": "one"},
                {"title": "Notes", "content": "two"},
                {"title": "Third", "content": "three"}
            ],
            "active_tab": 99,
            "settings": {"theme": "dark", "font_size": 200}
        }"#;
        fs::write(&path, raw).unwrap();

        let mut engine = Engine::load_or_default(Some(path));
        assert_eq!(engine.tab_count(), 3);
        assert_eq!(engine.active_index(), 2);
        assert_eq!(engine.tab(0).unwrap().title, DEFAULT_TAB_TITLE);
        assert_eq!(engine.tab(1).unwrap().title, "Notes");
        assert_eq!(engine.settings().theme, ThemePref::Dark);
        assert_eq!(engine.settings().font_size, MAX_FONT_SIZE);

        // Selecting active tab again is a no-op returning false.
        assert!(!engine.select_tab(2));
        assert!(!engine.select_tab(3));
        assert!(!engine.is_dirty());

        // Select middle tab (1), then close tab before it (0) -> active stays on "Notes" (index 0).
        assert!(engine.select_tab(1));
        assert_eq!(engine.active_index(), 1);
        assert!(engine.close_tab(0));
        assert_eq!(engine.active_index(), 0);
        assert_eq!(engine.active_tab().title, "Notes");

        // Select last tab (1), close it -> active clamps to 0.
        assert!(engine.select_tab(1));
        assert!(engine.close_tab(1));
        assert_eq!(engine.tab_count(), 1);
        assert_eq!(engine.active_index(), 0);

        // Empty tabs array in JSON still produces 1 Untitled tab.
        let empty_path = dir.join("empty-tabs.json");
        fs::write(&empty_path, r#"{"tabs":[],"active_tab":5}"#).unwrap();
        let empty_engine = Engine::load_or_default(Some(empty_path));
        assert_eq!(empty_engine.tab_count(), 1);
        assert_eq!(empty_engine.active_index(), 0);
        assert_eq!(empty_engine.active_tab().title, DEFAULT_TAB_TITLE);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn font_size_clamping_and_zoom_helpers() {
        let mut engine = Engine::load_or_default(None);
        assert_eq!(engine.settings().font_size, DEFAULT_FONT_SIZE);

        assert_eq!(engine.set_font_size(4), MIN_FONT_SIZE);
        assert_eq!(engine.settings().font_size, MIN_FONT_SIZE);
        assert_eq!(engine.zoom_out(), MIN_FONT_SIZE);

        assert_eq!(engine.zoom_in(), MIN_FONT_SIZE + 1);
        assert_eq!(engine.set_font_size(99), MAX_FONT_SIZE);
        assert_eq!(engine.zoom_in(), MAX_FONT_SIZE);
        assert_eq!(engine.zoom_out(), MAX_FONT_SIZE - 1);

        assert_eq!(engine.zoom_reset(), DEFAULT_FONT_SIZE);
        assert_eq!(engine.settings().font_size, DEFAULT_FONT_SIZE);
    }

    #[test]
    fn theme_serialization_and_conversion() {
        assert_eq!(ThemePref::from_u8(0), ThemePref::Auto);
        assert_eq!(ThemePref::from_u8(1), ThemePref::Dark);
        assert_eq!(ThemePref::from_u8(2), ThemePref::Light);
        assert_eq!(ThemePref::from_u8(42), ThemePref::Auto);

        assert_eq!(ThemePref::Auto.to_u8(), 0);
        assert_eq!(ThemePref::Dark.to_u8(), 1);
        assert_eq!(ThemePref::Light.to_u8(), 2);

        assert_eq!(serde_json::to_string(&ThemePref::Auto).unwrap(), "\"auto\"");
        assert_eq!(serde_json::to_string(&ThemePref::Dark).unwrap(), "\"dark\"");
        assert_eq!(
            serde_json::to_string(&ThemePref::Light).unwrap(),
            "\"light\""
        );
        assert_eq!(
            serde_json::from_str::<ThemePref>("\"dark\"").unwrap(),
            ThemePref::Dark
        );
    }

    #[test]
    fn atomic_session_save_load_round_trip() {
        let dir = temp_dir("roundtrip");
        let path = dir.join("nested").join("core-session.json");

        let mut engine = Engine::load_or_default(Some(path.clone()));
        let id1 = engine.active_tab().id;
        assert!(engine.set_tab_content(id1, "First note\nline 2"));
        let id2 = engine.new_tab();
        assert!(engine.set_tab_content(id2, "Second note — café 🚀"));
        engine.set_theme(ThemePref::Light);
        engine.set_font_size(19);
        assert!(engine.is_dirty());

        engine.save_if_dirty().unwrap();
        assert!(!engine.is_dirty());
        assert!(path.exists());

        // No stray temp files left behind.
        let parent = path.parent().unwrap();
        let leftovers: Vec<_> = fs::read_dir(parent)
            .unwrap()
            .filter_map(Result::ok)
            .filter(|e| e.file_name().to_string_lossy().ends_with(".tmp"))
            .collect();
        assert!(leftovers.is_empty());

        let reloaded = Engine::load_or_default(Some(path.clone()));
        assert_eq!(reloaded.tab_count(), 2);
        assert_eq!(reloaded.active_index(), 1);
        assert_eq!(reloaded.tab(0).unwrap().content, "First note\nline 2");
        assert_eq!(reloaded.tab(1).unwrap().content, "Second note — café 🚀");
        assert_eq!(reloaded.settings().theme, ThemePref::Light);
        assert_eq!(reloaded.settings().font_size, 19);
        assert!(!reloaded.is_dirty());

        // Clean load should also have created the backup file.
        assert!(session::backup_path(&path).exists());

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn forward_compat_ignores_unknown_json_fields() {
        let json = r#"{
            "version": 2,
            "tabs": [
                {
                    "title": "Future.md",
                    "content": "hello",
                    "file_path": "/tmp/Future.md",
                    "encoding": "utf8",
                    "dirty": true
                }
            ],
            "active_tab": 0,
            "settings": {
                "theme": "light",
                "font_size": 16,
                "font_preset": "serif",
                "spellcheck": false
            },
            "recently_closed": [{"title": "Old"}],
            "window_frame": {"x": 10, "y": 20}
        }"#;

        let parsed: SessionData = serde_json::from_str(json).unwrap();
        assert_eq!(parsed.version, 2);
        assert_eq!(parsed.tabs.len(), 1);
        assert_eq!(parsed.tabs[0].title, "Future.md");
        assert_eq!(parsed.tabs[0].content, "hello");
        assert_eq!(parsed.settings.theme, ThemePref::Light);
        assert_eq!(parsed.settings.font_size, 16);
    }

    #[test]
    fn backup_recovery_on_damaged_session() {
        let dir = temp_dir("damaged");
        let path = dir.join("core-session.json");

        // Save a valid session and load it once so the backup is written.
        let mut engine = Engine::load_or_default(Some(path.clone()));
        let id = engine.active_tab().id;
        engine.set_tab_content(id, "precious draft");
        engine.set_theme(ThemePref::Dark);
        engine.save_now().unwrap();

        let clean = Engine::load_or_default(Some(path.clone()));
        assert_eq!(clean.active_tab().content, "precious draft");
        assert!(session::backup_path(&path).exists());

        // Corrupt the primary session file.
        fs::write(&path, b"{\"tabs\": [ truncated").unwrap();

        // Loading recovers from backup and preserves the damaged file aside.
        let recovered = Engine::load_or_default(Some(path.clone()));
        assert_eq!(recovered.tab_count(), 1);
        assert_eq!(recovered.active_tab().content, "precious draft");
        assert_eq!(recovered.settings().theme, ThemePref::Dark);

        let damaged_files: Vec<PathBuf> = fs::read_dir(&dir)
            .unwrap()
            .filter_map(Result::ok)
            .map(|e| e.path())
            .filter(|p| p.to_string_lossy().contains("core-session.damaged-"))
            .collect();
        assert_eq!(damaged_files.len(), 1);
        assert_eq!(
            fs::read(&damaged_files[0]).unwrap(),
            b"{\"tabs\": [ truncated"
        );

        let _ = fs::remove_dir_all(&dir);
    }
}
