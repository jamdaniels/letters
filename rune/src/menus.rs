//! Native OS menu bar items (File and Edit menus) wired to Letters actions and shortcuts.

use rune::{MenuItem, Shortcut, Tx};

use crate::state::LettersState;

pub(crate) fn shortcut(spec: &str) -> Shortcut {
    spec.parse().expect("valid menu shortcut")
}

pub fn native_menu_items() -> Vec<MenuItem<LettersState>> {
    let mut items = vec![
        // --- File menu ---
        MenuItem::new("New Tab", |s: &mut LettersState, tx: &mut Tx| s.new_tab(tx))
            .id("file-new-tab")
            .menu("File")
            .menu_access_key('f')
            .access_key('n')
            .key_equivalent(shortcut("mod+t")),
        MenuItem::new("Open…", |s: &mut LettersState, tx: &mut Tx| {
            s.open_file_dialog(tx)
        })
        .id("file-open")
        .menu("File")
        .access_key('o')
        .key_equivalent(shortcut("mod+o")),
        MenuItem::separator().menu("File"),
        MenuItem::new("Save", |s: &mut LettersState, tx: &mut Tx| {
            s.save_active(tx)
        })
        .id("file-save")
        .menu("File")
        .access_key('s')
        .key_equivalent(shortcut("mod+s")),
        MenuItem::new("Save As…", |s: &mut LettersState, tx: &mut Tx| {
            s.save_active_as(tx)
        })
        .id("file-save-as")
        .menu("File")
        .access_key('a')
        .key_equivalent(shortcut("mod+shift+s")),
        MenuItem::separator().menu("File"),
        MenuItem::new("Close Tab", |s: &mut LettersState, tx: &mut Tx| {
            s.close_active_tab(tx)
        })
        .id("file-close-tab")
        .menu("File")
        .access_key('c')
        .key_equivalent(shortcut("mod+w")),
    ];

    // On macOS, `App::standard_menus()` provides the standard Undo/Redo/Cut/Copy/Paste/Select All
    // items in the Edit menu; on Windows/Linux we explicitly populate them so the native Edit menu
    // has full parity.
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

    // Find… in Edit menu across all platforms.
    items.push(MenuItem::separator().menu("Edit"));
    items.push(
        MenuItem::new("Find…", |s: &mut LettersState, tx: &mut Tx| {
            s.toggle_find(tx)
        })
        .id("edit-find")
        .menu("Edit")
        .access_key('f')
        .key_equivalent(shortcut("mod+f")),
    );

    items
}
