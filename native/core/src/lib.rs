//! `letters-core`: Shared plain-text scratchpad state, document I/O, Find, statistics,
//! invariants, and resilient session persistence.

pub mod ffi;
pub mod file_io;
pub mod find;
pub mod model;
pub mod session;
pub mod stats;

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub use file_io::{FileError, LoadedDocument};
pub use find::{FindResult, Utf16Range};
pub use model::{
    CLOSED_FILE_REF_LIMIT, ClosedTabEntry, ClosedTabHistory, DEFAULT_FONT_SIZE, DEFAULT_TAB_TITLE,
    FileVersion, FontPreset, MAX_FONT_SIZE, MIN_FONT_SIZE, PersistedTab, SESSION_SCHEMA_VERSION,
    SessionData, Settings, Tab, TextEncoding, ThemePref,
};
pub use session::{SessionLoadOutcome, SessionLoadStatus};

/// Outcome of opening a document read from disk.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OpenFileOutcome {
    /// A tab is already linked to this file; it was activated without modifying its content.
    AlreadyOpen(usize),
    /// The active untouched `Untitled` tab (same ID) was replaced with the loaded document.
    ReusedUntouched { old_id: u64, index: usize },
    /// A new tab was appended and activated.
    Appended { id: u64, index: usize },
}

pub(crate) fn now_unix_secs() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}

/// In-memory application state and session coordinator.
///
/// Invariants:
/// - `tabs.len() >= 1` always.
/// - `active_index < tabs.len()` always.
/// - `settings.font_size` is always in `MIN_FONT_SIZE..=MAX_FONT_SIZE`.
/// - Only disk-backed tabs (`file_path.is_some()`) can have `dirty == true`.
#[derive(Debug)]
pub struct Engine {
    tabs: Vec<Tab>,
    active_index: usize,
    next_tab_id: u64,
    settings: Settings,
    closed_tabs: ClosedTabHistory,
    session_path: Option<PathBuf>,
    dirty_session: bool,
    read_only: bool,
    load_status: SessionLoadStatus,
    load_skipped_entries: usize,
    damaged_copy_path: Option<PathBuf>,
    load_error: Option<String>,
}

impl Engine {
    /// Loads persisted session state from `session_path` (if provided and valid/recoverable),
    /// or initializes a fresh single-tab default engine.
    pub fn load_or_default(session_path: Option<PathBuf>) -> Self {
        let outcome = match session_path.as_deref() {
            Some(path) => session::load_session(path),
            None => SessionLoadOutcome::fresh(),
        };

        let (tabs, active_index, settings, closed_tabs) = match outcome.data {
            Some(data) => data.into_runtime_state(),
            None => (
                vec![Tab::new_untitled(1)],
                0,
                Settings::default(),
                ClosedTabHistory::new(),
            ),
        };

        let next_tab_id = tabs.iter().map(|t| t.id).max().unwrap_or(0) + 1;

        Self {
            tabs,
            active_index,
            next_tab_id,
            settings,
            closed_tabs,
            session_path,
            dirty_session: false,
            read_only: outcome.read_only,
            load_status: outcome.status,
            load_skipped_entries: outcome.skipped_entries,
            damaged_copy_path: outcome.damaged_copy_path,
            load_error: outcome.error_message,
        }
    }

    fn alloc_tab_id(&mut self) -> u64 {
        let id = self.next_tab_id;
        self.next_tab_id += 1;
        id
    }

    pub fn tabs(&self) -> &[Tab] {
        &self.tabs
    }

    pub fn tab(&self, index: usize) -> Option<&Tab> {
        self.tabs.get(index)
    }

    pub fn tab_by_id(&self, tab_id: u64) -> Option<&Tab> {
        self.tabs.iter().find(|t| t.id == tab_id)
    }

