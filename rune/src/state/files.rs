//! Disk file open, deferred load, launch refresh, save/save-as, conflict resolution, and reveal.

use std::path::{Path, PathBuf};

use rune::{FileDialogOptions, MessageButton, MessageDialog, Tx};

use crate::model::{Tab, content_fingerprint};
use crate::session::{
    Document, FileVersion, WriteOutcome, file_version, read_document, read_document_if_exists,
    read_files_for_open, write_document,
};

use super::{LettersState, TabDrag};

enum RestoredOutcome {
    Read(Option<Result<Document, String>>),
    DeferredVersion(Option<FileVersion>),
}

impl LettersState {
    fn tab_parent_dir(tab: &Tab) -> Option<PathBuf> {
        tab.file_path
            .as_ref()
            .and_then(|p| p.parent())
            .map(|p| p.to_path_buf())
    }

    /// Opens any file; files that aren't plain text are refused when read.
    pub fn open_file_dialog(&mut self, tx: &mut Tx) {
        let opts = FileDialogOptions {
            title: "Open Files".into(),
            directory: Self::tab_parent_dir(self.active_tab()),
            ..Default::default()
        };
        tx.open_files(opts, |s: &mut LettersState, result, tx| match result {
            Ok(Some(paths)) => s.open_paths(&paths, tx),
            Ok(None) => {}
            Err(err) => s.set_notice(format!("Open failed: {err}"), true, tx),
        });
    }

    pub(super) fn tab_index_for_path(&self, path: &Path) -> Option<usize> {
        self.tabs
            .iter()
            .position(|t| t.file_path.as_deref() == Some(path))
    }

    /// Opens `paths` in tabs, read on the disk thread. A file already open is switched to and
    /// checked for changes on disk.
    pub fn open_paths(&mut self, paths: &[PathBuf], tx: &mut Tx) {
        let mut to_read: Vec<PathBuf> = Vec::new();
        for path in paths {
            if let Some(idx) = self.tab_index_for_path(path) {
                self.select_tab(idx, tx);
            }
            if !to_read.contains(path) {
                to_read.push(path.clone());
            }
        }
        if to_read.is_empty() {
            return;
        }
        self.run_io(
            tx,
            move || read_files_for_open(to_read),
            |s, opened, tx| {
                for (path, doc) in opened {
                    s.finish_open(path, doc, tx);
                }
                true
            },
        );
    }

    fn finish_open(&mut self, path: PathBuf, doc: Result<Document, String>, tx: &mut Tx) {
        let doc = match doc {
            Ok(doc) => doc,
            Err(err) => return self.set_notice(err, true, tx),
        };
        if let Some(idx) = self.tab_index_for_path(&path) {
            self.select_tab(idx, tx);
            return self.reconcile(idx, doc, tx);
        }
        if self.active_tab().is_untouched_untitled() {
            let id = self.active_tab().id;
            self.tabs[self.active] = Tab::from_document(id, path, doc);
        } else {
            let id = self.alloc_tab_id();
            self.tabs.push(Tab::from_document(id, path, doc));
            self.active = self.tabs.len() - 1;
        }
        self.tab_drag = TabDrag::Idle;
        self.tab_drag_offset.set([0.0, 0.0]);
        self.show_active_tab(tx);
    }

    /// A file that is already open was opened again: pick up changes on disk, asking first
    /// rather than dropping unsaved edits.
    fn reconcile(&mut self, idx: usize, doc: Document, tx: &mut Tx) {
        if self.can_apply_deferred(idx) {
            self.apply_deferred_to_tab(idx, doc, tx);
            return;
        }
        let tab = &self.tabs[idx];
        if doc.version == tab.disk_version {
            return;
        }
        if tab.dirty {
            let reload = MessageDialog::warning(format!("“{}” changed on disk", tab.title))
                .detail("Keep your edits or reload the file?")
                .button(MessageButton::default_action("Keep Edits"))
                .button(MessageButton::destructive("Reload"))
                .show();
            if reload != Some(1) {
                return;
            }
        }
        self.apply_to_tab(idx, doc, tx);
    }

