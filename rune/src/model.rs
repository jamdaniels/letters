//! Core domain model for Letters: settings, tabs, word counts, last-edited formatting, and case-insensitive find.

use std::path::PathBuf;

use rune::time::{LocalTime, SystemTime, UNIX_EPOCH};
use rune::{ColorScheme, TextEdit};
use serde::{Deserialize, Serialize};

use crate::session::{Document, FileVersion, TextEncoding};

pub const DEFAULT_FONT_SIZE: f32 = 15.0;
pub const MIN_FONT_SIZE: f32 = 12.0;
pub const MAX_FONT_SIZE: f32 = 28.0;
pub const DEFAULT_TAB_TITLE: &str = "Untitled";
pub const SPELLCHECK_MAX_BYTES: usize = 64 * 1024;
pub const INLINE_CLEAN_FILE_LIMIT: usize = 64 * 1024;

#[cfg(target_os = "macos")]
pub const DEFAULT_SANS_FAMILY: &str = "System Font";
#[cfg(target_os = "windows")]
pub const DEFAULT_SANS_FAMILY: &str = "Segoe UI";
#[cfg(not(any(target_os = "macos", target_os = "windows")))]
pub const DEFAULT_SANS_FAMILY: &str = "Inter";

/// User theme preference. Defaults to `Auto` (follows OS light/dark appearance dynamically).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ThemePref {
    #[default]
    Auto,
    Dark,
    Light,
}

impl ThemePref {
    pub const ALL: [ThemePref; 3] = [ThemePref::Auto, ThemePref::Dark, ThemePref::Light];

    pub const fn label(self) -> &'static str {
        match self {
            Self::Auto => "Auto",
            Self::Dark => "Dark",
            Self::Light => "Light",
        }
    }

    pub const fn is_dark(self, system_dark: bool) -> bool {
        match self {
            Self::Auto => system_dark,
            Self::Dark => true,
            Self::Light => false,
        }
    }

    pub const fn color_scheme(self) -> ColorScheme {
        match self {
            Self::Auto => ColorScheme::System,
            Self::Dark => ColorScheme::Dark,
            Self::Light => ColorScheme::Light,
        }
    }
}

/// Editor font family preset.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum FontPreset {
    #[default]
    Sans,
    Mono,
    Serif,
}

impl FontPreset {
    pub const ALL: [FontPreset; 3] = [FontPreset::Sans, FontPreset::Mono, FontPreset::Serif];

    pub const fn label(self) -> &'static str {
        match self {
            Self::Sans => "Sans",
            Self::Mono => "Mono",
            Self::Serif => "Serif",
        }
    }

    /// CSS-style family list for this preset.
    pub const fn stack(self) -> &'static str {
        match self {
            Self::Sans => DEFAULT_SANS_FAMILY,
            Self::Mono => "ui-monospace",
            #[cfg(any(target_os = "macos", target_os = "windows"))]
            Self::Serif => "Georgia, \"New York\", \"Times New Roman\", serif",
            #[cfg(not(any(target_os = "macos", target_os = "windows")))]
            Self::Serif => "Georgia, \"New York\", \"Times New Roman\", serif, Inter",
        }
    }
}

fn default_true() -> bool {
    true
}

/// Persisted user settings.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub theme: ThemePref,
    pub font_size: f32,
    pub font_preset: FontPreset,
    pub custom_font: String,
    #[serde(default = "default_true")]
    pub spellcheck: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            theme: ThemePref::Auto,
            font_size: DEFAULT_FONT_SIZE,
            font_preset: FontPreset::Sans,
            custom_font: String::new(),
            spellcheck: true,
        }
    }
}

impl Settings {
    pub fn clamp_font_size(&mut self) {
        if !self.font_size.is_finite() {
            self.font_size = DEFAULT_FONT_SIZE;
        } else {
            self.font_size = self.font_size.round().clamp(MIN_FONT_SIZE, MAX_FONT_SIZE);
        }
    }

    /// Resolves the CSS font-family stack for the editor (`Family::Sans` slot).
    /// When `custom_font` is non-blank, it takes priority with the preset stack as fallback.
    pub fn editor_font_stack(&self) -> String {
        let custom = self.custom_font.trim();
        if custom.is_empty() {
            return self.font_preset.stack().to_owned();
        }
        quote_font_family(custom, self.font_preset.stack())
    }
}

