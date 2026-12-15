use std::path::PathBuf;

use rune::TextEdit;

use crate::session::{Document, FileVersion, TextEncoding};

use super::{DEFAULT_TAB_TITLE, INLINE_CLEAN_FILE_LIMIT};

/// Fast 64-bit content fingerprint `(hash, byte_len)` using FNV-1a with a SplitMix64 finalizer,
/// used to detect disk-dirty state without holding a duplicate copy of the file in RAM.
pub fn content_fingerprint(text: &str) -> (u64, usize) {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for &b in text.as_bytes() {
        h ^= u64::from(b);
        h = h.wrapping_mul(0x0000_0100_0000_01b3);
    }
    h ^= h >> 30;
    h = h.wrapping_mul(0xbf58_476d_1ce4_e5b9);
    h ^= h >> 27;
    h = h.wrapping_mul(0x94d0_49bb_1331_11eb);
    h ^= h >> 31;
    (h, text.len())
}

#[derive(Clone, Debug)]
pub struct Tab {
    pub id: u64,
    pub title: String,
    pub edit: TextEdit,
    pub file_path: Option<PathBuf>,
    /// True when this tab is backed by a disk file and has unsaved edits relative to disk.
    pub dirty: bool,
    /// Fingerprint `(hash, byte_len)` of the last known disk contents; updated only on explicit
    /// Open, Save, Save As, or baseline check.
    pub disk_hash: Option<(u64, usize)>,
    /// True when a clean disk-backed tab's contents have not been loaded yet (or were evicted
    /// while inactive) and must be loaded from `file_path` on demand.
    pub deferred_load: bool,
    /// Unix timestamp (seconds since UTC epoch) of the last edit, or `None` for an untouched tab.
    pub last_edited: Option<i64>,
    /// Encoding of the backing disk file so Save writes it back the same way.
    pub encoding: TextEncoding,
    /// Backing file's version when last read or written, to notice external edits.
    pub disk_version: Option<FileVersion>,
    /// Bumped whenever `edit.text` changes, for derived caches.
    pub rev: u64,
}

impl Tab {
    pub fn new_untitled(id: u64) -> Self {
        Self {
            id,
            title: DEFAULT_TAB_TITLE.to_owned(),
            edit: TextEdit::new("").with_return_inserts_newline(true),
            file_path: None,
            dirty: false,
            disk_hash: None,
            deferred_load: false,
            last_edited: None,
            encoding: TextEncoding::Utf8,
            disk_version: None,
            rev: 0,
        }
    }

    pub fn from_deferred(
        id: u64,
        title: String,
        file_path: PathBuf,
        last_edited: Option<i64>,
        encoding: TextEncoding,
        disk_version: Option<FileVersion>,
    ) -> Self {
        Self {
            id,
            title: if title.trim().is_empty() {
                DEFAULT_TAB_TITLE.to_owned()
            } else {
                title
            },
            edit: TextEdit::new("").with_return_inserts_newline(true),
            file_path: Some(file_path),
            dirty: false,
            disk_hash: None,
            deferred_load: true,
            last_edited,
            encoding,
            disk_version,
            rev: 0,
        }
    }

    pub fn from_content(
        id: u64,
        title: String,
        content: String,
        file_path: Option<PathBuf>,
        dirty: bool,
        last_edited: Option<i64>,
    ) -> Self {
        let disk_hash = if file_path.is_some() && !dirty {
            Some(content_fingerprint(&content))
        } else {
            None
        };
        let mut edit = TextEdit::new(content).with_return_inserts_newline(true);
        // Place caret at start on fresh load so long notes open cleanly at the top.
        edit.anchor = 0;
        edit.focus = 0;
        let is_dirty = file_path.is_some() && dirty;
        Self {
            id,
            title: if title.trim().is_empty() {
                DEFAULT_TAB_TITLE.to_owned()
            } else {
                title
            },
            edit,
            file_path,
            dirty: is_dirty,
            disk_hash,
            deferred_load: false,
            last_edited,
            encoding: TextEncoding::Utf8,
            disk_version: None,
            rev: 0,
        }
    }

