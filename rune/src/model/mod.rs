//! Core domain model for Letters: settings, tabs, word counts, timestamps, and find.

mod find;
mod tab;
mod time;

use rune::ColorScheme;
use serde::{Deserialize, Serialize};

pub use find::{FindState, find_matches};
pub use tab::{Tab, content_fingerprint};
#[cfg(test)]
pub use time::format_edited_full;
pub use time::{
    format_edited_indicator, format_word_count, next_local_midnight_unix_ms,
    system_time_to_unix_secs,
};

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

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub theme: ThemePref,
    pub font_size: f32,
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

fn quote_font_family(name: &str, fallback: &str) -> String {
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

#[cfg(test)]
mod tests {
    use super::*;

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
}