/// Safely quotes a user-supplied font family name into a CSS family list with `fallback`.
pub fn quote_font_family(name: &str, fallback: &str) -> String {
    let escapes = name.bytes().filter(|&b| matches!(b, b'\\' | b'"')).count();
    let mut out = String::with_capacity(name.len() + escapes + 4 + fallback.len());
    out.push('"');
    for ch in name.chars() {
        if matches!(ch, '\\' | '"') {
            out.push('\\');
        }
        out.push(ch);
    }
    out.push_str("\", ");
    out.push_str(fallback);
    out
}

/// Fast 64-bit content fingerprint `(hash, byte_len)` using FNV-1a with a SplitMix64 finalizer.
/// Used to detect disk-dirty state without holding a duplicate copy of the file in RAM.
pub fn content_fingerprint(text: &str) -> (u64, usize) {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for &b in text.as_bytes() {
        h ^= u64::from(b);
        h = h.wrapping_mul(0x0000_0100_0000_01b3);
    }
    // SplitMix64 avalanche finalizer.
    h ^= h >> 30;
    h = h.wrapping_mul(0xbf58_476d_1ce4_e5b9);
    h ^= h >> 27;
    h = h.wrapping_mul(0x94d0_49bb_1331_11eb);
    h ^= h >> 31;
    (h, text.len())
}

/// One open note tab.
#[derive(Clone, Debug)]
pub struct Tab {
    pub id: u64,
    pub title: String,
    pub edit: TextEdit,
    pub file_path: Option<PathBuf>,
    /// True when this tab is backed by a disk file and has unsaved edits relative to disk.
    pub dirty: bool,
    /// Content fingerprint `(hash, byte_len)` of the last known disk contents when `file_path` is `Some(_)`.
    /// Never overwritten automatically; only updated on explicit Open / Save / Save As.
    pub disk_hash: Option<(u64, usize)>,
    /// True when a clean disk-backed tab's contents have not been loaded yet (or were evicted
    /// while inactive) and must be loaded from `file_path` on demand.
    pub deferred_load: bool,
    /// Unix timestamp (seconds since UTC epoch) when this tab or its backing file was last edited.
    /// `None` for a freshly created, unedited scratchpad tab.
    pub last_edited: Option<i64>,
    /// How the disk file is encoded; Save writes it back the same way.
    pub encoding: TextEncoding,
    /// The disk file's state when last read or written, to notice changes by other apps.
    pub disk_version: Option<FileVersion>,
    /// Bumped whenever `edit.text` changes, to cache what is derived from it.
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

    /// A clean disk-backed tab whose contents will be read from disk on demand.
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

    /// A clean tab showing the file at `path`.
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

    /// Makes the tab match its file: the text is replaced (as one undo step) only if it differs.
    /// Returns whether the text changed.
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

    /// The linked file is gone: the text is now the only copy, so the tab stays dirty until saved.
    /// The last known version is kept, so a file that reappears changed is a conflict on Save.
    pub fn mark_file_missing(&mut self) {
        self.disk_hash = None;
        self.deferred_load = false;
        self.sync_dirty_after_edit();
    }

    /// True if this tab is a fresh, untouched, empty `Untitled` scratchpad with no disk file.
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

    /// Marks the tab saved to `path` with `written_hash` as its disk fingerprint. Saves finish off
    /// the UI thread, so edits made while the write ran keep the tab dirty.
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

