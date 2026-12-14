//! Pure-Rust Rune view tree for Letters: tab strip, inline find bar, editor canvas,
//! bottom monospace status bar, and anchored settings popover.

mod editor;
mod find_bar;
mod settings;
mod status_bar;
mod tab_bar;

use std::sync::OnceLock;

use rune::{Cx, El, Family, HelpLook, Shadow, Side, TextStyle, Tx, col};

use crate::menus::shortcut;
use crate::model::DEFAULT_SANS_FAMILY;
use crate::state::LettersState;
use crate::theme::Palette;

fn cached_keycap(cell: &'static OnceLock<String>, spec: &str) -> [&'static str; 1] {
    let label = cell.get_or_init(|| {
        let sep = if cfg!(target_os = "macos") { " " } else { "+" };
        shortcut(spec).menu_keycaps().join(sep)
    });
    [label.as_str()]
}

pub(super) fn keys_new_tab() -> [&'static str; 1] {
    static CELL: OnceLock<String> = OnceLock::new();
    cached_keycap(&CELL, "mod+t")
}

pub(super) fn keys_close_tab() -> [&'static str; 1] {
    static CELL: OnceLock<String> = OnceLock::new();
    cached_keycap(&CELL, "mod+w")
}

pub(super) fn keys_find_prev() -> [&'static str; 1] {
    static CELL: OnceLock<String> = OnceLock::new();
    cached_keycap(&CELL, "mod+shift+g")
}

pub(super) fn keys_find_next() -> [&'static str; 1] {
    static CELL: OnceLock<String> = OnceLock::new();
    cached_keycap(&CELL, "mod+g")
}

pub(super) fn keys_escape() -> [&'static str; 1] {
    static CELL: OnceLock<String> = OnceLock::new();
    cached_keycap(&CELL, "escape")
}

pub(super) fn keys_zoom_out() -> [&'static str; 1] {
    static CELL: OnceLock<String> = OnceLock::new();
    cached_keycap(&CELL, "mod+-")
}

pub(super) fn keys_zoom_reset() -> [&'static str; 1] {
    static CELL: OnceLock<String> = OnceLock::new();
    cached_keycap(&CELL, "mod+0")
}

pub(super) fn keys_zoom_in() -> [&'static str; 1] {
    static CELL: OnceLock<String> = OnceLock::new();
    cached_keycap(&CELL, "mod+=")
}

pub(super) fn keys_copy_all() -> [&'static str; 1] {
    static CELL: OnceLock<String> = OnceLock::new();
    cached_keycap(&CELL, "mod+shift+c")
}

pub(super) fn keys_settings() -> [&'static str; 1] {
    static CELL: OnceLock<String> = OnceLock::new();
    cached_keycap(&CELL, "mod+,")
}

pub(super) fn ui_font(size: f32, weight: f32) -> TextStyle {
    TextStyle::new(size, weight)
        .family(Family::Named(DEFAULT_SANS_FAMILY))
        .lh((size * 1.35).round())
}

pub(super) fn mono_status_font(size: f32) -> TextStyle {
    TextStyle::new(size, 400.0)
        .family(Family::SystemMono)
        .lh((size * 1.4).round())
        .features("'tnum' 1")
}

pub fn view(s: &LettersState, cx: &mut Cx<LettersState>) -> El {
    let dark = s.settings.theme.is_dark(cx.system_dark());
    let p = Palette::for_mode(dark);
    let insets = cx.chrome_insets();
    let titlebar_inset = cx.titlebar_inset();

    cx.help_look(
        HelpLook::system(dark)
            .fill(p.surface)
            .ink(p.text)
            .ring(1.0, p.border)
            .radius(6.0)
            .padding(8.0, 5.0)
            .font(ui_font(11.5, 400.0))
            .side(Side::Top)
            .gap(6.0)
            .margin(8.0)
            .delay(0.22)
            .fade(0.12, 0.08, 0.97)
            .shadows([
                Shadow {
                    x: 0.0,
                    y: 4.0,
                    blur: 12.0,
                    color: p.shadow_lg,
                    ..Shadow::default()
                },
                Shadow {
                    x: 0.0,
                    y: 1.0,
                    blur: 2.0,
                    color: p.shadow_sm,
                    ..Shadow::default()
                },
            ]),
    );

    let mut root = col()
        .key("root")
        .w_full()
        .h_full()
        .fill(p.bg)
        .on_drop_files(|s: &mut LettersState, files, tx: &mut Tx| {
            s.drop_hover = false;
            s.open_paths(files, tx);
        })
        .on_drop_hover(|s: &mut LettersState, over, _| {
            s.drop_hover = over;
        })
        .child(tab_bar::tab_bar(s, dark, insets, titlebar_inset, p));

    if s.drop_hover {
        root = root.border(2.0, p.accent.alpha(0.75));
    }

    if s.find.open {
        root = root.child(find_bar::find_bar(s, p));
    }

    root = root
        .child(editor::editor_pane(s, p))
        .child(status_bar::status_bar(s, cx, p));

    if s.settings_open {
        root = root.child(settings::settings_popover(s, p));
    }

    root
}
