//! Core domain model for Letters: tabs, settings, theme preference, and session schema.

use serde::{Deserialize, Serialize};

pub const DEFAULT_FONT_SIZE: u8 = 15;
pub const MIN_FONT_SIZE: u8 = 12;
pub const MAX_FONT_SIZE: u8 = 28;
pub const DEFAULT_TAB_TITLE: &str = "Untitled";
pub const SESSION_SCHEMA_VERSION: u32 = 1;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ThemePref {
    #[default]
    Auto,
    Dark,
    Light,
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
        match self {
            Self::Auto => 0,
            Self::Dark => 1,
            Self::Light => 2,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub theme: ThemePref,
    pub font_size: u8,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            theme: ThemePref::Auto,
            font_size: DEFAULT_FONT_SIZE,
        }
    }
}

impl Settings {
    pub fn clamp_font_size(&mut self) {
        self.font_size = self.font_size.clamp(MIN_FONT_SIZE, MAX_FONT_SIZE);
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Tab {
    pub id: u64,
    pub title: String,
    pub content: String,
}

impl Tab {
    pub fn new_untitled(id: u64) -> Self {
        Self {
            id,
            title: DEFAULT_TAB_TITLE.to_owned(),
            content: String::new(),
        }
    }

    pub fn from_persisted(id: u64, title: String, content: String) -> Self {
        let title = if title.trim().is_empty() {
            DEFAULT_TAB_TITLE.to_owned()
        } else {
            title
        };
        Self { id, title, content }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct PersistedTab {
    pub title: String,
    pub content: String,
}

impl PersistedTab {
    pub fn from_tab(tab: &Tab) -> Self {
        Self {
            title: tab.title.clone(),
            content: tab.content.clone(),
        }
    }

    pub fn into_tab(self, id: u64) -> Tab {
        Tab::from_persisted(id, self.title, self.content)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct SessionData {
    pub version: u32,
    pub tabs: Vec<PersistedTab>,
    pub active_tab: usize,
    pub settings: Settings,
}

impl Default for SessionData {
    fn default() -> Self {
        Self {
            version: SESSION_SCHEMA_VERSION,
            tabs: Vec::new(),
            active_tab: 0,
            settings: Settings::default(),
        }
    }
}

impl SessionData {
    pub fn from_tabs_and_settings(tabs: &[Tab], active_tab: usize, settings: &Settings) -> Self {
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
        }
    }

    /// Reconstructs runtime tabs, clamped active index, and clamped settings.
    /// Always guarantees at least one tab exists.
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
