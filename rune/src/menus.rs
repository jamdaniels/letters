//! Native OS menu bar items (app, File, Edit, View and Window menus) wired to Letters actions
//! and shortcuts.

use rune::{AboutPanel, MenuItem, Shortcut, Tx};

use crate::state::LettersState;

pub(crate) mod keys {
    pub const SETTINGS: &str = "mod+,";
    pub const NEW_TAB: &str = "mod+t";
    pub const OPEN: &str = "mod+o";
    pub const REOPEN_CLOSED_TAB: &str = "mod+shift+t";
    pub const SAVE: &str = "mod+s";
    pub const SAVE_AS: &str = "mod+shift+s";
    pub const CLOSE_TAB: &str = "mod+w";
    pub const COPY_ALL: &str = "mod+shift+c";
    pub const FIND: &str = "mod+f";
    pub const FIND_NEXT: &str = "mod+g";
    pub const FIND_PREV: &str = "mod+shift+g";
    pub const ZOOM_IN: &str = "mod+=";
    pub const ZOOM_OUT: &str = "mod+-";
    pub const ZOOM_RESET: &str = "mod+0";
    pub const NEXT_TAB: &str = "ctrl+tab";
    pub const PREV_TAB: &str = "ctrl+shift+tab";
    #[cfg(target_os = "macos")]
    pub const FULL_SCREEN: &str = "ctrl+cmd+f";
    #[cfg(not(target_os = "macos"))]
    pub const FULL_SCREEN: &str = "f11";
}

pub(crate) fn shortcut(spec: &str) -> Shortcut {
    spec.parse().expect("valid menu shortcut")
}

