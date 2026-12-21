//! Core domain model for Letters: tabs, settings, encodings, file versions, closed history,
//! and resilient v2 session schema (backward-compatible with v1).

use std::fmt;
use std::path::Path;

use serde::de::{self, Visitor};
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use serde_json::Value;

use crate::file_io::{self, LoadedDocument};

pub const DEFAULT_FONT_SIZE: u8 = 15;
pub const MIN_FONT_SIZE: u8 = 12;
pub const MAX_FONT_SIZE: u8 = 28;
pub const DEFAULT_TAB_TITLE: &str = "Untitled";
pub const SESSION_SCHEMA_VERSION: u32 = 2;
pub const CLOSED_FILE_REF_LIMIT: usize = 20;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
#[repr(u8)]
pub enum ThemePref {
    #[default]
    Auto = 0,
    Dark = 1,
    Light = 2,
}

impl ThemePref {
    pub const fn from_u8(value: u8) -> Self {
        match value {
            1 => Self::Dark,
            2 => Self::Light,
            _ => Self::Auto,
        }
    }

    pub const fn to_u8(self) -> u8 {
        self as u8
    }

    pub fn from_normalized(raw: &str) -> Self {
        match raw.trim().to_lowercase().as_str() {
            "dark" => Self::Dark,
            "light" => Self::Light,
            _ => Self::Auto,
        }
    }

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Auto => "auto",
            Self::Dark => "dark",
            Self::Light => "light",
        }
    }
}

impl Serialize for ThemePref {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(self.as_str())
    }
}

impl<'de> Deserialize<'de> for ThemePref {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct ThemeVisitor;

        impl Visitor<'_> for ThemeVisitor {
            type Value = ThemePref;

            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("a theme string")
            }

            fn visit_str<E: de::Error>(self, v: &str) -> Result<Self::Value, E> {
                Ok(ThemePref::from_normalized(v))
            }

            fn visit_none<E: de::Error>(self) -> Result<Self::Value, E> {
                Ok(ThemePref::Auto)
            }

            fn visit_unit<E: de::Error>(self) -> Result<Self::Value, E> {
                Ok(ThemePref::Auto)
            }
        }

        deserializer.deserialize_any(ThemeVisitor)
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
#[repr(u8)]
pub enum FontPreset {
    #[default]
    Sans = 0,
    Mono = 1,
    Serif = 2,
}

impl FontPreset {
    pub const fn from_u8(value: u8) -> Self {
        match value {
            1 => Self::Mono,
            2 => Self::Serif,
            _ => Self::Sans,
        }
    }

    pub const fn to_u8(self) -> u8 {
        self as u8
    }

    pub fn from_normalized(raw: &str) -> Self {
        match raw.trim().to_lowercase().as_str() {
            "mono" | "monospace" => Self::Mono,
            "serif" => Self::Serif,
            _ => Self::Sans,
        }
    }

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Sans => "sans",
            Self::Mono => "mono",
            Self::Serif => "serif",
        }
    }
}

impl Serialize for FontPreset {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(self.as_str())
    }
}

impl<'de> Deserialize<'de> for FontPreset {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct FontPresetVisitor;

        impl Visitor<'_> for FontPresetVisitor {
            type Value = FontPreset;

            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("a font preset string")
            }

            fn visit_str<E: de::Error>(self, v: &str) -> Result<Self::Value, E> {
                Ok(FontPreset::from_normalized(v))
            }

            fn visit_none<E: de::Error>(self) -> Result<Self::Value, E> {
                Ok(FontPreset::Sans)
            }

            fn visit_unit<E: de::Error>(self) -> Result<Self::Value, E> {
                Ok(FontPreset::Sans)
            }
        }

        deserializer.deserialize_any(FontPresetVisitor)
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
#[repr(u8)]
pub enum TextEncoding {
    #[default]
    Utf8 = 0,
    Utf8Bom = 1,
    Utf16Le = 2,
    Utf16Be = 3,
}

impl TextEncoding {
    pub const fn from_u8(value: u8) -> Self {
        match value {
            1 => Self::Utf8Bom,
            2 => Self::Utf16Le,
            3 => Self::Utf16Be,
            _ => Self::Utf8,
        }
    }

    pub const fn to_u8(self) -> u8 {
        self as u8
    }