    pub fn index_of_tab(&self, tab_id: u64) -> Option<usize> {
        self.tabs.iter().position(|t| t.id == tab_id)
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

    pub fn closed_tabs(&self) -> &ClosedTabHistory {
        &self.closed_tabs
    }

    pub fn is_dirty(&self) -> bool {
        self.dirty_session
    }

    pub fn is_read_only(&self) -> bool {
        self.read_only
    }

    pub fn session_path(&self) -> Option<&Path> {
        self.session_path.as_deref()
    }

    pub fn load_status(&self) -> SessionLoadStatus {
        self.load_status
    }

    pub fn load_skipped_entries(&self) -> usize {
        self.load_skipped_entries
    }

    pub fn damaged_copy_path(&self) -> Option<&Path> {
        self.damaged_copy_path.as_deref()
    }

    pub fn load_error(&self) -> Option<&str> {
        self.load_error.as_deref()
    }

    /// Appends a fresh `"Untitled"` tab, selects it, marks the session dirty, and returns its id.
    pub fn new_tab(&mut self) -> u64 {
        let id = self.alloc_tab_id();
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

    /// Selects the tab matching `tab_id`. Returns `true` if found and active tab changed.
    pub fn select_tab_by_id(&mut self, tab_id: u64) -> bool {
        let Some(idx) = self.index_of_tab(tab_id) else {
            return false;
        };
        self.select_tab(idx)
    }

    /// `Cmd+1..9` semantics: `9` jumps to the last tab. Returns `true` if active tab changed.
    pub fn select_tab_shortcut(&mut self, number: u8) -> bool {
        if !(1..=9).contains(&number) {
            return false;
        }
        let target = if number == 9 {
            self.tabs.len() - 1
        } else {
            usize::from(number - 1)
        };
        self.select_tab(target)
    }

    /// Cycles to the next tab with wrap-around. Returns `true` if active tab changed.
    pub fn select_next_tab(&mut self) -> bool {
        if self.tabs.len() <= 1 {
            return false;
        }
        self.active_index = (self.active_index + 1) % self.tabs.len();
        self.dirty_session = true;
        true
    }

    /// Cycles to the previous tab with wrap-around. Returns `true` if active tab changed.
    pub fn select_prev_tab(&mut self) -> bool {
        if self.tabs.len() <= 1 {
            return false;
        }
        self.active_index = (self.active_index + self.tabs.len() - 1) % self.tabs.len();
        self.dirty_session = true;
        true
    }

    /// Renames the tab matching `tab_id` using `Tab::sanitize_title`.
    /// Returns `true` if the tab was found and its title changed.
    pub fn rename_tab(&mut self, tab_id: u64, raw_title: &str) -> bool {
        let Some(idx) = self.index_of_tab(tab_id) else {
            return false;
        };
        let sanitized = Tab::sanitize_title(raw_title);
        if self.tabs[idx].title == sanitized {
            return false;
        }
        self.tabs[idx].title = sanitized;
        self.dirty_session = true;
        true
    }

    /// Moves the tab matching `tab_id` to `to_index` (clamped). Preserves the active tab.
    pub fn move_tab(&mut self, tab_id: u64, to_index: usize) -> bool {
        let Some(from) = self.index_of_tab(tab_id) else {
            return false;
        };
        let target = to_index.min(self.tabs.len() - 1);
        if target == from {
            return false;
        }
        let active_id = self.tabs[self.active_index].id;
        let tab = self.tabs.remove(from);
        self.tabs.insert(target, tab);
        self.active_index = self.index_of_tab(active_id).unwrap_or(0);
        self.dirty_session = true;
        true
    }

    /// Closes the tab at `index`. Records it in closed tab history (unless an empty scratchpad).
    /// If it is the last remaining tab, replaces it with a fresh empty `"Untitled"` tab.
    pub fn close_tab(&mut self, index: usize) -> bool {
        let Some(id) = self.tabs.get(index).map(|t| t.id) else {
            return false;
        };
        !self.close_tabs(&[id]).is_empty()
    }

    /// Closes all tabs matching `tab_ids`, pushing them into `closed_tabs` in tab order with
    /// their indices, applying the survivor active-index rule, and guaranteeing `>= 1` tab.
    pub fn close_tabs(&mut self, tab_ids: &[u64]) -> Vec<Tab> {
        if tab_ids.is_empty() {
            return Vec::new();
        }
        let closing: HashSet<u64> = tab_ids.iter().copied().collect();
        let has_match = self.tabs.iter().any(|t| closing.contains(&t.id));
        if !has_match {
            return Vec::new();
        }

        for (index, tab) in self.tabs.iter().enumerate() {
            if closing.contains(&tab.id) {
                self.closed_tabs.push(tab, index);
            }
        }

        let survivors_before_active = self.tabs[..self.active_index]
            .iter()
            .filter(|t| !closing.contains(&t.id))
            .count();

        let mut removed = Vec::new();
        let mut kept = Vec::with_capacity(self.tabs.len());
        for tab in self.tabs.drain(..) {
            if closing.contains(&tab.id) {
                removed.push(tab);
            } else {
                kept.push(tab);
            }
        }

        if kept.is_empty() {
            let id = self.alloc_tab_id();
            kept.push(Tab::new_untitled(id));
        }

        self.tabs = kept;
        self.active_index = survivors_before_active.min(self.tabs.len() - 1);
        self.dirty_session = true;
        removed
    }

    /// Pops the most recently closed tab entry from history.
    pub fn pop_closed_tab(&mut self) -> Option<ClosedTabEntry> {
        let entry = self.closed_tabs.pop_last()?;
        self.dirty_session = true;
        Some(entry)
    }

    /// Inserts `tab` at `index` (clamped), activates it, ensures a unique non-zero ID, and returns its ID.
    pub fn insert_tab_at(&mut self, mut tab: Tab, index: usize) -> u64 {
        if tab.id == 0 || self.index_of_tab(tab.id).is_some() {
            tab.id = self.alloc_tab_id();
        } else if tab.id >= self.next_tab_id {
            self.next_tab_id = tab.id + 1;
        }
        let target = index.min(self.tabs.len());
        let id = tab.id;
        self.tabs.insert(target, tab);
        self.active_index = target;
        self.dirty_session = true;
        id
    }

    /// Updates the content of the tab matching `tab_id`.
    /// Marks the session dirty only if the content changed. Returns `true` if the tab was found.
    pub fn set_tab_content(&mut self, tab_id: u64, content: &str) -> bool {
        self.set_tab_content_at(tab_id, content, now_unix_secs())
    }

    /// Updates the content of the tab matching `tab_id` using an explicit timestamp.
    pub fn set_tab_content_at(&mut self, tab_id: u64, content: &str, now_secs: f64) -> bool {
        let Some(tab) = self.tabs.iter_mut().find(|t| t.id == tab_id) else {
            return false;
        };
        if tab.update_content(content, now_secs) {
            self.dirty_session = true;
        }
        true
    }

    /// Finds the index of an open tab linked to `path`, optionally excluding `excluding_tab_id`.
    pub fn index_of_tab_linked_to(
        &self,
        path: &Path,
        excluding_tab_id: Option<u64>,
    ) -> Option<usize> {
        self.tabs
            .iter()
            .position(|t| Some(t.id) != excluding_tab_id && t.is_linked_to(path))
    }

    /// Opens a loaded document from `path`: activates an already-linked tab without modifying it,
    /// reuses the active untouched `Untitled` tab, or appends a new tab.
    pub fn open_loaded_file(&mut self, path: &Path, doc: &LoadedDocument) -> OpenFileOutcome {
        if let Some(existing) = self.index_of_tab_linked_to(path, None) {
            if self.active_index != existing {
                self.active_index = existing;
                self.dirty_session = true;
            }
            return OpenFileOutcome::AlreadyOpen(existing);
        }

        if self.active_tab().is_untouched_untitled() {
            let idx = self.active_index;
            let old_id = self.tabs[idx].id;
            self.tabs[idx] = Tab::from_loaded_document(old_id, path, doc);
            self.dirty_session = true;
            return OpenFileOutcome::ReusedUntouched { old_id, index: idx };
        }

        let id = self.alloc_tab_id();
        self.tabs.push(Tab::from_loaded_document(id, path, doc));
        let index = self.tabs.len() - 1;
        self.active_index = index;
        self.dirty_session = true;
        OpenFileOutcome::Appended { id, index }
    }

    pub fn reload_tab(&mut self, tab_id: u64, doc: &LoadedDocument) -> bool {
        let Some(tab) = self.tabs.iter_mut().find(|t| t.id == tab_id) else {
            return false;
        };
        tab.reload(doc);
        self.dirty_session = true;
        true
    }

    pub fn update_disk_baseline(&mut self, tab_id: u64, doc: &LoadedDocument) -> bool {
        let Some(tab) = self.tabs.iter_mut().find(|t| t.id == tab_id) else {
            return false;
        };
        tab.update_disk_baseline(doc);
        self.dirty_session = true;
        true
    }

    pub fn mark_disk_file_missing(&mut self, tab_id: u64) -> bool {
        let Some(tab) = self.tabs.iter_mut().find(|t| t.id == tab_id) else {
            return false;
        };
        tab.mark_disk_file_missing();
        self.dirty_session = true;
        true
    }

    pub fn mark_tab_saved(
        &mut self,
        tab_id: u64,
        path: String,
        version: Option<FileVersion>,
        encoding: TextEncoding,
        saved_content: &str,
    ) -> bool {
        let Some(tab) = self.tabs.iter_mut().find(|t| t.id == tab_id) else {
            return false;
        };
        tab.mark_saved(path, version, encoding, saved_content);
        self.dirty_session = true;
        true
    }

    pub fn set_theme(&mut self, theme: ThemePref) {
        if self.settings.theme != theme {
            self.settings.theme = theme;
            self.dirty_session = true;
        }
    }

    /// Clamps `size` (`0` -> `DEFAULT_FONT_SIZE`, else `MIN_FONT_SIZE..=MAX_FONT_SIZE`),
    /// updates settings, and returns the clamped size.
    pub fn set_font_size(&mut self, size: u8) -> u8 {
        let clamped = Settings::clamp_font_size_u8(size);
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

    pub fn set_font_preset(&mut self, preset: FontPreset) {
        if self.settings.font_preset != preset {
            self.settings.font_preset = preset;
            self.dirty_session = true;
        }
    }

    pub fn set_custom_font(&mut self, custom_font: &str) {
        let trimmed = custom_font.trim();
        if self.settings.custom_font != trimmed {
            self.settings.custom_font = trimmed.to_owned();
            self.dirty_session = true;
        }
    }

    pub fn set_spellcheck(&mut self, enabled: bool) {
        if self.settings.spellcheck != enabled {
            self.settings.spellcheck = enabled;
            self.dirty_session = true;
        }
    }

    pub fn snapshot(&self) -> SessionData {
        SessionData::from_state(
            &self.tabs,
            self.active_index,
            &self.settings,
            &self.closed_tabs,
        )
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

    /// Atomically saves a snapshot copy to `dest` (works even when the engine is read-only).
    pub fn save_copy_to(&self, dest: &Path) -> Result<(), String> {
        let data = self.snapshot();
        session::save_session_copy(dest, &data)
    }

    /// Extracts a pending save job for off-lock disk I/O (used by thread-safe FFI `letters_core_save`).
    pub(crate) fn take_pending_save(&mut self) -> Result<Option<(PathBuf, SessionData)>, String> {
        if !self.dirty_session {
            return Ok(None);
        }
        if self.read_only {
            return Err(
                "Session is read-only because damaged session file could not be preserved"
                    .to_owned(),
            );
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
        fs::canonicalize(&dir).unwrap_or(dir)
    }

    fn loaded_doc(text: &str) -> LoadedDocument {
        LoadedDocument {
            text: text.to_owned(),
            encoding: TextEncoding::Utf8,
            version: None,
        }
    }

    #[test]
    fn always_has_at_least_one_tab_including_closing_last_tab() {
        let mut engine = Engine::load_or_default(None);
        assert_eq!(engine.tab_count(), 1);
        assert_eq!(engine.active_index(), 0);
        assert_eq!(engine.active_tab().title, DEFAULT_TAB_TITLE);
        assert_eq!(engine.active_tab().content, "");
        assert!(engine.active_tab().is_untouched_untitled());

        let first_id = engine.active_tab().id;
        assert!(engine.set_tab_content(first_id, "some scratch text"));
        assert!(engine.is_dirty());
        assert!(!engine.active_tab().dirty, "scratchpads are never dirty");
        assert!(engine.active_tab().edited_at_secs.is_some());
        assert_eq!(engine.active_tab().revision, 1);

        // Closing the last remaining tab replaces it with a fresh empty Untitled tab with a new id
        // and records the non-empty scratchpad in closed history.
        assert!(engine.close_tab(0));
        assert_eq!(engine.tab_count(), 1);
        assert_eq!(engine.active_index(), 0);
        assert_ne!(engine.active_tab().id, first_id);
        assert_eq!(engine.active_tab().title, DEFAULT_TAB_TITLE);
        assert_eq!(engine.active_tab().content, "");
        assert_eq!(engine.closed_tabs().len(), 1);
        assert_eq!(
            engine.closed_tabs().entries()[0].tab.content,
            "some scratch text"
        );

        // Out-of-bounds close returns false.
        assert!(!engine.close_tab(1));
        assert!(!engine.close_tab(99));
    }

    #[test]
    fn active_index_clamping_on_close_and_load() {
        let dir = temp_dir("active-clamp");
        let path = dir.join("core-session.json");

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
        assert_eq!(engine.load_status(), SessionLoadStatus::Loaded);
        assert_eq!(engine.tab_count(), 3);
        assert_eq!(engine.active_index(), 2);
        assert_eq!(engine.tab(0).unwrap().title, DEFAULT_TAB_TITLE);
        assert_eq!(engine.tab(1).unwrap().title, "Notes");
        assert_eq!(engine.settings().theme, ThemePref::Dark);
        assert_eq!(engine.settings().font_size, MAX_FONT_SIZE);

        assert!(!engine.select_tab(2));
        assert!(!engine.select_tab(3));
        assert!(!engine.is_dirty());

        assert!(engine.select_tab(1));
        assert_eq!(engine.active_index(), 1);
        assert!(engine.close_tab(0));
        assert_eq!(engine.active_index(), 0);
        assert_eq!(engine.active_tab().title, "Notes");

        assert!(engine.select_tab(1));
        assert!(engine.close_tab(1));
        assert_eq!(engine.tab_count(), 1);
        assert_eq!(engine.active_index(), 0);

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

        assert_eq!(engine.set_font_size(0), DEFAULT_FONT_SIZE);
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
    fn settings_tolerant_decoding_and_normalization() {
        let json = r#"{
            "theme": "  DARK \n",
            "font_size": 18.6,
            "font_preset": "MonoSpace",
            "custom_font": "  Menlo  ",
            "spellcheck": false
        }"#;
        let parsed: Settings = serde_json::from_str(json).unwrap();
        assert_eq!(parsed.theme, ThemePref::Dark);
        assert_eq!(parsed.font_size, 19);
        assert_eq!(parsed.font_preset, FontPreset::Mono);
        assert_eq!(parsed.custom_font, "Menlo");
        assert!(!parsed.spellcheck);

        // Zero or negative font size resets to default 15; bogus strings fall back to defaults.
        let bad: Settings = serde_json::from_str(
            r#"{"theme":"bogus","font_size":0,"font_preset":"comic","custom_font":123,"spellcheck":"no"}"#,
        )
        .unwrap();
        assert_eq!(bad, Settings::default());

        let neg: Settings = serde_json::from_str(r#"{"font_size":-5}"#).unwrap();
        assert_eq!(neg.font_size, DEFAULT_FONT_SIZE);
    }

    #[test]
    fn session_v2_round_trip_and_v1_compat() {
        let dir = temp_dir("roundtrip-v2");
        let path = dir.join("nested").join("core-session.json");

        let mut engine = Engine::load_or_default(Some(path.clone()));
        let id1 = engine.active_tab().id;
        assert!(engine.set_tab_content_at(id1, "Quick thought", 1_700_000_000.5));

        let version = FileVersion {
            mtime_secs: 1_700_000_123,
            mtime_nanos: 456_789_000,
            size: 7,
        };
        let doc = LoadedDocument {
            text: "# Hello".to_owned(),
            encoding: TextEncoding::Utf16Le,
            version: Some(version),
        };
        let OpenFileOutcome::Appended { id: id2, .. } =
            engine.open_loaded_file(Path::new("/tmp/notes.md"), &doc)
        else {
            panic!("expected appended");
        };
        engine.set_tab_content(id2, "# Hello edited");
        assert!(engine.tab(1).unwrap().dirty);

        let id3 = engine.new_tab();
        engine.rename_tab(id3, "Old");
        engine.set_tab_content(id3, "closed draft");
        assert!(engine.close_tab(2));

        engine.set_theme(ThemePref::Dark);
        engine.set_font_size(19);
        engine.set_font_preset(FontPreset::Mono);
        engine.set_custom_font("  Menlo ");
        engine.set_spellcheck(false);

        engine.save_if_dirty().unwrap();
        assert!(!engine.is_dirty());

        let raw: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        assert_eq!(raw["version"], SESSION_SCHEMA_VERSION);

        let reloaded = Engine::load_or_default(Some(path.clone()));
        assert_eq!(reloaded.load_status(), SessionLoadStatus::Loaded);
        assert_eq!(reloaded.tab_count(), 2);
        assert_eq!(reloaded.tab(0).unwrap().content, "Quick thought");
        assert!(!reloaded.tab(0).unwrap().dirty);
        assert_eq!(reloaded.tab(1).unwrap().content, "# Hello edited");
        assert!(reloaded.tab(1).unwrap().dirty);
        assert!(reloaded.tab(1).unwrap().disk_snapshot.is_none());
        assert_eq!(reloaded.tab(1).unwrap().disk_version, Some(version));
        assert_eq!(reloaded.tab(1).unwrap().encoding, TextEncoding::Utf16Le);
        assert_eq!(reloaded.closed_tabs().len(), 1);
        assert_eq!(
            reloaded.closed_tabs().entries()[0].tab.content,
            "closed draft"
        );
        assert_eq!(reloaded.settings().theme, ThemePref::Dark);
        assert_eq!(reloaded.settings().font_size, 19);
        assert_eq!(reloaded.settings().font_preset, FontPreset::Mono);
        assert_eq!(reloaded.settings().custom_font, "Menlo");
        assert!(!reloaded.settings().spellcheck);
        for file in [path.clone(), session::backup_path(&path)] {
            assert!(file.exists());
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                let mode = fs::metadata(&file).unwrap().permissions().mode();
                assert_eq!(mode & 0o777, 0o600, "drafts are private to the user");
            }
        }

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn session_decoding_tolerates_invalid_fields_and_preserves_trailing_spaces() {
        let dir = temp_dir("tolerant");
        let path = dir.join("core-session.json");
        let raw = r#"{
          "tabs": [{ "title": "  Notes\n", "content": "x", "file_path": "/tmp/a b.txt ", "dirty": false }],
          "active_tab": 7,
          "settings": { "font_size": 999, "theme": "bogus" },
          "unknown_future_field": { "nested": [1, 2, 3] }
        }"#;
        fs::write(&path, raw).unwrap();

        let engine = Engine::load_or_default(Some(path));
        assert_eq!(engine.load_status(), SessionLoadStatus::Loaded);
        assert_eq!(engine.tab(0).unwrap().title, "Notes");
        assert_eq!(
            engine.tab(0).unwrap().file_path.as_deref(),
            Some("/tmp/a b.txt ")
        );
        assert_eq!(engine.active_index(), 0);
        assert_eq!(engine.settings().font_size, MAX_FONT_SIZE);
        assert_eq!(engine.settings().theme, ThemePref::Auto);

        let fresh = Engine::load_or_default(Some(dir.join("missing.json")));
        assert_eq!(fresh.load_status(), SessionLoadStatus::Fresh);
        assert_eq!(fresh.tab_count(), 1);
        assert_eq!(fresh.tab(0).unwrap().title, DEFAULT_TAB_TITLE);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn partially_corrupt_session_keeps_valid_drafts_and_copies_damaged() {
        let dir = temp_dir("partial-corrupt");
        let path = dir.join("core-session.json");
        let json = r#"{"tabs": [{"title": "Draft", "content": "precious"}, null, {"title": "Bad", "content": 5}, {"title": "No content"}], "active_tab": 0}"#;
        fs::write(&path, json).unwrap();

        let engine = Engine::load_or_default(Some(path.clone()));
        assert_eq!(engine.load_status(), SessionLoadStatus::Recovered);
        assert_eq!(engine.load_skipped_entries(), 3);
        assert!(!engine.is_read_only());
        assert_eq!(engine.tab_count(), 1);
        assert_eq!(engine.tab(0).unwrap().content, "precious");
        let damaged = engine.damaged_copy_path().unwrap();
        assert!(
            damaged
                .file_name()
                .unwrap()
                .to_string_lossy()
                .starts_with("core-session.damaged-")
        );
        assert_eq!(fs::read_to_string(damaged).unwrap(), json);
        assert_eq!(fs::read_to_string(&path).unwrap(), json);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn malformed_history_entries_count_as_damage() {
        let dir = temp_dir("bad-history");
        let path = dir.join("core-session.json");
        let json = r#"{"tabs":[{"content":"a"}],"recently_closed":[{"tab":{"content":"kept draft"},"index":0},{"tab":{"content":"closed draft"},"index":"zero"}]}"#;
        fs::write(&path, json).unwrap();

        let engine = Engine::load_or_default(Some(path.clone()));
        assert_eq!(engine.load_status(), SessionLoadStatus::Recovered);
        assert_eq!(engine.load_skipped_entries(), 1);
        assert_eq!(engine.closed_tabs().len(), 1);
        assert_eq!(engine.closed_tabs().entries()[0].tab.content, "kept draft");
        let damaged = engine.damaged_copy_path().unwrap();
        assert_eq!(fs::read_to_string(damaged).unwrap(), json);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn session_without_tabs_and_undecodable_fallback_to_backup() {
        let dir = temp_dir("backup-fallback");
        let path = dir.join("core-session.json");
        let backup = session::backup_path(&path);

        let mut engine = Engine::load_or_default(Some(path.clone()));
        let id = engine.active_tab().id;
        engine.set_tab_content(id, "good draft");
        engine.save_now().unwrap();
        // Clean load writes backup.
        let clean = Engine::load_or_default(Some(path.clone()));
        assert_eq!(clean.load_status(), SessionLoadStatus::Loaded);
        let good_backup = fs::read(&backup).unwrap();

        for bad in [
            "{not valid json!!!",
            "{}",
            r#"{"tabs":null}"#,
            r#"{"tabs":[]}"#,
            r#"{"tabs":[5]}"#,
        ] {
            fs::write(&path, bad).unwrap();
            let recovered = Engine::load_or_default(Some(path.clone()));
            assert_eq!(
                recovered.load_status(),
                SessionLoadStatus::Recovered,
                "{bad}"
            );
            assert_eq!(recovered.active_tab().content, "good draft", "{bad}");
            assert!(recovered.damaged_copy_path().is_some(), "{bad}");
            assert!(!recovered.is_read_only(), "{bad}");
            assert_eq!(fs::read(&backup).unwrap(), good_backup);
        }

        // Removing primary session recovers from backup.
        fs::remove_file(&path).unwrap();
        let from_backup = Engine::load_or_default(Some(path.clone()));
        assert_eq!(from_backup.load_status(), SessionLoadStatus::Recovered);
        assert_eq!(from_backup.active_tab().content, "good draft");
        assert!(from_backup.damaged_copy_path().is_none());

        // Undecodable primary + missing backup -> Failed, still writable because damaged copy succeeded.
        fs::write(&path, "{broken").unwrap();
        fs::remove_file(&backup).unwrap();
        let failed = Engine::load_or_default(Some(path.clone()));
        assert_eq!(failed.load_status(), SessionLoadStatus::Failed);
        assert!(failed.damaged_copy_path().is_some());
        assert!(!failed.is_read_only());
        assert!(failed.load_error().is_some());

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn tab_dirty_undo_in_flight_save_and_missing_file_semantics() {
        let dir = temp_dir("dirty-semantics");
        let file = dir.join("important.txt");
        let original = "Original content on disk";
        file_io::write_document(original, TextEncoding::Utf8, &file).unwrap();

        let mut engine = Engine::load_or_default(None);
        let doc = file_io::read_document(&file).unwrap();
        let initial_id = engine.active_tab().id;
        assert_eq!(
            engine.open_loaded_file(&file, &doc),
            OpenFileOutcome::ReusedUntouched {
                old_id: initial_id,
                index: 0
            }
        );
        assert!(!engine.active_tab().dirty);
        assert_eq!(engine.active_tab().title, "important.txt");

        // Edit makes it dirty.
        engine.set_tab_content(initial_id, "edited");
        assert!(engine.active_tab().dirty);

        // Undo back to disk snapshot clears dirty!
        engine.set_tab_content(initial_id, original);
        assert!(!engine.active_tab().dirty);

        // Edits made during an async save stay dirty!
        engine.set_tab_content(initial_id, "v2");
        engine.set_tab_content(initial_id, "v3");
        engine.mark_tab_saved(
            initial_id,
            file.to_string_lossy().into_owned(),
            None,
            TextEncoding::Utf8,
            "v2",
        );
        assert!(engine.active_tab().dirty);
        assert_eq!(engine.active_tab().disk_snapshot.as_deref(), Some("v2"));

        // Missing file keeps disk_version intact and marks dirty.
        let v = file_io::write_document("saved", TextEncoding::Utf8, &file).unwrap();
        let doc2 = file_io::read_document(&file).unwrap();
        engine.reload_tab(initial_id, &doc2);
        assert!(!engine.active_tab().dirty);
        assert_eq!(engine.active_tab().disk_version, v);

        fs::remove_file(&file).unwrap();
        engine.mark_disk_file_missing(initial_id);
        assert!(engine.active_tab().dirty);
        assert!(engine.active_tab().disk_snapshot.is_none());
        assert_eq!(engine.active_tab().disk_version, v);

        // Restored dirty tab gets disk baseline without losing content.
        let restored = PersistedTab {
            title: "x.txt".to_owned(),
            content: "draft".to_owned(),
            file_path: Some("/tmp/x.txt".to_owned()),
            dirty: true,
            ..PersistedTab::default()
        }
        .into_tab(10);
        assert!(restored.dirty);
        assert!(restored.disk_snapshot.is_none());
        let mut r = restored;
        r.update_disk_baseline(&loaded_doc("draft"));
        assert!(!r.dirty);
        assert_eq!(r.content, "draft");

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn closed_tab_history_draft_retention_and_file_ref_fifo_eviction() {
        let mut history = ClosedTabHistory::new();
        history.push(&Tab::new_untitled(1), 0);
        assert!(history.is_empty(), "empty scratchpads are ignored");

        // Non-empty scratchpad drafts are never evicted automatically.
        for i in 0..25usize {
            let mut t = Tab::new_untitled((i as u64) + 1);
            t.title = format!("Note {i}");
            t.content = format!("text {i}");
            history.push(&t, i);
        }
        assert_eq!(history.len(), 25);

        // Disk-backed tab stored as path reference with empty content & clean.
        let file_tab = Tab::from_loaded_document(
            99,
            Path::new("/tmp/ref.txt"),
            &loaded_doc("big file contents"),
        );
        history.push(&file_tab, 3);
        let popped = history.pop_last().unwrap();
        assert!(popped.is_file_reference());
        assert!(popped.tab.content.is_empty());
        assert!(!popped.tab.dirty);
        assert_eq!(popped.tab.file_path.as_deref(), Some("/tmp/ref.txt"));

        // File references are FIFO evicted at limit while preserving drafts.
        let mut h2 = ClosedTabHistory::new();
        let mut draft = Tab::new_untitled(1);
        draft.content = "precious draft".to_owned();
        h2.push(&draft, 0);

        for i in 0..(CLOSED_FILE_REF_LIMIT + 5) {
            let p = PathBuf::from(format!("/tmp/f{i}.txt"));
            let ft = Tab::from_loaded_document((i as u64) + 2, &p, &loaded_doc("x"));
            h2.push(&ft, 0);
        }
        assert_eq!(h2.entries()[0].tab.content, "precious draft");
        assert_eq!(
            h2.entries()
                .iter()
                .filter(|e| e.is_file_reference())
                .count(),
            CLOSED_FILE_REF_LIMIT
        );
        assert_eq!(
            h2.entries().last().unwrap().tab.file_path.as_deref(),
            Some("/tmp/f24.txt")
        );
        assert_eq!(
            h2.entries()[1].tab.file_path.as_deref(),
            Some("/tmp/f5.txt")
        );
    }

    #[test]
    fn tab_lifecycle_navigation_move_rename_and_multi_close() {
        let mut engine = Engine::load_or_default(None);
        let id0 = engine.active_tab().id;
        engine.set_tab_content(id0, "0");
        let id1 = engine.new_tab();
        engine.set_tab_content(id1, "1");
        let id2 = engine.new_tab();
        engine.set_tab_content(id2, "2");
        let id3 = engine.new_tab();
        engine.set_tab_content(id3, "3");
        let id4 = engine.new_tab();
        engine.set_tab_content(id4, "4");

        // Move tab preserves active tab.
        assert!(engine.select_tab(1));
        assert!(engine.move_tab(id0, 3));
        assert_eq!(
            engine
                .tabs()
                .iter()
                .map(|t| t.content.as_str())
                .collect::<Vec<_>>(),
            vec!["1", "2", "3", "0", "4"]
        );
        assert_eq!(engine.active_tab().id, id1);
        // Move back to original order.
        assert!(engine.move_tab(id0, 0));

        // Shortcuts and wrap navigation.
        assert!(engine.select_tab_shortcut(1));
        assert_eq!(engine.active_index(), 0);
        assert!(engine.select_tab_shortcut(9));
        assert_eq!(engine.active_index(), 4);
        assert!(engine.select_next_tab());
        assert_eq!(engine.active_index(), 0);
        assert!(engine.select_prev_tab());
        assert_eq!(engine.active_index(), 4);

        // Rename sanitizes newlines/whitespace.
        assert!(engine.rename_tab(id1, "  Daily\nNotes  "));
        assert_eq!(engine.tab_by_id(id1).unwrap().title, "Daily Notes");
        assert!(engine.rename_tab(id1, "   "));
        assert_eq!(engine.tab_by_id(id1).unwrap().title, DEFAULT_TAB_TITLE);

        // Multi-close with active=3 closing [1, 3] activates next survivor ("4").
        assert!(engine.select_tab(3));
        let removed = engine.close_tabs(&[id1, id3]);
        assert_eq!(
            removed
                .iter()
                .map(|t| t.content.as_str())
                .collect::<Vec<_>>(),
            vec!["1", "3"]
        );
        assert_eq!(
            engine
                .tabs()
                .iter()
                .map(|t| t.content.as_str())
                .collect::<Vec<_>>(),
            vec!["0", "2", "4"]
        );
        assert_eq!(engine.active_tab().content, "4");

        // Closing all remaining tabs leaves one untouched Untitled tab.
        let remaining_ids: Vec<u64> = engine.tabs().iter().map(|t| t.id).collect();
        engine.close_tabs(&remaining_ids);
        assert_eq!(engine.tab_count(), 1);
        assert!(engine.active_tab().is_untouched_untitled());
    }

    #[cfg(unix)]
    #[test]
    fn save_as_destination_open_in_another_tab_is_detected() {
        use std::os::unix::fs::symlink;
        let dir = temp_dir("alias-detect");
        let target = dir.join("shared.txt");
        let link = dir.join("link.txt");
        file_io::write_document("a", TextEncoding::Utf8, &target).unwrap();
        symlink(&target, &link).unwrap();

        let mut engine = Engine::load_or_default(None);
        let doc = file_io::read_document(&target).unwrap();
        engine.open_loaded_file(&target, &doc);
        let owner = engine.active_tab().id;
        let other = engine.new_tab();

        let aliases = [
            target.clone(),
            link.clone(),
            dir.join("sub/../shared.txt"),
            dir.join("./shared.txt"),
        ];
        for alias in &aliases {
            assert_eq!(engine.index_of_tab_linked_to(alias, Some(other)), Some(0));
            assert_eq!(engine.index_of_tab_linked_to(alias, Some(owner)), None);
        }

        assert_eq!(
            engine.open_loaded_file(&link, &loaded_doc("a")),
            OpenFileOutcome::AlreadyOpen(0)
        );
        assert_eq!(engine.tab_count(), 2);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn session_autosave_never_overwrites_disk_file_and_failed_write_errors() {
        let dir = temp_dir("autosave-safety");
        let disk_file = dir.join("important.txt");
        let session_path = dir.join("core-session.json");
        let original = "Original content on disk - MUST NOT BE OVERWRITTEN";
        file_io::write_document(original, TextEncoding::Utf8, &disk_file).unwrap();

        let mut engine = Engine::load_or_default(Some(session_path.clone()));
        let doc = file_io::read_document(&disk_file).unwrap();
        engine.open_loaded_file(&disk_file, &doc);
        let id = engine.active_tab().id;
        engine.set_tab_content(id, "EDITED IN MEMORY ONLY");
        assert!(engine.active_tab().dirty);

        engine.save_now().unwrap();
        assert_eq!(file_io::read_document(&disk_file).unwrap().text, original);

        let restored = Engine::load_or_default(Some(session_path));
        assert_eq!(restored.active_tab().content, "EDITED IN MEMORY ONLY");
        assert!(restored.active_tab().dirty);

        // Saving into a path whose parent is a regular file returns an error.
        let blocker = dir.join("not-a-dir");
        fs::write(&blocker, b"").unwrap();
        assert!(
            session::save_session_to(&blocker.join("core-session.json"), &engine.snapshot())
                .is_err()
        );

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn file_returning_changed_after_missing_preserves_version_for_conflict() {
        let dir = temp_dir("missing-conflict");
        let disk_file = dir.join("gone.txt");
        let session_path = dir.join("core-session.json");
        let version = file_io::write_document("original", TextEncoding::Utf8, &disk_file).unwrap();

        let mut engine = Engine::load_or_default(Some(session_path.clone()));
        let doc = file_io::read_document(&disk_file).unwrap();
        engine.open_loaded_file(&disk_file, &doc);
        let id = engine.active_tab().id;
        fs::remove_file(&disk_file).unwrap();
        engine.mark_disk_file_missing(id);
        engine.save_now().unwrap();

        // File reappears with different content before reload.
        fs::write(&disk_file, "written elsewhere").unwrap();
        let restored = Engine::load_or_default(Some(session_path));
        assert!(restored.active_tab().dirty);
        assert_eq!(restored.active_tab().content, "original");
        assert_eq!(restored.active_tab().disk_version, version);
        assert_ne!(
            file_io::current_version(&disk_file),
            restored.active_tab().disk_version
        );

        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(unix)]
    #[test]
    fn read_only_mode_when_damaged_session_cannot_be_preserved() {
        use std::os::unix::fs::PermissionsExt;

        let dir = temp_dir("readonly-dir");
        let locked = dir.join("locked");
        fs::create_dir_all(&locked).unwrap();
        let path = locked.join("core-session.json");
        fs::write(&path, r#"{"tabs":[{"title":"Kept","content":"ok"}, null]}"#).unwrap();

        // Make directory read-only so preserve_damaged cannot write a sibling file.
        fs::set_permissions(&locked, fs::Permissions::from_mode(0o555)).unwrap();

        let mut engine = Engine::load_or_default(Some(path.clone()));
        assert_eq!(engine.load_status(), SessionLoadStatus::Failed);
        assert!(engine.is_read_only());
        assert!(engine.damaged_copy_path().is_none());
        assert_eq!(engine.load_skipped_entries(), 1);
        assert_eq!(engine.active_tab().content, "ok");

        // Primary save is blocked in read-only mode, while save_copy_to works.
        assert!(engine.save_now().is_err());
        let export = dir.join("exported.json");
        engine.save_copy_to(&export).unwrap();
        assert!(export.exists());

        fs::set_permissions(&locked, fs::Permissions::from_mode(0o755)).unwrap();
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn suggested_save_filename_rules() {
        let mut t = Tab::new_untitled(1);
        assert_eq!(t.suggested_save_filename(), "Untitled.txt");
        t.title = "notes.md".to_owned();
        assert_eq!(t.suggested_save_filename(), "notes.md");
        t.title = "v1.2 notes".to_owned();
        assert_eq!(t.suggested_save_filename(), "v1.2 notes.txt");
        t.title = "12/21".to_owned();
        assert_eq!(t.suggested_save_filename(), "12-21.txt");
        t.file_path = Some("/tmp/actual file.rs".to_owned());
        assert_eq!(t.suggested_save_filename(), "actual file.rs");
    }
}