    fn can_apply_deferred(&self, idx: usize) -> bool {
        let tab = &self.tabs[idx];
        tab.deferred_load && !tab.dirty && tab.edit.text.is_empty()
    }

    fn apply_deferred_to_tab(&mut self, idx: usize, doc: Document, tx: &mut Tx) {
        let is_active = idx == self.active.min(self.tabs.len() - 1);
        self.tabs[idx].apply_deferred_document(doc);
        tx.instant();
        if is_active && self.find.open {
            self.schedule_find(Some(0), false, tx);
        }
        self.sync_window_title(tx);
    }

    fn apply_to_tab(&mut self, idx: usize, doc: Document, tx: &mut Tx) {
        self.tabs[idx].apply_document(doc);
        if idx == self.active.min(self.tabs.len() - 1) && self.find.open {
            let caret = self.active_tab().edit.focus;
            self.schedule_find(Some(caret), false, tx);
        }
        self.sync_window_title(tx);
        self.schedule_autosave(tx);
    }

    fn reload_tab(&mut self, tab_id: u64, tx: &mut Tx) {
        let Some(path) = self
            .tab_index(tab_id)
            .and_then(|i| self.tabs[i].file_path.clone())
        else {
            return;
        };
        self.run_io(
            tx,
            move || read_document(&path),
            move |s, doc, tx| {
                match (doc, s.tab_index(tab_id)) {
                    (Ok(doc), Some(idx)) => s.apply_to_tab(idx, doc, tx),
                    (Err(err), _) => s.set_notice(err, true, tx),
                    _ => {}
                }
                true
            },
        );
    }

    /// Asynchronously loads a deferred (unloaded or evicted) disk-backed tab when selected.
    pub(super) fn load_deferred_tab(&mut self, tab_id: u64, tx: &mut Tx) {
        if self.disk.is_none() {
            return;
        }
        let Some(idx) = self.tab_index(tab_id) else {
            return;
        };
        let tab = &self.tabs[idx];
        if !tab.deferred_load {
            return;
        }
        let Some(path) = tab.file_path.clone() else {
            return;
        };
        self.run_io(
            tx,
            move || read_document_if_exists(&path),
            move |s, found, tx| s.finish_deferred_load(tab_id, found, tx),
        );
    }

    fn finish_deferred_load(
        &mut self,
        tab_id: u64,
        found: Option<Result<Document, String>>,
        tx: &mut Tx,
    ) -> bool {
        let Some(idx) = self.tab_index(tab_id) else {
            return false;
        };
        match found {
            Some(Ok(doc)) if self.can_apply_deferred(idx) => {
                self.apply_deferred_to_tab(idx, doc, tx);
                true
            }
            Some(Ok(_)) => false,
            Some(Err(err)) => {
                self.set_notice(err, true, tx);
                true
            }
            None => {
                if !self.tabs[idx].deferred_load {
                    return false;
                }
                self.tabs[idx].mark_file_missing();
                self.sync_window_title(tx);
                self.schedule_autosave(tx);
                true
            }
        }
    }