    pub fn from_document(id: u64, path: PathBuf, doc: Document) -> Self {
        let title = path
            .file_name()
            .and_then(|n| n.to_str())
            .filter(|n| !n.is_empty())
            .unwrap_or(DEFAULT_TAB_TITLE)
            .to_owned();
        let last_edited = doc.version.map(|v| v.modified_secs);
        let mut tab = Self::from_content(id, title, doc.text, Some(path), false, last_edited);
        tab.encoding = doc.encoding;
        tab.disk_version = doc.version;
        tab
    }

    /// Records what is on disk without touching the text (e.g. a restored unsaved draft).
    pub fn update_baseline(&mut self, doc: Document) {
        self.disk_hash = Some(content_fingerprint(&doc.text));
        self.encoding = doc.encoding;
        self.disk_version = doc.version;
        self.sync_dirty_after_edit();
    }

    /// Replaces the text (as one undo step) only if it differs from `doc`. Returns whether it changed.
    pub fn apply_document(&mut self, doc: Document) -> bool {
        self.deferred_load = false;
        let changed = self.edit.text != doc.text;
        let hash = content_fingerprint(&doc.text);
        let encoding = doc.encoding;
        let version = doc.version;
        if changed {
            let caret = self.edit.focus.min(doc.text.len());
            let caret = (0..=caret)
                .rev()
                .find(|&i| doc.text.is_char_boundary(i))
                .unwrap_or(0);
            self.edit.replace_text_recorded(doc.text);
            self.edit.anchor = caret;
            self.edit.focus = caret;
            self.rev = self.rev.wrapping_add(1);
            if let Some(version) = version {
                self.last_edited = Some(version.modified_secs);
            }
        }
        self.disk_hash = Some(hash);
        self.encoding = encoding;
        self.disk_version = version;
        self.sync_dirty_after_edit();
        changed
    }

    /// Populates a deferred clean tab's contents without adding an undo entry.
    pub fn apply_deferred_document(&mut self, doc: Document) {
        let mut edit = TextEdit::new(doc.text).with_return_inserts_newline(true);
        edit.anchor = 0;
        edit.focus = 0;
        self.edit = edit;
        self.deferred_load = false;
        self.rev = self.rev.wrapping_add(1);
        if self.last_edited.is_none() {
            self.last_edited = doc.version.map(|v| v.modified_secs);
        }
        self.disk_hash = Some(content_fingerprint(&self.edit.text));
        self.encoding = doc.encoding;
        self.disk_version = doc.version;
        self.dirty = false;
    }

    /// Evicts in-memory text for a large, clean, disk-backed tab so it reloads on demand.
    pub fn evict_clean_content(&mut self) -> bool {
        if self.file_path.is_some()
            && !self.dirty
            && !self.deferred_load
            && self.edit.text.len() > INLINE_CLEAN_FILE_LIMIT
        {
            self.edit = TextEdit::new("").with_return_inserts_newline(true);
            self.deferred_load = true;
            self.rev = self.rev.wrapping_add(1);
            true
        } else {
            false
        }
    }

    /// The linked file is gone: keep the text dirty until saved, and keep the last known
    /// `disk_version` so a file that reappears changed triggers a Save conflict.
    pub fn mark_file_missing(&mut self) {
        self.disk_hash = None;
        self.deferred_load = false;
        self.sync_dirty_after_edit();
    }

    pub fn is_untouched_untitled(&self) -> bool {
        self.file_path.is_none()
            && self.title == DEFAULT_TAB_TITLE
            && self.edit.text.is_empty()
            && !self.dirty
    }

    /// Recomputes `dirty` after an edit. Scratchpads (no `file_path`) never show a disk-dirty dot.
    pub fn sync_dirty_after_edit(&mut self) {
        if self.file_path.is_none() {
            self.dirty = false;
            return;
        }
        self.dirty = match self.disk_hash {
            Some((h, len)) => {
                self.edit.text.len() != len || content_fingerprint(&self.edit.text).0 != h
            }
            None => !self.deferred_load,
        };
    }