    pub fn from_normalized(raw: &str) -> Self {
        match raw.trim().to_lowercase().as_str() {
            "utf8bom" | "utf-8-bom" | "utf8_bom" => Self::Utf8Bom,
            "utf16le" | "utf-16le" | "utf16_le" => Self::Utf16Le,
            "utf16be" | "utf-16be" | "utf16_be" => Self::Utf16Be,
            _ => Self::Utf8,
        }
    }

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Utf8 => "utf8",
            Self::Utf8Bom => "utf8BOM",
            Self::Utf16Le => "utf16LE",
            Self::Utf16Be => "utf16BE",
        }
    }
}

impl Serialize for TextEncoding {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(self.as_str())
    }
}

impl<'de> Deserialize<'de> for TextEncoding {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct EncodingVisitor;

        impl Visitor<'_> for EncodingVisitor {
            type Value = TextEncoding;

            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("a text encoding string")
            }

            fn visit_str<E: de::Error>(self, v: &str) -> Result<Self::Value, E> {
                Ok(TextEncoding::from_normalized(v))
            }

            fn visit_none<E: de::Error>(self) -> Result<Self::Value, E> {
                Ok(TextEncoding::Utf8)
            }

            fn visit_unit<E: de::Error>(self) -> Result<Self::Value, E> {
                Ok(TextEncoding::Utf8)
            }
        }

        deserializer.deserialize_any(EncodingVisitor)
    }
}

/// Identifies a file's on-disk state (exact nanosecond mtime + byte size) so external
/// modifications can be detected before overwriting.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileVersion {
    pub mtime_secs: i64,
    pub mtime_nanos: u32,
    pub size: u64,
}

