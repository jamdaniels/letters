//! Settings popover, theme, typography, font zoom, spellcheck, and window-wide shortcuts.

use std::sync::LazyLock;

use rune::tok::motion;
use rune::{Chord, Key, KeyEvent, Tx};

use crate::menus::keys;
use crate::model::{DEFAULT_FONT_SIZE, FontPreset, MAX_FONT_SIZE, MIN_FONT_SIZE, ThemePref};

use super::LettersState;

struct CaptureChords {
    settings: Option<Chord>,
    new_tab: Option<Chord>,
    close_tab: Option<Chord>,
    reopen_closed_tab: Option<Chord>,
    open: Option<Chord>,
    save_as: Option<Chord>,
    save: Option<Chord>,
    copy_all: Option<Chord>,
    find: Option<Chord>,
    find_next: Option<Chord>,
    find_prev: Option<Chord>,
    zoom_in: Option<Chord>,
    zoom_plus: Option<Chord>,
    zoom_shift_eq: Option<Chord>,
    zoom_out: Option<Chord>,
    zoom_reset: Option<Chord>,
    full_screen: Option<Chord>,
    next_tab: Option<Chord>,
    prev_tab: Option<Chord>,
    digits: [Option<Chord>; 9],
}

static CAPTURE_CHORDS: LazyLock<CaptureChords> = LazyLock::new(|| CaptureChords {
    settings: Chord::parse(keys::SETTINGS).ok(),
    new_tab: Chord::parse(keys::NEW_TAB).ok(),
    close_tab: Chord::parse(keys::CLOSE_TAB).ok(),
    reopen_closed_tab: Chord::parse(keys::REOPEN_CLOSED_TAB).ok(),
    open: Chord::parse(keys::OPEN).ok(),
    save_as: Chord::parse(keys::SAVE_AS).ok(),
    save: Chord::parse(keys::SAVE).ok(),
    copy_all: Chord::parse(keys::COPY_ALL).ok(),
    find: Chord::parse(keys::FIND).ok(),
    find_next: Chord::parse(keys::FIND_NEXT).ok(),
    find_prev: Chord::parse(keys::FIND_PREV).ok(),
    zoom_in: Chord::parse(keys::ZOOM_IN).ok(),
    zoom_plus: Chord::parse("mod++").ok(),
    zoom_shift_eq: Chord::parse("mod+shift+=").ok(),
    zoom_out: Chord::parse(keys::ZOOM_OUT).ok(),
    zoom_reset: Chord::parse(keys::ZOOM_RESET).ok(),
    full_screen: Chord::parse(keys::FULL_SCREEN).ok(),
    next_tab: Chord::parse(keys::NEXT_TAB).ok(),
    prev_tab: Chord::parse(keys::PREV_TAB).ok(),
    digits: std::array::from_fn(|i| Chord::parse(&format!("mod+{}", i + 1)).ok()),
});

impl LettersState {
    pub fn apply_editor_font(&self, tx: &mut Tx) {
        tx.set_font_families(self.settings.editor_font_stack(), "ui-monospace");
    }

    pub fn apply_theme(&self) {
        if let Some(handle) = self.app_handle() {
            handle.set_color_scheme(self.settings.theme.color_scheme());
        }
    }

    pub fn toggle_settings(&mut self) {
        self.settings_open = !self.settings_open;
    }

    pub fn open_settings(&mut self) {
        self.settings_open = true;
    }

    pub fn close_settings(&mut self, tx: &mut Tx) {
        self.settings_open = false;
        self.focus_active_editor(tx);
    }

    pub fn toggle_spellcheck(&mut self, tx: &mut Tx) {
        self.settings.spellcheck = !self.settings.spellcheck;
        self.schedule_autosave(tx);
    }

    pub fn set_theme(&mut self, pref: ThemePref, tx: &mut Tx) {
        if self.settings.theme == pref {
            return;
        }
        self.settings.theme = pref;
        self.apply_theme();
        tx.color_motion(motion::CALM);
        self.schedule_autosave(tx);
    }

    pub fn set_font_size(&mut self, size: f32, tx: &mut Tx) {
        let clamped = size.round().clamp(MIN_FONT_SIZE, MAX_FONT_SIZE);
        if (self.settings.font_size - clamped).abs() < f32::EPSILON {
            return;
        }
        self.settings.font_size = clamped;
        self.schedule_autosave(tx);
    }

