//! Core domain model for Letters: settings, tabs, word counts, last-edited formatting, and case-insensitive find.

use std::path::PathBuf;

use rune::time::{LocalTime, SystemTime, UNIX_EPOCH};
use rune::{ColorScheme, TextEdit};
use serde::{Deserialize, Serialize};

pub const DEFAULT_FONT_SIZE: f32 = 15.0;
pub const MIN_FONT_SIZE: f32 = 12.0;
pub const MAX_FONT_SIZE: f32 = 28.0;
pub const DEFAULT_TAB_TITLE: &str = "Untitled";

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

    /// CSS-style family list for this preset (always falls back cleanly to Rune's bundled Inter).
    pub const fn stack(self) -> &'static str {
        match self {
            Self::Sans => "Inter",
            Self::Mono => "ui-monospace",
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

/// One open note tab.
#[derive(Clone, Debug)]
pub struct Tab {
    pub id: u64,
    pub title: String,
    pub edit: TextEdit,
    pub file_path: Option<PathBuf>,
    /// True when this tab is backed by a disk file and has unsaved edits relative to disk.
    pub dirty: bool,
    /// Snapshot of the last known disk contents when `file_path` is `Some(_)`.
    /// Never overwritten automatically; only updated on explicit Open / Save / Save As.
    pub disk_snapshot: Option<String>,
    /// Unix timestamp (seconds since UTC epoch) when this tab or its backing file was last edited.
    /// `None` for a freshly created, unedited scratchpad tab.
    pub last_edited: Option<i64>,
}

impl Tab {
    pub fn new_untitled(id: u64) -> Self {
        Self {
            id,
            title: DEFAULT_TAB_TITLE.to_owned(),
            edit: TextEdit::new("").with_return_inserts_newline(true),
            file_path: None,
            dirty: false,
            disk_snapshot: None,
            last_edited: None,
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
        let disk_snapshot = if file_path.is_some() && !dirty {
            Some(content.clone())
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
            disk_snapshot,
            last_edited,
        }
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
        self.dirty = match &self.disk_snapshot {
            Some(saved) => self.edit.text != *saved,
            None => true,
        };
    }

    /// Marks the tab saved to `path` with `written` as its disk contents. Saves finish off the UI
    /// thread, so edits made while the write ran keep the tab dirty.
    pub fn mark_saved_to(&mut self, path: PathBuf, written: String, saved_at: Option<i64>) {
        if let Some(name) = path.file_name().and_then(|n| n.to_str())
            && !name.is_empty()
        {
            self.title = name.to_owned();
        }
        self.disk_snapshot = Some(written);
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

/// Case-insensitive substring search returning non-overlapping UTF-8 byte ranges `(start, end)`
/// guaranteed to fall on valid `char` boundaries of `haystack`.
pub fn find_matches(haystack: &str, query: &str) -> Vec<(usize, usize)> {
    if query.is_empty() || haystack.is_empty() {
        return Vec::new();
    }

    // Fast path: pure ASCII haystack and query share 1:1 byte offsets when lowercased.
    if haystack.is_ascii() && query.is_ascii() {
        let h_bytes = haystack.as_bytes();
        let q_bytes: Vec<u8> = query.bytes().map(|b| b.to_ascii_lowercase()).collect();
        let q_len = q_bytes.len();
        if q_len > h_bytes.len() {
            return Vec::new();
        }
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

    // Unicode-safe path: build lowercased haystack while tracking each lowercased byte's
    // original UTF-8 character span `(orig_start, orig_end)`.
    let needle: String = query.chars().flat_map(char::to_lowercase).collect();
    if needle.is_empty() {
        return Vec::new();
    }

    let mut lowered = String::with_capacity(haystack.len());
    let mut byte_to_orig: Vec<(usize, usize)> = Vec::with_capacity(haystack.len());
    for (orig_start, ch) in haystack.char_indices() {
        let orig_end = orig_start + ch.len_utf8();
        for lch in ch.to_lowercase() {
            let before = lowered.len();
            lowered.push(lch);
            for _ in before..lowered.len() {
                byte_to_orig.push((orig_start, orig_end));
            }
        }
    }

    let mut matches = Vec::new();
    let mut search_from = 0;
    while search_from < lowered.len() {
        let Some(rel) = lowered[search_from..].find(&needle) else {
            break;
        };
        let l_start = search_from + rel;
        let l_end = l_start + needle.len();
        let orig_start = byte_to_orig[l_start].0;
        let orig_end = byte_to_orig[l_end - 1].1;
        if orig_start < orig_end
            && haystack.is_char_boundary(orig_start)
            && haystack.is_char_boundary(orig_end)
        {
            matches.push((orig_start, orig_end));
        }
        search_from = l_end;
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

    /// Recomputes matches against `haystack`, keeping the active match index near `caret_pos`
    /// (or clamping an existing selection) so incremental typing feels natural.
    pub fn recompute(&mut self, haystack: &str, prefer_offset: Option<usize>) {
        self.matches = find_matches(haystack, &self.query.text);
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
        assert_eq!(s.editor_font_stack(), "Inter");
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
}