impl FileVersion {
    pub fn as_f64_secs(self) -> f64 {
        (self.mtime_secs as f64) + (self.mtime_nanos as f64) * 1e-9
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Settings {
    pub theme: ThemePref,
    pub font_size: u8,
    pub font_preset: FontPreset,
    pub custom_font: String,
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
    /// Clamps font size: `<= 0` resets to `DEFAULT_FONT_SIZE` (15), else clamped to `12..=28`.
    pub const fn clamp_font_size_u8(size: u8) -> u8 {
        if size == 0 {
            DEFAULT_FONT_SIZE
        } else if size < MIN_FONT_SIZE {
            MIN_FONT_SIZE
        } else if size > MAX_FONT_SIZE {
            MAX_FONT_SIZE
        } else {
            size
        }
    }

    pub fn clamp_font_size_f64(size: f64) -> u8 {
        if !size.is_finite() {
            return DEFAULT_FONT_SIZE;
        }
        let rounded = size.round();
        if rounded <= 0.0 {
            DEFAULT_FONT_SIZE
        } else if rounded < f64::from(MIN_FONT_SIZE) {
            MIN_FONT_SIZE
        } else if rounded > f64::from(MAX_FONT_SIZE) {
            MAX_FONT_SIZE
        } else {
            rounded as u8
        }
    }

    pub fn clamp_font_size(&mut self) {
        self.font_size = Self::clamp_font_size_u8(self.font_size);
    }

    pub fn normalize(&mut self) {
        self.clamp_font_size();
        let trimmed = self.custom_font.trim();
        if trimmed.len() != self.custom_font.len() {
            self.custom_font = trimmed.to_owned();
        }
    }

    /// Tolerantly decodes settings from a JSON value, ignoring invalid types and unknown fields.
    pub fn from_json_value(value: &Value) -> Self {
        let Some(obj) = value.as_object() else {
            return Self::default();
        };

        let theme = obj
            .get("theme")
            .and_then(Value::as_str)
            .map(ThemePref::from_normalized)
            .unwrap_or_default();

        let font_size = obj
            .get("font_size")
            .and_then(Value::as_f64)
            .filter(|v| v.is_finite())
            .map(Self::clamp_font_size_f64)
            .unwrap_or(DEFAULT_FONT_SIZE);

        let font_preset = obj
            .get("font_preset")
            .and_then(Value::as_str)
            .map(FontPreset::from_normalized)
            .unwrap_or_default();

        let custom_font = obj
            .get("custom_font")
            .and_then(Value::as_str)
            .map(|s| s.trim().to_owned())
            .unwrap_or_default();

        let spellcheck = obj
            .get("spellcheck")
            .and_then(Value::as_bool)
            .unwrap_or(true);

        Self {
            theme,
            font_size,
            font_preset,
            custom_font,
            spellcheck,
        }
    }
}

impl<'de> Deserialize<'de> for Settings {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let value = Value::deserialize(deserializer)?;
        Ok(Self::from_json_value(&value))
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Tab {
    pub id: u64,
    pub title: String,
    pub content: String,
    /// Exact path on disk; empty strings normalize to `None`. Never trimmed.
    pub file_path: Option<String>,
    /// Invariant: only disk-backed tabs (`file_path.is_some()`) can be dirty.
    pub dirty: bool,
    /// Last content known to match disk; used for exact dirty recomputation (e.g. after Undo).
    pub disk_snapshot: Option<String>,
    /// Last known on-disk file version for conflict detection.
    pub disk_version: Option<FileVersion>,
    pub encoding: TextEncoding,
    /// Unix seconds when content last changed (in-app edit or loaded file mtime).
    pub edited_at_secs: Option<f64>,
    /// Monotonic counter incremented whenever content changes.
    pub revision: u64,
}

impl Tab {
    /// Display title only; never used for file identity.
    pub fn sanitize_title(raw: &str) -> String {
        let cleaned = raw.replace(['\n', '\r'], " ");
        let trimmed = cleaned.trim();
        if trimmed.is_empty() {
            DEFAULT_TAB_TITLE.to_owned()
        } else {
            trimmed.to_owned()
        }
    }

    pub fn new_untitled(id: u64) -> Self {
        Self {
            id,
            title: DEFAULT_TAB_TITLE.to_owned(),
            content: String::new(),
            file_path: None,
            dirty: false,
            disk_snapshot: None,
            disk_version: None,
            encoding: TextEncoding::Utf8,
            edited_at_secs: None,
            revision: 0,
        }
    }

    pub fn from_loaded_document(id: u64, path: &Path, doc: &LoadedDocument) -> Self {
        let standardized = file_io::standardize_path(path);
        let path_str = standardized.to_string_lossy().into_owned();
        let file_path = if path_str.is_empty() {
            None
        } else {
            Some(path_str)
        };
        let raw_title = standardized
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();

        Self {
            id,
            title: Self::sanitize_title(&raw_title),
            content: doc.text.clone(),
            file_path,
            dirty: false,
            disk_snapshot: Some(doc.text.clone()),
            disk_version: doc.version,
            encoding: doc.encoding,
            edited_at_secs: doc.version.map(FileVersion::as_f64_secs),
            revision: 0,
        }
    }

    pub fn is_untouched_untitled(&self) -> bool {
        self.file_path.is_none() && self.title == DEFAULT_TAB_TITLE && self.content.is_empty()
    }

    pub fn is_linked_to(&self, path: &Path) -> bool {
        self.file_path
            .as_deref()
            .is_some_and(|p| file_io::is_same_file(Path::new(p), path))
    }

    pub fn suggested_save_filename(&self) -> String {
        if let Some(ref p) = self.file_path
            && let Some(name) = Path::new(p).file_name()
        {
            let name_str = name.to_string_lossy();
            if !name_str.is_empty() {
                return name_str.into_owned();
            }
        }
        let name = self.title.replace('/', "-");
        // As in Finder, an extension has no spaces ("v1.2 notes" has none).
        let has_extension = Path::new(&name).extension().is_some_and(|ext| {
            !ext.is_empty() && !ext.to_string_lossy().contains(char::is_whitespace)
        });
        if has_extension {
            name
        } else {
            format!("{name}.txt")
        }
    }

    pub fn recompute_dirty(&mut self) {
        if self.file_path.is_none() {
            self.dirty = false;
            return;
        }
        self.dirty = match self.disk_snapshot.as_deref() {
            None => true,
            Some(snapshot) => self.content != snapshot,
        };
    }

    /// Updates content if changed, recording edit timestamp, bumping revision, and recomputing dirty.
    pub fn update_content(&mut self, content: &str, now_secs: f64) -> bool {
        if self.content == content {
            return false;
        }
        self.content.clear();
        self.content.push_str(content);
        self.edited_at_secs = Some(now_secs);
        self.revision = self.revision.saturating_add(1);
        self.recompute_dirty();
        true
    }

    /// Records a successful write of `saved_content`. Edits made while saving stay dirty.
    pub fn mark_saved(
        &mut self,
        path: String,
        version: Option<FileVersion>,
        encoding: TextEncoding,
        saved_content: &str,
    ) {
        let standardized = file_io::standardize_path(Path::new(&path));
        if let Some(name) = standardized.file_name() {
            let name_str = name.to_string_lossy();
            if !name_str.is_empty() {
                self.title = Self::sanitize_title(&name_str);
            }
        }
        let path_str = standardized.to_string_lossy().into_owned();
        self.file_path = if path_str.is_empty() {
            None
        } else {
            Some(path_str)
        };
        self.disk_snapshot = Some(saved_content.to_owned());
        self.disk_version = version;
        self.encoding = encoding;
        self.recompute_dirty();
    }

    /// Replaces content with `doc` from disk and marks the tab clean.
    pub fn reload(&mut self, doc: &LoadedDocument) {
        self.content = doc.text.clone();
        self.edited_at_secs = doc
            .version
            .map(FileVersion::as_f64_secs)
            .or(self.edited_at_secs);
        self.revision = self.revision.saturating_add(1);
        self.update_disk_baseline(doc);
    }

    /// Updates known disk baseline without touching `content`.
    pub fn update_disk_baseline(&mut self, doc: &LoadedDocument) {
        self.disk_snapshot = Some(doc.text.clone());
        self.disk_version = doc.version;
        self.encoding = doc.encoding;
        self.recompute_dirty();
    }

    /// Linked file disappeared on disk: marks dirty (content is now the only copy) while keeping
    /// `disk_version` intact so a changed file reappearing at that path triggers a conflict.
    pub fn mark_disk_file_missing(&mut self) {
        self.disk_snapshot = None;
        self.recompute_dirty();
    }
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct PersistedTab {
    pub title: String,
    pub content: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub file_path: Option<String>,
    pub dirty: bool,
    pub encoding: TextEncoding,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub disk_version: Option<FileVersion>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub edited_at_secs: Option<f64>,
}

impl Default for PersistedTab {
    fn default() -> Self {
        Self {
            title: DEFAULT_TAB_TITLE.to_owned(),
            content: String::new(),
            file_path: None,
            dirty: false,
            encoding: TextEncoding::Utf8,
            disk_version: None,
            edited_at_secs: None,
        }
    }
}

impl PersistedTab {
    pub fn from_tab(tab: &Tab) -> Self {
        let file_path = tab.file_path.as_ref().filter(|p| !p.is_empty()).cloned();
        let dirty = file_path.is_some() && tab.dirty;
        Self {
            title: Tab::sanitize_title(&tab.title),
            content: tab.content.clone(),
            file_path,
            dirty,
            encoding: tab.encoding,
            disk_version: tab.disk_version,
            edited_at_secs: tab.edited_at_secs,
        }
    }

    /// Restores a runtime `Tab` without touching disk. Clean disk tabs use their content as the
    /// disk snapshot; dirty disk tabs leave `disk_snapshot = None` until refreshed asynchronously.
    pub fn into_tab(self, id: u64) -> Tab {
        let title = Tab::sanitize_title(&self.title);
        let file_path = self.file_path.filter(|p| !p.is_empty());
        let dirty = file_path.is_some() && self.dirty;
        let disk_snapshot = if file_path.is_some() && !dirty {
            Some(self.content.clone())
        } else {
            None
        };
        let edited_at_secs = self
            .edited_at_secs
            .or_else(|| self.disk_version.map(FileVersion::as_f64_secs));

        Tab {
            id,
            title,
            content: self.content,
            file_path,
            dirty,
            disk_snapshot,
            disk_version: self.disk_version,
            encoding: self.encoding,
            edited_at_secs,
            revision: 0,
        }
    }

    /// Parses a single tab entry tolerantly. Missing or non-string `content`, or a non-string
    /// non-null `file_path`, marks the entry malformed (`None`).
    pub fn from_json_value(value: &Value) -> Option<Self> {
        let obj = value.as_object()?;
        let content = obj.get("content")?.as_str()?.to_owned();

        let file_path = match obj.get("file_path") {
            None | Some(Value::Null) => None,
            Some(Value::String(s)) => {
                if s.is_empty() {
                    None
                } else {
                    Some(s.clone())
                }
            }
            Some(_) => return None,
        };

        let title = obj
            .get("title")
            .and_then(Value::as_str)
            .map(Tab::sanitize_title)
            .unwrap_or_else(|| DEFAULT_TAB_TITLE.to_owned());

        let dirty =
            file_path.is_some() && obj.get("dirty").and_then(Value::as_bool).unwrap_or(false);

        let encoding = obj
            .get("encoding")
            .and_then(Value::as_str)
            .map(TextEncoding::from_normalized)
            .unwrap_or(TextEncoding::Utf8);

        let disk_version = obj
            .get("disk_version")
            .and_then(|v| serde_json::from_value::<FileVersion>(v.clone()).ok());

        let edited_at_secs = obj
            .get("edited_at_secs")
            .and_then(Value::as_f64)
            .filter(|v| v.is_finite());

        Some(Self {
            title,
            content,
            file_path,
            dirty,
            encoding,
            disk_version,
            edited_at_secs,
        })
    }
}

impl<'de> Deserialize<'de> for PersistedTab {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let value = Value::deserialize(deserializer)?;
        Self::from_json_value(&value).ok_or_else(|| de::Error::custom("invalid persisted tab"))
    }
}

/// Entry stored in `ClosedTabHistory`.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct ClosedTabEntry {
    pub tab: PersistedTab,
    pub index: usize,
}

impl ClosedTabEntry {
    pub fn is_file_reference(&self) -> bool {
        self.tab.file_path.is_some()
    }

    pub fn from_json_value(value: &Value) -> Option<Self> {
        let obj = value.as_object()?;
        let tab = PersistedTab::from_json_value(obj.get("tab")?)?;
        let index_u64 = obj.get("index")?.as_u64()?;
        let index = usize::try_from(index_u64).ok()?;
        Some(Self { tab, index })
    }
}

impl<'de> Deserialize<'de> for ClosedTabEntry {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let value = Value::deserialize(deserializer)?;
        Self::from_json_value(&value).ok_or_else(|| de::Error::custom("invalid closed tab entry"))
    }
}

/// Persisted history of closed tabs (most recent last).
/// Disk-backed file references are bounded to `CLOSED_FILE_REF_LIMIT`; non-empty scratchpads are
/// never evicted automatically because this history holds their only copy.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(transparent)]
pub struct ClosedTabHistory {
    entries: Vec<ClosedTabEntry>,
}

impl ClosedTabHistory {
    pub fn new() -> Self {
        Self {
            entries: Vec::new(),
        }
    }