    pub fn zoom_in(&mut self, tx: &mut Tx) {
        self.set_font_size(self.settings.font_size + 1.0, tx);
    }

    pub fn zoom_out(&mut self, tx: &mut Tx) {
        self.set_font_size(self.settings.font_size - 1.0, tx);
    }

    pub fn zoom_reset(&mut self, tx: &mut Tx) {
        self.set_font_size(DEFAULT_FONT_SIZE, tx);
    }

    pub fn set_font_preset(&mut self, preset: FontPreset, tx: &mut Tx) {
        self.settings.font_preset = preset;
        // Selecting a preset clears any custom font override so the preset takes effect right away.
        if !self.settings.custom_font.is_empty() {
            self.settings.custom_font.clear();
            self.custom_font_edit.replace_text("");
        }
        self.apply_editor_font(tx);
        self.schedule_autosave(tx);
    }

    pub fn on_custom_font_changed(&mut self, tx: &mut Tx) {
        let next = self.custom_font_edit.text.trim().to_owned();
        if self.settings.custom_font != next {
            self.settings.custom_font = next;
            self.apply_editor_font(tx);
            self.schedule_autosave(tx);
        }
    }

    pub fn clear_custom_font(&mut self, tx: &mut Tx) {
        self.custom_font_edit.replace_text("");
        self.settings.custom_font.clear();
        self.apply_editor_font(tx);
        self.schedule_autosave(tx);
    }

    #[cfg(not(target_os = "macos"))]
    pub fn send_edit_chord(&mut self, ch: char, shift: bool, tx: &mut Tx) {
        if !tx.text_focused() {
            self.focus_active_editor(tx);
        }
        tx.send_key(KeyEvent {
            key: Key::Command(ch),
            mods: rune::Mods {
                cmd: true,
                shift,
                ..rune::Mods::default()
            },
        });
    }

    /// Window-wide shortcuts. Native menus dispatch first on macOS, Windows, and Linux desktops
    /// with an exported global menu; this handles everything else (Linux without global menu,
    /// alternate zoom-in spellings, `mod+1..9`, and headless runs). Escape is handled by the
    /// rename field and `El::on_escape` surfaces.
    pub fn handle_key_capture(&mut self, ev: &KeyEvent, tx: &mut Tx) -> bool {
        let is_f11 = !cfg!(target_os = "macos") && ev.key == Key::Function(11);
        if !ev.mods.cmd && !ev.mods.ctrl && !is_f11 {
            return false;
        }

        let chords = &*CAPTURE_CHORDS;
        let is = |chord: &Option<Chord>| chord.as_ref().is_some_and(|c| c.matches_tx(ev, tx));

        if is(&chords.settings) {
            self.open_settings();
            true
        } else if is(&chords.reopen_closed_tab) {
            self.reopen_closed_tab(tx);
            true
        } else if is(&chords.new_tab) {
            self.new_tab(tx);
            true
        } else if is(&chords.close_tab) {
            self.close_active_tab(tx);
            true
        } else if is(&chords.open) {
            self.open_file_dialog(tx);
            true
        } else if is(&chords.save_as) {
            self.save_active_as(tx);
            true
        } else if is(&chords.save) {
            self.save_active(tx);
            true
        } else if is(&chords.copy_all) {
            self.copy_active_content(tx);
            true
        } else if is(&chords.find_prev) {
            self.step_find(false, tx);
            true
        } else if is(&chords.find_next) {
            self.step_find(true, tx);
            true
        } else if is(&chords.find) {
            self.toggle_find(tx);
            true
        } else if is(&chords.zoom_in) || is(&chords.zoom_plus) || is(&chords.zoom_shift_eq) {
            self.zoom_in(tx);
            true
        } else if is(&chords.zoom_out) {
            self.zoom_out(tx);
            true
        } else if is(&chords.zoom_reset) {
            self.zoom_reset(tx);
            true
        } else if is(&chords.full_screen) {
            tx.toggle_full_screen();
            true
        } else if is(&chords.prev_tab) {
            self.cycle_tab(false, tx);
            true
        } else if is(&chords.next_tab) {
            self.cycle_tab(true, tx);
            true
        } else if let Some(idx) = chords.digits.iter().position(is) {
            let n = idx + 1;
            if n <= self.tabs.len() {
                self.select_tab(idx, tx);
            } else if n == 9 && !self.tabs.is_empty() {
                self.select_tab(self.tabs.len() - 1, tx);
            }
            true
        } else {
            false
        }
    }
}