    /// After launch: reload clean tabs whose file changed, load the active deferred tab from disk,
    /// stat inactive deferred tabs without pulling their text into RAM, read disk baselines for
    /// unsaved tabs (so undoing back clears the dirty dot), and mark tabs whose file is gone.
    pub fn refresh_restored_tabs(&mut self, tx: &mut Tx) {
        type Restored = (u64, PathBuf, Option<FileVersion>, bool, bool, bool);
        let active_id = self.active_tab().id;
        let restored: Vec<Restored> = self
            .tabs
            .iter()
            .filter_map(|t| {
                Some((
                    t.id,
                    t.file_path.clone()?,
                    t.disk_version,
                    t.dirty,
                    t.deferred_load,
                    t.id == active_id,
                ))
            })
            .collect();
        if restored.is_empty() {
            return;
        }
        self.run_io(
            tx,
            move || {
                restored
                    .into_iter()
                    .filter_map(|(id, path, version, dirty, deferred, is_active)| {
                        // Inactive deferred tabs stay unloaded: only stat them so missing files
                        // and mtime updates are caught without loading large bodies into RAM.
                        if deferred && !is_active {
                            let current = file_version(&path);
                            if current == version && current.is_some() {
                                return None;
                            }
                            return Some((
                                id,
                                version,
                                dirty,
                                RestoredOutcome::DeferredVersion(current),
                            ));
                        }
                        if !deferred
                            && !dirty
                            && version.is_some()
                            && file_version(&path) == version
                        {
                            return None;
                        }
                        let found = read_document_if_exists(&path);
                        Some((id, version, dirty, RestoredOutcome::Read(found)))
                    })
                    .collect::<Vec<_>>()
            },
            |s, results, tx| {
                let mut changed = false;
                let mut persist = false;
                for (id, version, was_dirty, outcome) in results {
                    let Some(idx) = s.tab_index(id) else {
                        continue;
                    };
                    // Saved or reloaded in the meantime.
                    if s.tabs[idx].disk_version != version {
                        continue;
                    }
                    match outcome {
                        RestoredOutcome::DeferredVersion(Some(new_version)) => {
                            if s.can_apply_deferred(idx) {
                                s.tabs[idx].disk_version = Some(new_version);
                                s.tabs[idx].last_edited = Some(new_version.modified_secs);
                                persist = true;
                            }
                        }
                        RestoredOutcome::DeferredVersion(None) => {
                            if s.tabs[idx].deferred_load {
                                s.tabs[idx].mark_file_missing();
                                changed = true;
                                persist = true;
                            }
                        }
                        // A file changed since the draft keeps its old version: Save then asks.
                        RestoredOutcome::Read(Some(Ok(doc))) if was_dirty => {
                            if version.is_none() || doc.version == version {
                                s.tabs[idx].update_baseline(doc);
                                changed = true;
                                persist = true;
                            }
                        }
                        RestoredOutcome::Read(Some(Ok(doc))) if s.can_apply_deferred(idx) => {
                            let version_changed = doc.version != version;
                            s.apply_deferred_to_tab(idx, doc, tx);
                            changed = true;
                            if version_changed {
                                persist = true;
                            }
                        }
                        RestoredOutcome::Read(Some(Ok(doc))) => {
                            if !s.tabs[idx].dirty && doc.version != version {
                                s.apply_to_tab(idx, doc, tx);
                                changed = true;
                                persist = true;
                            }
                        }
                        RestoredOutcome::Read(Some(Err(_))) => {}
                        RestoredOutcome::Read(None) => {
                            s.tabs[idx].mark_file_missing();
                            changed = true;
                            persist = true;
                        }
                    }
                }
                if changed {
                    s.sync_window_title(tx);
                }
                if persist {
                    s.schedule_autosave(tx);
                }
                changed
            },
        );
    }

    /// Once the first frame is up (`App::on_ready`): report a session problem and check files.
    pub fn on_launched(&mut self, tx: &mut Tx) {
        if let Some((message, detail)) = self.session_problem.take() {
            MessageDialog::warning(message).detail(detail).show();
        }
        self.refresh_restored_tabs(tx);
    }

    pub fn save_active(&mut self, tx: &mut Tx) {
        let id = self.active_tab().id;
        self.save_tab(id, false, tx);
    }

    pub fn save_active_as(&mut self, tx: &mut Tx) {
        let id = self.active_tab().id;
        self.save_tab_as(id, false, tx);
    }

    pub fn save_tab_by_id(&mut self, tab_id: u64, tx: &mut Tx) {
        self.save_tab(tab_id, false, tx);
    }

    /// Saves to the linked file (Save As for scratchpads). With `then_close`, the tab closes
    /// once saved.
    pub(super) fn save_tab(&mut self, tab_id: u64, then_close: bool, tx: &mut Tx) {
        let Some(idx) = self.tab_index(tab_id) else {
            return;
        };
        match self.tabs[idx].file_path.clone() {
            Some(path) => self.write_tab(tab_id, path, false, then_close, tx),
            None => self.save_tab_as(tab_id, then_close, tx),
        }
    }

