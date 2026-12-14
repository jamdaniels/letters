//! Settings popover, theme, typography, font zoom, spellcheck, and window-wide shortcuts.

use std::sync::OnceLock;

use rune::tok::motion;
use rune::{Chord, KeyEvent, Tx};

use crate::model::{DEFAULT_FONT_SIZE, FontPreset, MAX_FONT_SIZE, MIN_FONT_SIZE, ThemePref};

use super::LettersState;

struct CaptureChords {
    new_tab: Option<Chord>,
    close_tab: Option<Chord>,
    open: Option<Chord>,
    save_as: Option<Chord>,
    save: Option<Chord>,
    copy_all: Option<Chord>,
    find: Option<Chord>,
    zoom_plus: Option<Chord>,
    zoom_shift_eq: Option<Chord>,
    digits: [Option<Chord>; 9],
}

fn capture_chords() -> &'static CaptureChords {
    static CAPTURE_CHORDS: OnceLock<CaptureChords> = OnceLock::new();
    CAPTURE_CHORDS.get_or_init(|| CaptureChords {
        new_tab: Chord::parse("mod+t").ok(),
        close_tab: Chord::parse("mod+w").ok(),
        open: Chord::parse("mod+o").ok(),
        save_as: Chord::parse("mod+shift+s").ok(),
        save: Chord::parse("mod+s").ok(),
        copy_all: Chord::parse("mod+shift+c").ok(),
        find: Chord::parse("mod+f").ok(),
        zoom_plus: Chord::parse("mod++").ok(),
        zoom_shift_eq: Chord::parse("mod+shift+=").ok(),
        digits: std::array::from_fn(|i| Chord::parse(&format!("mod+{}", i + 1)).ok()),
    })
}

impl LettersState {
    pub fn apply_editor_font(&self, tx: &mut Tx) {
        tx.set_font_families(self.settings.editor_font_stack(), "ui-monospace");
    }

    pub fn apply_theme(&self, tx: &mut Tx) {
        let scheme = self.settings.theme.color_scheme();
        tx.set_color_scheme(scheme);
        if let Some(handle) = &self.app_handle {
            handle.set_color_scheme(scheme);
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
        self.apply_theme(tx);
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

    // --- Edit menu dispatch (works across Windows/Linux; macOS uses standard_menus) ---

    #[cfg(not(target_os = "macos"))]
    pub fn send_edit_chord(&mut self, ch: char, shift: bool, tx: &mut Tx) {
        if !tx.text_focused() {
            self.focus_active_editor(tx);
        }
        tx.send_key(KeyEvent {
            key: rune::Key::Command(ch),
            mods: rune::Mods {
                cmd: true,
                shift,
                ..rune::Mods::default()
            },
        });
    }

    // --- Window-wide key capture ---

    /// Window-wide shortcuts. Escape is not handled here: the rename field, the settings popover
    /// (`El::on_escape`) and the find bar (`El::on_escape`) each close themselves.
    pub fn handle_key_capture(&mut self, ev: &KeyEvent, tx: &mut Tx) -> bool {
        if !ev.mods.cmd && !ev.mods.ctrl {
            return false;
        }

        // Cross-platform primary shortcuts (`mod` = Cmd on macOS, Ctrl on Windows/Linux).
        let chords = capture_chords();
        let is = |chord: &Option<Chord>| chord.as_ref().is_some_and(|c| c.matches_tx(ev, tx));

        let handled = if is(&chords.new_tab) {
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
        } else if is(&chords.find) {
            self.toggle_find(tx);
            true
        } else if is(&chords.zoom_plus) || is(&chords.zoom_shift_eq) {
            // `mod+=` belongs to View > Increase Font Size; these are its other spellings.
            self.zoom_in(tx);
            true
        } else if let Some(idx) = chords.digits.iter().position(is) {
            // Cmd/Ctrl+1..9 switches tabs.
            let n = idx + 1;
            if n <= self.tabs.len() {
                self.select_tab(idx, tx);
            } else if n == 9 && !self.tabs.is_empty() {
                self.select_tab(self.tabs.len() - 1, tx);
            }
            true
        } else {
            false
        };

        if handled {
            self.poke_caret_blink(tx);
        }
        handled
    }
}