    /// Marks the tab saved to `path` with `written_hash`. Saves finish off the UI thread, so
    /// edits made while the write ran keep the tab dirty.
    pub fn mark_saved_to(
        &mut self,
        path: PathBuf,
        written_hash: (u64, usize),
        version: Option<FileVersion>,
        saved_at: Option<i64>,
    ) {
        if let Some(name) = path.file_name().and_then(|n| n.to_str())
            && !name.is_empty()
        {
            self.title = name.to_owned();
        }
        self.disk_hash = Some(written_hash);
        self.deferred_load = false;
        self.disk_version = version;
        self.file_path = Some(path);
        self.sync_dirty_after_edit();
        if let Some(ts) = saved_at {
            self.last_edited = Some(ts);
        }
    }

    pub fn suggested_file_name(&self) -> String {
        if let Some(name) = self
            .file_path
            .as_ref()
            .and_then(|p| p.file_name())
            .and_then(|n| n.to_str())
        {
            return name.to_owned();
        }
        let trimmed = self.title.trim();
        let base = if trimmed.is_empty() {
            DEFAULT_TAB_TITLE
        } else {
            trimmed
        };
        if base.contains('.') {
            base.to_owned()
        } else {
            format!("{base}.txt")
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tab_hash_dirty_detection_deferred_load_and_eviction() {
        let path = PathBuf::from("/tmp/note.txt");
        let version = Some(FileVersion {
            modified_secs: 1_797_170_400,
            modified_nanos: 0,
            size: 11,
        });
        let doc = Document {
            text: "hello world".to_owned(),
            encoding: TextEncoding::Utf8,
            version,
        };
        let mut tab = Tab::from_document(1, path.clone(), doc);
        assert!(!tab.dirty);
        assert!(!tab.deferred_load);
        assert_eq!(tab.disk_hash, Some(content_fingerprint("hello world")));

        tab.edit.replace_text("hello world!");
        tab.sync_dirty_after_edit();
        assert!(tab.dirty);

        tab.edit.replace_text("hello world");
        tab.sync_dirty_after_edit();
        assert!(!tab.dirty);

        tab.edit.replace_text("v2");
        tab.sync_dirty_after_edit();
        assert!(tab.dirty);
        tab.mark_saved_to(
            path.clone(),
            content_fingerprint("v1"),
            version,
            Some(1_797_170_500),
        );
        assert!(tab.dirty);
        tab.mark_saved_to(
            path.clone(),
            content_fingerprint("v2"),
            version,
            Some(1_797_170_600),
        );
        assert!(!tab.dirty);
        assert_eq!(tab.last_edited, Some(1_797_170_600));

        let mut deferred = Tab::from_deferred(
            2,
            "big.txt".to_owned(),
            path.clone(),
            None,
            TextEncoding::Utf8Bom,
            version,
        );
        assert!(deferred.deferred_load);
        assert!(!deferred.dirty);
        assert!(deferred.edit.text.is_empty());
        assert_eq!(deferred.disk_hash, None);
        deferred.sync_dirty_after_edit();
        assert!(!deferred.dirty);

        let large_text = "x".repeat(INLINE_CLEAN_FILE_LIMIT + 10);
        deferred.apply_deferred_document(Document {
            text: large_text.clone(),
            encoding: TextEncoding::Utf8Bom,
            version,
        });
        assert!(!deferred.deferred_load);
        assert!(!deferred.dirty);
        assert_eq!(deferred.edit.text.len(), large_text.len());
        assert_eq!(deferred.disk_hash, Some(content_fingerprint(&large_text)));
        assert_eq!(deferred.last_edited, Some(1_797_170_400));

        assert!(deferred.evict_clean_content());
        assert!(deferred.deferred_load);
        assert!(deferred.edit.text.is_empty());
        assert!(!deferred.evict_clean_content());

        assert!(!tab.evict_clean_content());
        let mut dirty_large = Tab::from_content(
            3,
            "dirty.txt".to_owned(),
            large_text,
            Some(path),
            true,
            None,
        );
        assert!(!dirty_large.evict_clean_content());
    }
}