pub fn native_menu_items() -> Vec<MenuItem<LettersState>> {
    let mut items = vec![
        MenuItem::about("About Letters", |_: &mut LettersState, _: &mut Tx| {
            let _ = AboutPanel::new()
                .name("Letters")
                .version(env!("CARGO_PKG_VERSION"))
                .build("")
                .show();
        })
        .id("app-about"),
        MenuItem::new("Settings…", |s: &mut LettersState, _: &mut Tx| {
            s.open_settings()
        })
        .id("app-settings")
        .key_equivalent(shortcut(keys::SETTINGS)),
        MenuItem::new("New Tab", |s: &mut LettersState, tx: &mut Tx| s.new_tab(tx))
            .id("file-new-tab")
            .menu("File")
            .menu_access_key('f')
            .access_key('n')
            .key_equivalent(shortcut(keys::NEW_TAB)),
        MenuItem::new("Open…", |s: &mut LettersState, tx: &mut Tx| {
            s.open_file_dialog(tx)
        })
        .id("file-open")
        .menu("File")
        .access_key('o')
        .key_equivalent(shortcut(keys::OPEN)),
        MenuItem::new("Reopen Closed Tab", |s: &mut LettersState, tx: &mut Tx| {
            s.reopen_closed_tab(tx)
        })
        .id("file-reopen-closed-tab")
        .menu("File")
        .access_key('r')
        .key_equivalent(shortcut(keys::REOPEN_CLOSED_TAB)),
        MenuItem::separator().menu("File"),
        MenuItem::new("Save", |s: &mut LettersState, tx: &mut Tx| {
            s.save_active(tx)
        })
        .id("file-save")
        .menu("File")
        .access_key('s')
        .key_equivalent(shortcut(keys::SAVE)),
        MenuItem::new("Save As…", |s: &mut LettersState, tx: &mut Tx| {
            s.save_active_as(tx)
        })
        .id("file-save-as")
        .menu("File")
        .access_key('a')
        .key_equivalent(shortcut(keys::SAVE_AS)),
        MenuItem::separator().menu("File"),
        MenuItem::new("Rename Tab…", |s: &mut LettersState, tx: &mut Tx| {
            s.rename_active_tab(tx)
        })
        .id("file-rename-tab")
        .menu("File")
        .access_key('m'),
        MenuItem::new(REVEAL_TITLE, |s: &mut LettersState, tx: &mut Tx| {
            s.reveal_active_file(tx)
        })
        .id("file-reveal")
        .menu("File")
        .access_key('h'),
        MenuItem::separator().menu("File"),
        MenuItem::new("Close Tab", |s: &mut LettersState, tx: &mut Tx| {
            s.close_active_tab(tx)
        })
        .id("file-close-tab")
        .menu("File")
        .access_key('c')
        .key_equivalent(shortcut(keys::CLOSE_TAB)),
    ];

    // On macOS, `App::standard_menus()` provides Undo/Redo/Cut/Copy/Paste/Select All;
    // on Windows/Linux we populate them explicitly for native Edit menu parity.
    #[cfg(not(target_os = "macos"))]
    {
        items.extend([
            MenuItem::new("Undo", |s: &mut LettersState, tx: &mut Tx| {
                s.send_edit_chord('z', false, tx)
            })
            .id("edit-undo")
            .menu("Edit")
            .menu_access_key('e')
            .key_equivalent(shortcut("mod+z"))
            .keys_first(),
            MenuItem::new("Redo", |s: &mut LettersState, tx: &mut Tx| {
                s.send_edit_chord('z', true, tx)
            })
            .id("edit-redo")
            .menu("Edit")
            .key_equivalent(shortcut("mod+shift+z"))
            .keys_first(),
            MenuItem::separator().menu("Edit"),
            MenuItem::new("Cut", |s: &mut LettersState, tx: &mut Tx| {
                s.send_edit_chord('x', false, tx)
            })
            .id("edit-cut")
            .menu("Edit")
            .key_equivalent(shortcut("mod+x"))
            .keys_first(),
            MenuItem::new("Copy", |s: &mut LettersState, tx: &mut Tx| {
                s.send_edit_chord('c', false, tx)
            })
            .id("edit-copy")
            .menu("Edit")
            .key_equivalent(shortcut("mod+c"))
            .keys_first(),
            MenuItem::new("Paste", |s: &mut LettersState, tx: &mut Tx| {
                s.send_edit_chord('v', false, tx)
            })
            .id("edit-paste")
            .menu("Edit")
            .key_equivalent(shortcut("mod+v"))
            .keys_first(),
            MenuItem::new("Select All", |s: &mut LettersState, tx: &mut Tx| {
                s.send_edit_chord('a', false, tx)
            })
            .id("edit-select-all")
            .menu("Edit")
            .key_equivalent(shortcut("mod+a"))
            .keys_first(),
        ]);
    }

    items.extend([
        MenuItem::new("Copy All", |s: &mut LettersState, tx: &mut Tx| {
            s.copy_active_content(tx)
        })
        .id("edit-copy-all")
        .menu("Edit")
        .after(COPY_MENU_ANCHOR)
        .access_key('l')
        .key_equivalent(shortcut(keys::COPY_ALL)),
        MenuItem::separator().menu("Edit"),
        MenuItem::new("Find…", |s: &mut LettersState, tx: &mut Tx| {
            s.toggle_find(tx)
        })
        .id("edit-find")
        .menu("Edit")
        .access_key('f')
        .key_equivalent(shortcut(keys::FIND)),
        MenuItem::new("Find Next", |s: &mut LettersState, tx: &mut Tx| {
            s.step_find(true, tx)
        })
        .id("edit-find-next")
        .menu("Edit")
        .access_key('n')
        .key_equivalent(shortcut(keys::FIND_NEXT)),
        MenuItem::new("Find Previous", |s: &mut LettersState, tx: &mut Tx| {
            s.step_find(false, tx)
        })
        .id("edit-find-previous")
        .menu("Edit")
        .access_key('v')
        .key_equivalent(shortcut(keys::FIND_PREV)),
        MenuItem::new("Increase Font Size", |s: &mut LettersState, tx: &mut Tx| {
            s.zoom_in(tx)
        })
        .id("view-zoom-in")
        .menu("View")
        .menu_access_key('v')
        .access_key('i')
        .key_equivalent(shortcut(keys::ZOOM_IN)),
        MenuItem::new("Decrease Font Size", |s: &mut LettersState, tx: &mut Tx| {
            s.zoom_out(tx)
        })
        .id("view-zoom-out")
        .menu("View")
        .access_key('d')
        .key_equivalent(shortcut(keys::ZOOM_OUT)),
        MenuItem::new("Reset Font Size", |s: &mut LettersState, tx: &mut Tx| {
            s.zoom_reset(tx)
        })
        .id("view-zoom-reset")
        .menu("View")
        .access_key('r')
        .key_equivalent(shortcut(keys::ZOOM_RESET)),
        MenuItem::separator().menu("View"),
        MenuItem::new("Toggle Full Screen", |_: &mut LettersState, tx: &mut Tx| {
            tx.toggle_full_screen()
        })
        .id("view-full-screen")
        .menu("View")
        .access_key('f')
        .key_equivalent(shortcut(keys::FULL_SCREEN)),
        MenuItem::new("Show Next Tab", |s: &mut LettersState, tx: &mut Tx| {
            s.cycle_tab(true, tx)
        })
        .id("window-next-tab")
        .menu("Window")
        .menu_access_key('w')
        .access_key('n')
        .key_equivalent(shortcut(keys::NEXT_TAB)),
        MenuItem::new("Show Previous Tab", |s: &mut LettersState, tx: &mut Tx| {
            s.cycle_tab(false, tx)
        })
        .id("window-previous-tab")
        .menu("Window")
        .access_key('p')
        .key_equivalent(shortcut(keys::PREV_TAB)),
    ]);

    items
}

#[cfg(target_os = "macos")]
const COPY_MENU_ANCHOR: &str = "copy:";
#[cfg(not(target_os = "macos"))]
const COPY_MENU_ANCHOR: &str = "edit-copy";

#[cfg(target_os = "macos")]
pub(crate) const REVEAL_TITLE: &str = "Show in Finder";
#[cfg(target_os = "windows")]
pub(crate) const REVEAL_TITLE: &str = "Show in Explorer";
#[cfg(not(any(target_os = "macos", target_os = "windows")))]
pub(crate) const REVEAL_TITLE: &str = "Show in Folder";
