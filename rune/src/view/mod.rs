//! Pure-Rust Rune view tree for Letters: tab strip, inline find bar, editor canvas,
//! bottom monospace status bar, and anchored settings popover.

mod editor;
mod find_bar;
mod settings;
mod status_bar;
mod tab_bar;

use std::sync::LazyLock;

use rune::{Cx, El, Family, HelpLook, Shadow, Side, TextStyle, Tx, col};

use crate::menus::{keys, shortcut};
use crate::model::DEFAULT_SANS_FAMILY;
use crate::state::LettersState;
use crate::theme::Palette;

pub(super) struct Keycaps {
    pub new_tab: String,
    pub close_tab: String,
    pub find_prev: String,
    pub find_next: String,
    pub escape: String,
    pub zoom_out: String,
    pub zoom_reset: String,
    pub zoom_in: String,
    pub copy_all: String,
    pub settings: String,
}

fn format_keycap(spec: &str) -> String {
    let sep = if cfg!(target_os = "macos") { " " } else { "+" };
    shortcut(spec).menu_keycaps().join(sep)
}

pub(super) static KEYCAPS: LazyLock<Keycaps> = LazyLock::new(|| Keycaps {
    new_tab: format_keycap(keys::NEW_TAB),
    close_tab: format_keycap(keys::CLOSE_TAB),
    find_prev: format_keycap(keys::FIND_PREV),
    find_next: format_keycap(keys::FIND_NEXT),
    escape: format_keycap("escape"),
    zoom_out: format_keycap(keys::ZOOM_OUT),
    zoom_reset: format_keycap(keys::ZOOM_RESET),
    zoom_in: format_keycap(keys::ZOOM_IN),
    copy_all: format_keycap(keys::COPY_ALL),
    settings: format_keycap(keys::SETTINGS),
});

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