    /// Display filename or title used as default in Save As dialogs.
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

/// Counts whitespace-delimited words for the status bar.
pub fn count_words(text: &str) -> usize {
    text.split_whitespace().count()
}

pub fn format_word_count(text: &str) -> String {
    let words = count_words(text);
    if words == 1 {
        "1 word".to_owned()
    } else {
        format!("{words} words")
    }
}

/// Converts a `SystemTime` into signed Unix seconds since `1970-01-01T00:00:00Z`.
pub fn system_time_to_unix_secs(at: SystemTime) -> i64 {
    match at.duration_since(UNIX_EPOCH) {
        Ok(after) => i64::try_from(after.as_secs()).unwrap_or(i64::MAX),
        Err(err) => {
            let d = err.duration();
            let secs = i64::try_from(d.as_secs()).unwrap_or(i64::MAX);
            if d.subsec_nanos() > 0 {
                secs.saturating_add(1).saturating_neg()
            } else {
                secs.saturating_neg()
            }
        }
    }
}

const WEEKDAYS_SHORT: [&str; 7] = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const WEEKDAYS_LONG: [&str; 7] = [
    "Sunday",
    "Monday",
    "Tuesday",
    "Wednesday",
    "Thursday",
    "Friday",
    "Saturday",
];
const MONTHS_SHORT: [&str; 12] = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
];
const MONTHS_LONG: [&str; 12] = [
    "January",
    "February",
    "March",
    "April",
    "May",
    "June",
    "July",
    "August",
    "September",
    "October",
    "November",
    "December",
];