    pub fn from_entries(entries: Vec<ClosedTabEntry>) -> Self {
        let mut history = Self { entries };
        history.evict_old_file_references();
        history
    }

    pub fn entries(&self) -> &[ClosedTabEntry] {
        &self.entries
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    /// Records a closed tab. Empty scratchpads are ignored.
    pub fn push(&mut self, tab: &Tab, index: usize) {
        let persisted = if let Some(ref path) = tab.file_path {
            PersistedTab {
                title: Tab::sanitize_title(&tab.title),
                content: String::new(),
                file_path: Some(path.clone()),
                dirty: false,
                encoding: tab.encoding,
                disk_version: None,
                edited_at_secs: None,
            }
        } else if !tab.content.is_empty() {
            PersistedTab::from_tab(tab)
        } else {
            return;
        };

        self.entries.push(ClosedTabEntry {
            tab: persisted,
            index,
        });
        self.evict_old_file_references();
    }

    pub fn pop_last(&mut self) -> Option<ClosedTabEntry> {
        self.entries.pop()
    }

    fn evict_old_file_references(&mut self) {
        let mut file_refs = self
            .entries
            .iter()
            .filter(|e| e.is_file_reference())
            .count();
        while file_refs > CLOSED_FILE_REF_LIMIT {
            if let Some(oldest) = self
                .entries
                .iter()
                .position(ClosedTabEntry::is_file_reference)
            {
                self.entries.remove(oldest);
                file_refs -= 1;
            } else {
                break;
            }
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct SessionData {
    pub version: u32,
    pub tabs: Vec<PersistedTab>,
    pub active_tab: usize,
    pub settings: Settings,
    pub recently_closed: ClosedTabHistory,
    #[serde(skip)]
    pub skipped_entries: usize,
}

impl Default for SessionData {
    fn default() -> Self {
        Self {
            version: SESSION_SCHEMA_VERSION,
            tabs: Vec::new(),
            active_tab: 0,
            settings: Settings::default(),
            recently_closed: ClosedTabHistory::new(),
            skipped_entries: 0,
        }
    }
}

impl SessionData {
    pub fn from_state(
        tabs: &[Tab],
        active_tab: usize,
        settings: &Settings,
        recently_closed: &ClosedTabHistory,
    ) -> Self {
        let clamped_active = if tabs.is_empty() {
            0
        } else {
            active_tab.min(tabs.len() - 1)
        };
        Self {
            version: SESSION_SCHEMA_VERSION,
            tabs: tabs.iter().map(PersistedTab::from_tab).collect(),
            active_tab: clamped_active,
            settings: settings.clone(),
            recently_closed: recently_closed.clone(),
            skipped_entries: 0,
        }
    }

    /// Resilient lossy parser from raw JSON bytes.
    /// Returns `Err` if JSON is invalid, root is not an object, or `tabs` is missing/not an array
    /// or yields 0 valid entries (so the caller falls back to the backup).
    pub fn from_json_bytes(bytes: &[u8]) -> Result<Self, String> {
        let value: Value =
            serde_json::from_slice(bytes).map_err(|e| format!("Invalid session JSON: {e}"))?;
        Self::from_json_value(&value)
    }

    pub fn from_json_value(value: &Value) -> Result<Self, String> {
        let obj = value
            .as_object()
            .ok_or_else(|| "Session root must be a JSON object".to_owned())?;

        let version = obj
            .get("version")
            .and_then(Value::as_u64)
            .and_then(|v| u32::try_from(v).ok())
            .unwrap_or(SESSION_SCHEMA_VERSION);

        let raw_tabs = obj
            .get("tabs")
            .and_then(Value::as_array)
            .ok_or_else(|| "Session is missing a valid tabs array".to_owned())?;

        let mut tabs = Vec::with_capacity(raw_tabs.len());
        let mut skipped_entries = 0usize;
        for item in raw_tabs {
            match PersistedTab::from_json_value(item) {
                Some(tab) => tabs.push(tab),
                None => skipped_entries += 1,
            }
        }

        if tabs.is_empty() {
            return Err("Session contains no valid tabs".to_owned());
        }

        let mut history_entries = Vec::new();
        if let Some(raw_closed) = obj.get("recently_closed")
            && !raw_closed.is_null()
        {
            if let Some(arr) = raw_closed.as_array() {
                for item in arr {
                    match ClosedTabEntry::from_json_value(item) {
                        Some(entry) => history_entries.push(entry),
                        None => skipped_entries += 1,
                    }
                }
            } else {
                skipped_entries += 1;
            }
        }

        let active_tab = obj
            .get("active_tab")
            .and_then(Value::as_u64)
            .and_then(|v| usize::try_from(v).ok())
            .unwrap_or(0)
            .min(tabs.len() - 1);

        let settings = obj
            .get("settings")
            .map(Settings::from_json_value)
            .unwrap_or_default();

        Ok(Self {
            version,
            tabs,
            active_tab,
            settings,
            recently_closed: ClosedTabHistory::from_entries(history_entries),
            skipped_entries,
        })
    }

    /// Reconstructs runtime tabs, clamped active index, normalized settings, and closed history.
    /// Always guarantees at least one tab exists.
    pub fn into_runtime_state(mut self) -> (Vec<Tab>, usize, Settings, ClosedTabHistory) {
        self.settings.normalize();
        if self.tabs.is_empty() {
            return (
                vec![Tab::new_untitled(1)],
                0,
                self.settings,
                self.recently_closed,
            );
        }
        let tabs: Vec<Tab> = self
            .tabs
            .into_iter()
            .enumerate()
            .map(|(i, pt)| pt.into_tab((i as u64) + 1))
            .collect();
        let active = self.active_tab.min(tabs.len() - 1);
        (tabs, active, self.settings, self.recently_closed)
    }
}

impl<'de> Deserialize<'de> for SessionData {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let value = Value::deserialize(deserializer)?;
        Self::from_json_value(&value).map_err(de::Error::custom)
    }
}