    fn save_tab_as(&mut self, tab_id: u64, then_close: bool, tx: &mut Tx) {
        let Some(idx) = self.tab_index(tab_id) else {
            return;
        };
        let tab = &self.tabs[idx];
        let opts = FileDialogOptions {
            title: "Save As".into(),
            file_name: Some(tab.suggested_file_name()),
            directory: Self::tab_parent_dir(tab),
            ..Default::default()
        }
        .filter("Plain Text", &["txt"])
        .filter("Markdown", &["md"]);
        tx.save_file(opts, move |s: &mut LettersState, result, tx| match result {
            Ok(Some(path)) => s.write_tab(tab_id, path, true, then_close, tx),
            Ok(None) => {}
            Err(err) => s.set_notice(format!("Save failed: {err}"), true, tx),
        });
    }

    /// Writes tab `tab_id`'s current text to `path` on the disk thread. Unless `overwrite`, a
    /// file changed by another app since it was read isn't touched: the user is asked.
    fn write_tab(
        &mut self,
        tab_id: u64,
        path: PathBuf,
        overwrite: bool,
        then_close: bool,
        tx: &mut Tx,
    ) {
        let Some(idx) = self.tab_index(tab_id) else {
            return;
        };
        let tab = &self.tabs[idx];
        let content = tab.edit.text.clone();
        let written_hash = content_fingerprint(&content);
        let (encoding, expected) = (tab.encoding, tab.disk_version);
        self.run_io(
            tx,
            move || {
                let result = write_document(&path, &content, encoding, expected, overwrite);
                (path, result)
            },
            move |s, (path, result), tx| {
                s.finish_save(tab_id, path, written_hash, result, then_close, tx);
                true
            },
        );
    }

    fn finish_save(
        &mut self,
        tab_id: u64,
        path: PathBuf,
        written_hash: (u64, usize),
        result: Result<WriteOutcome, String>,
        then_close: bool,
        tx: &mut Tx,
    ) {
        let version = match result {
            Ok(WriteOutcome::Written(version)) => version,
            Ok(WriteOutcome::Conflict) => return self.resolve_conflict(tab_id, then_close, tx),
            Err(err) => return self.set_notice(err, true, tx),
        };
        let saved_at = version
            .map(|v| v.modified_secs)
            .or_else(|| Some(tx.unix_ms().div_euclid(1000)));
        let Some(idx) = self.tab_index(tab_id) else {
            return;
        };
        self.tabs[idx].mark_saved_to(path, written_hash, version, saved_at);
        self.sync_window_title(tx);
        self.schedule_autosave(tx);
        if then_close && !self.tabs[idx].dirty {
            self.remove_tabs(&[tab_id], tx);
        }
    }

    /// The file changed on disk since it was read: Save As…, Reload, Overwrite or Cancel.
    fn resolve_conflict(&mut self, tab_id: u64, then_close: bool, tx: &mut Tx) {
        let Some(idx) = self.tab_index(tab_id) else {
            return;
        };
        let tab = &self.tabs[idx];
        let path = tab.file_path.clone();
        let answer = MessageDialog::warning(format!("“{}” changed on disk", tab.title))
            .detail("It was changed by another app since you opened it.")
            .button(MessageButton::default_action("Save As…"))
            .button("Reload")
            .button(MessageButton::destructive("Overwrite"))
            .button(MessageButton::cancel("Cancel"))
            .show();
        match (answer, path) {
            (Some(0), _) => self.save_tab_as(tab_id, then_close, tx),
            (Some(1), _) => self.reload_tab(tab_id, tx),
            (Some(2), Some(path)) => self.write_tab(tab_id, path, true, then_close, tx),
            _ => {}
        }
    }

    pub fn reveal_tab_by_id(&mut self, tab_id: u64, tx: &mut Tx) {
        if let Some(path) = self.tab_by_id(tab_id).and_then(|t| t.file_path.clone())
            && let Err(err) = tx.reveal_path(&path)
        {
            self.set_notice(format!("Reveal failed: {err}"), true, tx);
        }
    }

    pub fn reveal_active_file(&mut self, tx: &mut Tx) {
        let id = self.active_tab().id;
        self.reveal_tab_by_id(id, tx);
    }
}