/// Proleptic Gregorian days since Unix epoch (`1970-01-01`), Howard Hinnant's `days_from_civil`.
fn days_from_civil(year: i32, month: u32, day: u32) -> i64 {
    let y = i64::from(year) - i64::from(month <= 2);
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let m = i64::from(month);
    let d = i64::from(day);
    let doy = (153 * (m + if m > 2 { -3 } else { 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// Weekday index (`0` = Sunday .. `6` = Saturday) for a day count since `1970-01-01` (Thursday).
fn weekday_index(days_since_epoch: i64) -> usize {
    (days_since_epoch + 4).rem_euclid(7) as usize
}

/// Formats the compact status-bar last-edited indicator relative to `now`:
/// - Today: `HH:MM`
/// - Yesterday: `Yesterday, HH:MM`
/// - 2–6 days ago (within the past week, unambiguous weekday): `Tue, HH:MM`
/// - 7+ days ago (or future clock skew): `6 Dec 2026`
pub fn format_edited_short(edited: LocalTime, now: LocalTime) -> String {
    let edited_days = days_from_civil(edited.year, edited.month, edited.day);
    let now_days = days_from_civil(now.year, now.month, now.day);
    let days_ago = now_days - edited_days;

    match days_ago {
        0 => format!("{:02}:{:02}", edited.hour, edited.minute),
        1 => format!("Yesterday, {:02}:{:02}", edited.hour, edited.minute),
        2..=6 => {
            let wd = WEEKDAYS_SHORT[weekday_index(edited_days)];
            format!("{wd}, {:02}:{:02}", edited.hour, edited.minute)
        }
        _ => {
            let mon = MONTHS_SHORT[(edited.month.clamp(1, 12) - 1) as usize];
            format!("{} {mon} {}", edited.day, edited.year)
        }
    }
}

/// Formats the full hover tooltip timestamp: always weekday, day, full month, year, and time.
/// Example: `Edited Monday, 8 December 2026, 14:32`
pub fn format_edited_full(edited: LocalTime) -> String {
    let edited_days = days_from_civil(edited.year, edited.month, edited.day);
    let wd = WEEKDAYS_LONG[weekday_index(edited_days)];
    let mon = MONTHS_LONG[(edited.month.clamp(1, 12) - 1) as usize];
    format!(
        "Edited {wd}, {} {mon} {}, {:02}:{:02}",
        edited.day, edited.year, edited.hour, edited.minute
    )
}

/// Formats `(short_label, full_tooltip)` for a Unix-seconds edit timestamp at `now_ms` in local time.
pub fn format_edited_indicator(edited_secs: i64, now_ms: i64) -> (String, String) {
    let edited = LocalTime::at(edited_secs.saturating_mul(1000));
    let now = LocalTime::at(now_ms);
    (format_edited_short(edited, now), format_edited_full(edited))
}

/// Computes the next local midnight in Unix milliseconds so relative date labels (`14:32` ->
/// `Yesterday, 14:32` -> `Sat, 14:32` -> `6 Dec 2026`) roll over automatically without polling.
pub fn next_local_midnight_unix_ms(now_ms: i64) -> i64 {
    let now_local = LocalTime::at(now_ms);
    let sod = i64::from(now_local.hour) * 3600
        + i64::from(now_local.minute) * 60
        + i64::from(now_local.second);
    let secs_until_midnight = 86_400 - sod;
    let approx_midnight_ms = now_ms
        .div_euclid(1000)
        .saturating_add(secs_until_midnight)
        .saturating_mul(1000);
    let at_approx = LocalTime::at(approx_midnight_ms);
    let offset_diff_secs = i64::from(now_local.offset) - i64::from(at_approx.offset);
    approx_midnight_ms
        .saturating_add(offset_diff_secs.saturating_mul(1000))
        .max(now_ms.saturating_add(1_000))
}

fn find_matches_unicode_chunk(
    chunk: &str,
    base: usize,
    needle: &str,
    lowered: &mut String,
    byte_to_orig: &mut Vec<(usize, usize)>,
    matches: &mut Vec<(usize, usize)>,
) {
    lowered.clear();
    byte_to_orig.clear();
    for (orig_start, ch) in chunk.char_indices() {
        let orig_end = orig_start + ch.len_utf8();
        for lch in ch.to_lowercase() {
            let before = lowered.len();
            lowered.push(lch);
            for _ in before..lowered.len() {
                byte_to_orig.push((orig_start, orig_end));
            }
        }
    }

    let mut search_from = 0;
    while search_from < lowered.len() {
        let Some(rel) = lowered[search_from..].find(needle) else {
            break;
        };
        let l_start = search_from + rel;
        let l_end = l_start + needle.len();
        let orig_start = byte_to_orig[l_start].0;
        let orig_end = byte_to_orig[l_end - 1].1;
        if orig_start < orig_end
            && chunk.is_char_boundary(orig_start)
            && chunk.is_char_boundary(orig_end)
        {
            matches.push((base + orig_start, base + orig_end));
        }
        search_from = l_end;
    }
}

/// Case-insensitive substring search returning non-overlapping UTF-8 byte ranges `(start, end)`
/// guaranteed to fall on valid `char` boundaries of `haystack`.
pub fn find_matches(haystack: &str, query: &str) -> Vec<(usize, usize)> {
    if query.is_empty() || haystack.is_empty() {
        return Vec::new();
    }

    // Fast path: pure ASCII haystack and query share 1:1 byte offsets when lowercased.
    if haystack.is_ascii() && query.is_ascii() {
        let h_bytes = haystack.as_bytes();
        let q_len = query.len();
        if q_len > h_bytes.len() {
            return Vec::new();
        }
        let mut stack_buf = [0u8; 64];
        let heap_buf: Vec<u8>;
        let q_bytes: &[u8] = if q_len <= stack_buf.len() {
            for (dst, &src) in stack_buf[..q_len].iter_mut().zip(query.as_bytes()) {
                *dst = src.to_ascii_lowercase();
            }
            &stack_buf[..q_len]
        } else {
            heap_buf = query.bytes().map(|b| b.to_ascii_lowercase()).collect();
            &heap_buf
        };
        let mut matches = Vec::new();
        let mut i = 0;
        while i + q_len <= h_bytes.len() {
            let mut matched = true;
            for j in 0..q_len {
                if h_bytes[i + j].to_ascii_lowercase() != q_bytes[j] {
                    matched = false;
                    break;
                }
            }
            if matched {
                matches.push((i, i + q_len));
                i += q_len;
            } else {
                i += 1;
            }
        }
        return matches;
    }

    // Unicode-safe path: build lowercased text while tracking each lowercased byte's
    // original UTF-8 character span `(orig_start, orig_end)`. For single-line queries, scan
    // line-by-line reusing buffers so peak memory is O(longest line) instead of O(entire file).
    let needle: String = query.chars().flat_map(char::to_lowercase).collect();
    if needle.is_empty() {
        return Vec::new();
    }

    let mut matches = Vec::new();
    if !query.contains('\n') && !query.contains('\r') {
        let mut lowered = String::new();
        let mut byte_to_orig: Vec<(usize, usize)> = Vec::new();
        let mut line_base = 0;
        for line in haystack.split_inclusive('\n') {
            find_matches_unicode_chunk(
                line,
                line_base,
                &needle,
                &mut lowered,
                &mut byte_to_orig,
                &mut matches,
            );
            line_base += line.len();
        }
    } else {
        let mut lowered = String::with_capacity(haystack.len());
        let mut byte_to_orig: Vec<(usize, usize)> = Vec::with_capacity(haystack.len());
        find_matches_unicode_chunk(
            haystack,
            0,
            &needle,
            &mut lowered,
            &mut byte_to_orig,
            &mut matches,
        );
    }
    matches
}

/// Inline Find bar state.
#[derive(Clone, Debug, Default)]
pub struct FindState {
    pub open: bool,
    pub query: TextEdit,
    pub matches: Vec<(usize, usize)>,
    pub active: Option<usize>,
}

impl FindState {
    pub fn new() -> Self {
        Self {
            open: false,
            query: TextEdit::new(""),
            matches: Vec::new(),
            active: None,
        }
    }

    /// Applies precomputed match ranges, keeping the active match index near `prefer_offset`
    /// (or clamping an existing selection) so incremental typing feels natural.
    pub fn apply_matches(&mut self, matches: Vec<(usize, usize)>, prefer_offset: Option<usize>) {
        self.matches = matches;
        if self.matches.is_empty() {
            self.active = None;
            return;
        }
        if let Some(offset) = prefer_offset {
            let idx = self
                .matches
                .iter()
                .position(|&(s, _)| s >= offset)
                .unwrap_or(0);
            self.active = Some(idx);
        } else {
            self.active = Some(self.active.map_or(0, |i| i.min(self.matches.len() - 1)));
        }
    }

    /// Recomputes matches against `haystack`, keeping the active match index near `prefer_offset`
    /// (or clamping an existing selection) so incremental typing feels natural.
    pub fn recompute(&mut self, haystack: &str, prefer_offset: Option<usize>) {
        let matches = find_matches(haystack, &self.query.text);
        self.apply_matches(matches, prefer_offset);
    }

    /// Steps to the next (`forward == true`) or previous (`forward == false`) match with wrap-around.
    pub fn step(&mut self, forward: bool) -> Option<(usize, usize)> {
        let len = self.matches.len();
        if len == 0 {
            self.active = None;
            return None;
        }
        let next = match self.active {
            None => {
                if forward {
                    0
                } else {
                    len - 1
                }
            }
            Some(cur) => {
                if forward {
                    (cur + 1) % len
                } else if cur == 0 {
                    len - 1
                } else {
                    cur - 1
                }
            }
        };
        self.active = Some(next);
        Some(self.matches[next])
    }

    pub fn active_range(&self) -> Option<(usize, usize)> {
        self.active.and_then(|i| self.matches.get(i).copied())
    }

    pub fn status_label(&self) -> String {
        if self.query.text.is_empty() {
            return String::new();
        }
        if self.matches.is_empty() {
            return "0 matches".to_owned();
        }
        let cur = self.active.map_or(1, |i| i + 1);
        format!("{cur} / {}", self.matches.len())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn word_counting_handles_empty_whitespace_singular_and_unicode() {
        assert_eq!(count_words(""), 0);
        assert_eq!(count_words("   \n\t  "), 0);
        assert_eq!(count_words("Hello, world!\nSecond line."), 4);
        assert_eq!(count_words("café naïve ✨"), 3);

        assert_eq!(format_word_count(""), "0 words");
        assert_eq!(format_word_count("hello"), "1 word");
        assert_eq!(format_word_count("one two three"), "3 words");
    }

    #[test]
    fn edited_timestamp_formatting_covers_today_yesterday_week_and_older() {
        // Reference "now": Sunday, 13 December 2026, 15:01 CET (+01:00).
        const CET: i32 = 3600;
        let epoch_ms = |year: i32, month: u32, day: u32, hour: u32, minute: u32| -> i64 {
            let days = days_from_civil(year, month, day);
            let local_secs = days * 86_400 + i64::from(hour) * 3600 + i64::from(minute) * 60;
            (local_secs - i64::from(CET)) * 1000
        };
        let local = |year, month, day, hour, minute| {
            LocalTime::at_offset(epoch_ms(year, month, day, hour, minute), CET)
        };

        let now = local(2026, 12, 13, 15, 1);

        // Today -> time only.
        let today = local(2026, 12, 13, 9, 5);
        assert_eq!(format_edited_short(today, now), "09:05");
        assert_eq!(
            format_edited_full(today),
            "Edited Sunday, 13 December 2026, 09:05"
        );

        // Yesterday -> "Yesterday, HH:MM".
        let yesterday = local(2026, 12, 12, 21, 45);
        assert_eq!(format_edited_short(yesterday, now), "Yesterday, 21:45");
        assert_eq!(
            format_edited_full(yesterday),
            "Edited Saturday, 12 December 2026, 21:45"
        );

        // 2..=6 days ago -> short weekday + time (e.g. Friday, Tuesday, Monday).
        let friday = local(2026, 12, 11, 10, 0);
        assert_eq!(format_edited_short(friday, now), "Fri, 10:00");
        assert_eq!(
            format_edited_full(friday),
            "Edited Friday, 11 December 2026, 10:00"
        );

        let tuesday = local(2026, 12, 8, 18, 15);
        assert_eq!(format_edited_short(tuesday, now), "Tue, 18:15");
        assert_eq!(
            format_edited_full(tuesday),
            "Edited Tuesday, 8 December 2026, 18:15"
        );

        let monday = local(2026, 12, 7, 8, 30);
        assert_eq!(format_edited_short(monday, now), "Mon, 08:30");
        assert_eq!(
            format_edited_full(monday),
            "Edited Monday, 7 December 2026, 08:30"
        );

        // Exactly 7 days ago (previous Sunday) -> full date without time (avoids "Sun" ambiguity).
        let last_sunday = local(2026, 12, 6, 11, 20);
        assert_eq!(format_edited_short(last_sunday, now), "6 Dec 2026");
        assert_eq!(
            format_edited_full(last_sunday),
            "Edited Sunday, 6 December 2026, 11:20"
        );

        // Way further back (previous year) -> full date with day, month, year.
        let older = local(2025, 3, 14, 16, 45);
        assert_eq!(format_edited_short(older, now), "14 Mar 2025");
        assert_eq!(
            format_edited_full(older),
            "Edited Friday, 14 March 2025, 16:45"
        );

        // Future timestamp (clock skew) -> full date without time, full tooltip preserved.
        let future = local(2026, 12, 15, 7, 10);
        assert_eq!(format_edited_short(future, now), "15 Dec 2026");
        assert_eq!(
            format_edited_full(future),
            "Edited Tuesday, 15 December 2026, 07:10"
        );
    }

    #[test]
    fn find_matches_case_insensitive_ascii_and_unicode() {
        let text = "Here's to the crazy ones. The misfits. The crazy rebels.";
        let hits = find_matches(text, "CRAZY");
        assert_eq!(hits.len(), 2);
        assert_eq!(&text[hits[0].0..hits[0].1], "crazy");
        assert_eq!(&text[hits[1].0..hits[1].1], "crazy");

        // Non-overlapping: "aa" in "aaaa" produces 2 hits.
        assert_eq!(find_matches("aaaa", "aa"), vec![(0, 2), (2, 4)]);

        // Empty query or empty text produces no matches.
        assert!(find_matches("hello", "").is_empty());
        assert!(find_matches("", "hello").is_empty());

        // Unicode case folding (including Turkish dotted I / accented chars).
        let uni = "Café résumé CAFÉ";
        let uni_hits = find_matches(uni, "café");
        assert_eq!(uni_hits.len(), 2);
        assert_eq!(&uni[uni_hits[0].0..uni_hits[0].1], "Café");
        assert_eq!(&uni[uni_hits[1].0..uni_hits[1].1], "CAFÉ");
    }

    #[test]
    fn find_state_steps_forward_and_backward_with_wrap() {
        let mut find = FindState::new();
        find.query.replace_text("the");
        let text = "The quick brown fox jumps over the lazy dog near THE river.";
        find.recompute(text, Some(0));
        assert_eq!(find.matches.len(), 3);
        assert_eq!(find.active, Some(0));
        assert_eq!(find.status_label(), "1 / 3");

        let r1 = find.step(true).unwrap();
        assert_eq!(&text[r1.0..r1.1], "the");
        assert_eq!(find.status_label(), "2 / 3");

        let r2 = find.step(true).unwrap();
        assert_eq!(&text[r2.0..r2.1], "THE");
        assert_eq!(find.status_label(), "3 / 3");

        // Wrap forward to 1 / 3.
        let r0 = find.step(true).unwrap();
        assert_eq!(&text[r0.0..r0.1], "The");
        assert_eq!(find.status_label(), "1 / 3");

        // Wrap backward to 3 / 3.
        let r2_back = find.step(false).unwrap();
        assert_eq!(&text[r2_back.0..r2_back.1], "THE");
        assert_eq!(find.status_label(), "3 / 3");

        // Zero matches display.
        find.query.replace_text("nonexistent");
        find.recompute(text, Some(0));
        assert_eq!(find.status_label(), "0 matches");
        assert_eq!(find.step(true), None);
    }

    #[test]
    fn font_stack_quotes_custom_font_safely() {
        let mut s = Settings::default();
        assert_eq!(s.editor_font_stack(), DEFAULT_SANS_FAMILY);
        s.font_preset = FontPreset::Mono;
        assert_eq!(s.editor_font_stack(), "ui-monospace");
        s.custom_font = "JetBrains Mono".to_owned();
        assert_eq!(s.editor_font_stack(), "\"JetBrains Mono\", ui-monospace");
        s.custom_font = "My \"Weird\" Font".to_owned();
        assert_eq!(
            s.editor_font_stack(),
            "\"My \\\"Weird\\\" Font\", ui-monospace"
        );
    }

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

        // Editing makes it dirty; restoring exact content clears dirty via fingerprint.
        tab.edit.replace_text("hello world!");
        tab.sync_dirty_after_edit();
        assert!(tab.dirty);

        tab.edit.replace_text("hello world");
        tab.sync_dirty_after_edit();
        assert!(!tab.dirty);

        // Saving updates the fingerprint; stale save hash keeps tab dirty.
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

        // Deferred tab starts clean with empty text and populates without becoming dirty.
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

        // Eviction drops large clean content and marks deferred_load again.
        assert!(deferred.evict_clean_content());
        assert!(deferred.deferred_load);
        assert!(deferred.edit.text.is_empty());
        assert!(!deferred.evict_clean_content());

        // Small or dirty tabs are never evicted.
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

    #[test]
    fn find_matches_unicode_line_by_line_and_multiline_fallback() {
        // Multi-line Unicode with ß/ẞ, Turkish İ, accents, em-dash, and curly quotes.
        let text = concat!(
            "First line — “Straße” and ‘STRASSE’\n",
            "Second line: İstanbul vs i\u{0307}stanbul and Café\n",
            "Third line: “STRAẞE” — résumé CAFÉ\n",
        );

        let sharp_s = find_matches(text, "straße");
        assert_eq!(sharp_s.len(), 2);
        assert_eq!(&text[sharp_s[0].0..sharp_s[0].1], "Straße");
        assert_eq!(&text[sharp_s[1].0..sharp_s[1].1], "STRAẞE");

        let istanbul = find_matches(text, "i\u{0307}stanbul");
        assert_eq!(istanbul.len(), 2);
        assert_eq!(&text[istanbul[0].0..istanbul[0].1], "İstanbul");
        assert_eq!(&text[istanbul[1].0..istanbul[1].1], "i\u{0307}stanbul");

        let cafe = find_matches(text, "CAFÉ");
        assert_eq!(cafe.len(), 2);
        assert_eq!(&text[cafe[0].0..cafe[0].1], "Café");
        assert_eq!(&text[cafe[1].0..cafe[1].1], "CAFÉ");

        let em_dash = find_matches(text, "—");
        assert_eq!(em_dash.len(), 2);
        for &(s, e) in &em_dash {
            assert_eq!(&text[s..e], "—");
        }

        // Multi-line query uses full-buffer fallback and matches across newline.
        let cross_line = find_matches(text, "café\nthird line");
        assert_eq!(cross_line.len(), 1);
        assert_eq!(&text[cross_line[0].0..cross_line[0].1], "Café\nThird line");

        // Long (>64 byte) ASCII query exercises the heap fallback in the ASCII fast path.
        let long_query = "a".repeat(80);
        let long_haystack = format!("prefix {} middle {} suffix", "A".repeat(80), "a".repeat(80));
        let long_hits = find_matches(&long_haystack, &long_query);
        assert_eq!(long_hits.len(), 2);
        assert_eq!(long_hits[0].1 - long_hits[0].0, 80);
        assert_eq!(long_hits[1].1 - long_hits[1].0, 80);
    }
}
