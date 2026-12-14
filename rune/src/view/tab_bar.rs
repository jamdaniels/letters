//! Top tab strip: memoized pills, inline tab rename, live drag reordering, and "+" button.

use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};

use rune::tok::motion;
use rune::{
    ChromeInsets, Color, Drag, DragAutoScroll, El, Key, KeyEvent, PointerPress, PopupItem,
    PopupMenu, ScrollFade, Side, Spring, Tx, edit_access_opt, el, icon, memo, row, text,
    text_input,
};

use crate::menus::REVEAL_TITLE;
use crate::state::{LettersState, TAB_GAP};
use crate::theme::{ICON_CLOSE, ICON_PLUS, Palette};

use super::{keys_close_tab, keys_new_tab, ui_font};

/// Spring for tabs and the "+" button when tabs are added, closed or moved.
const TAB_MOTION: Spring = Spring::new(0.18, 0.0);

fn tab_bar_version(s: &LettersState, dark: bool, left_pad: f32, right_pad: f32) -> u64 {
    let mut h = DefaultHasher::new();
    s.tab_bar_rev.hash(&mut h);
    s.active.hash(&mut h);
    dark.hash(&mut h);
    left_pad.to_bits().hash(&mut h);
    right_pad.to_bits().hash(&mut h);

    // Hash lightweight tab headers so direct field mutations (e.g. in tests) cannot produce
    // stale memo reuse under `MemoVerifyMode::STRICT`, while still skipping the full `El`
    // build on every editor keystroke.
    s.tabs.len().hash(&mut h);
    for tab in &s.tabs {
        tab.id.hash(&mut h);
        tab.dirty.hash(&mut h);
        tab.title.hash(&mut h);
        tab.file_path.hash(&mut h);
    }

    if let Some(r) = &s.renaming {
        true.hash(&mut h);
        r.tab_id.hash(&mut h);
        r.edit.text.hash(&mut h);
        r.edit.anchor.hash(&mut h);
        r.edit.focus.hash(&mut h);
        r.edit.focused.hash(&mut h);
        r.edit.preedit().hash(&mut h);
        s.caret_blinking_active().hash(&mut h);
    } else {
        false.hash(&mut h);
    }

    if let Some(d) = s.tab_drag.as_ref().filter(|d| d.active) {
        true.hash(&mut h);
        d.tab_id.hash(&mut h);
        d.from.hash(&mut h);
        d.to.hash(&mut h);
        d.widths
            .get(d.from)
            .copied()
            .unwrap_or(0.0)
            .to_bits()
            .hash(&mut h);
    } else {
        false.hash(&mut h);
    }

    h.finish()
}

pub(super) fn tab_bar(
    s: &LettersState,
    dark: bool,
    insets: ChromeInsets,
    titlebar_inset: f32,
    p: Palette,
) -> El {
    let leading = insets.leading.max(titlebar_inset);
    let left_pad = if leading > 0.0 { leading + 14.0 } else { 20.0 };
    let right_pad = if insets.trailing > 0.0 {
        (insets.trailing + 14.0).max(36.0)
    } else {
        36.0
    };
    let version = tab_bar_version(s, dark, left_pad, right_pad);

    memo("tab-bar", version, || {
        let mut strip = row()
            .key("tab-strip-inner")
            .center_y()
            .gap(TAB_GAP)
            .drawn_rect_into(&s.tab_strip_rect);

        for (idx, tab) in s.tabs.iter().enumerate() {
            let is_active = idx == s.active;
            let tab_id = tab.id;
            if let Some(rename) = s.renaming.as_ref().filter(|r| r.tab_id == tab_id) {
                let input = text_input(&rename.edit, ui_font(13.0, 500.0))
                    .key("tab-rename-input")
                    .single_line()
                    .select_all_on_focus(true)
                    .caret_blink(s.caret_blinking_active())
                    .min_w(72.0)
                    .max_w(180.0)
                    .color(p.text)
                    .caret(p.caret, p.selection)
                    .on_edit_opt(edit_access_opt(|s: &mut LettersState| {
                        s.renaming.as_mut().map(|r| &mut r.edit)
                    }))
                    .on_input_change(|s: &mut LettersState, _: &mut Tx| s.on_rename_changed())
                    .on_submit(|s: &mut LettersState, tx: &mut Tx| s.commit_rename(tx))
                    .on_input_key(|s: &mut LettersState, ev: &KeyEvent, tx: &mut Tx| {
                        if ev.key == Key::Escape {
                            s.cancel_rename(tx);
                            return true;
                        }
                        false
                    })
                    .on_focus_change(|s: &mut LettersState, focused: bool, tx: &mut Tx| {
                        if !focused {
                            s.commit_rename(tx);
                        }
                    });

                let pill = row()
                    .key(format!("tab-{tab_id}"))
                    .shrink_by(0.0)
                    .h(28.0)
                    .px(10.0)
                    .center_y()
                    .radius(7.0)
                    .fill(p.tab_active)
                    .border(1.0, p.accent.alpha(0.65))
                    .child(input);
                strip = strip.child(pill);
                continue;
            }

            let is_dragging_this = s
                .tab_drag
                .as_ref()
                .is_some_and(|d| d.active && d.tab_id == tab_id);

            let mut tab_el = row()
                .key(format!("tab-{tab_id}"))
                .role("tab")
                .label(tab.title.clone())
                .checked(is_active)
                .shrink_by(0.0)
                .h(28.0)
                .pl(11.0)
                .center_y()
                .radius(7.0)
                .clip_rounded(7.0)
                .fill(if is_active || is_dragging_this {
                    p.tab_active
                } else {
                    Color::TRANSPARENT
                })
                .hover(if is_active || is_dragging_this {
                    p.tab_active
                } else {
                    p.tab_hover
                })
                .press(p.tab_press)
                .motion(TAB_MOTION)
                .on_drag(move |s: &mut LettersState, d: &mut Drag, tx: &mut Tx| {
                    s.handle_tab_drag(tab_id, d, tx);
                })
                .on_press(move |s: &mut LettersState, tx: &mut Tx| {
                    if s.swallow_tab_click_id == Some(tab_id) {
                        s.swallow_tab_click_id = None;
                        return;
                    }
                    s.select_tab_by_id(tab_id, tx);
                })
                .on_double_press(move |s: &mut LettersState, tx: &mut Tx| {
                    s.start_rename(tab_id, tx)
                })
                .on_middle_press(move |s: &mut LettersState, tx: &mut Tx| {
                    s.close_tab_by_id(tab_id, tx)
                })
                .on_secondary_press(
                    move |s: &mut LettersState, press: PointerPress, tx: &mut Tx| {
                        let Some(tab) = s.tab_by_id(tab_id) else {
                            return;
                        };
                        let tab_dirty = tab.dirty;
                        let has_path = tab.file_path.is_some();
                        let can_close_others = s.tabs.len() > 1;
                        let mut menu = PopupMenu::new()
                            .item(PopupItem::new("rename", "Rename"))
                            .item(PopupItem::new("save", "Save").enabled(tab_dirty || !has_path));
                        if has_path {
                            menu = menu.item(PopupItem::new("reveal", REVEAL_TITLE));
                        }
                        menu = menu
                            .separator()
                            .item(PopupItem::new("close", "Close Tab"))
                            .item(
                                PopupItem::new("close-others", "Close Other Tabs")
                                    .enabled(can_close_others),
                            );
                        tx.popup_menu(
                            menu,
                            press,
                            move |s: &mut LettersState, picked, tx: &mut Tx| match picked {
                                Some("rename") => s.start_rename(tab_id, tx),
                                Some("save") => s.save_tab_by_id(tab_id, tx),
                                Some("reveal") => s.reveal_tab_by_id(tab_id, tx),
                                Some("close") => s.close_tab_by_id(tab_id, tx),
                                Some("close-others") => s.close_other_tabs_by_id(tab_id, tx),
                                _ => {}
                            },
                        );
                    },
                );

            if is_dragging_this {
                tab_el = tab_el
                    .live_offset(&s.tab_drag_offset)
                    .paint_order(10)
                    .shadow(2.0, 8.0, p.shadow_sm);
            } else {
                let shift_x = s.tab_drag.as_ref().map_or(0.0, |d| d.visual_shift(idx));
                tab_el = tab_el.offset(shift_x, 0.0).offset_motion(motion::SNAPPY);
            }

            let mut title_group = row().center_y().gap(6.0).pr(6.0);
            if let Some(path) = &tab.file_path {
                title_group = title_group
                    .help(path.display().to_string())
                    .help_side(Side::Bottom);
            }
            if tab.dirty {
                title_group = title_group.child(
                    el().key(format!("tab-dirty-{tab_id}"))
                        .size(5.5, 5.5)
                        .radius(3.0)
                        .fill(p.dirty_dot)
                        .a11y_hidden(),
                );
            }

            // An invisible copy at the active weight sizes the slot, so the tab keeps
            // the same width when its title switches between regular and medium.
            let title_slot = el()
                .child(
                    text(tab.title.clone())
                        .key(format!("tab-title-ghost-{tab_id}"))
                        .font(ui_font(13.0, 500.0))
                        .max_w(180.0)
                        .truncate()
                        .opacity(0.0)
                        .a11y_hidden(),
                )
                .child(
                    text(tab.title.clone())
                        .key(format!("tab-title-{tab_id}"))
                        .font(ui_font(13.0, if is_active { 500.0 } else { 400.0 }))
                        .color(if is_active { p.text } else { p.text_secondary })
                        .pin(Some(0.0), Some(0.0), Some(0.0), Some(0.0))
                        .truncate()
                        .a11y_hidden(),
                );
            title_group = title_group.child(title_slot);
            tab_el = tab_el.child(title_group);

            let close_btn = el()
                .key(format!("tab-close-{tab_id}"))
                .role("button")
                .label(format!("Close {}", tab.title))
                .help("Close Tab")
                .help_keys(keys_close_tab())
                .help_side(Side::Bottom)
                .w(26.0)
                .h_full()
                .center()
                .hover(p.tab_close_hover)
                .press(p.tab_close_press)
                .on_press(move |s: &mut LettersState, tx: &mut Tx| s.close_tab_by_id(tab_id, tx))
                .child(icon(&ICON_CLOSE, 15.0).color(if is_active {
                    p.text_secondary
                } else {
                    p.text_muted.alpha(0.75)
                }));

            tab_el = tab_el.child(close_btn);
            strip = strip.child(tab_el);
        }

        let scroll_strip = row()
            .key("tab-strip-scroll")
            .shrink()
            .min_w(0.0)
            .h(44.0)
            .center_y()
            .window_drag()
            .scroll_x()
            .scroll_x_wheel(true)
            .scroll_fade(ScrollFade::strength(16.0).linear().full_at(0.1))
            .scroll_margin(16.0)
            .scroll_drag_auto_scroll(DragAutoScroll::new(40.0, 420.0).on_pointer_drag(true))
            .child(strip);

        let add_btn = el()
            .key("tab-add")
            .role("button")
            .label("New tab")
            .help("New Tab")
            .help_keys(keys_new_tab())
            .help_side(Side::Bottom)
            .size(28.0, 28.0)
            .shrink_by(0.0)
            .motion(TAB_MOTION)
            .ml(4.0)
            .radius(7.0)
            .center()
            .hover(p.button_hover)
            .press(p.button_press)
            .on_press(|s: &mut LettersState, tx: &mut Tx| s.new_tab(tx))
            .child(icon(&ICON_PLUS, 13.5).color(p.text_secondary));

        let drag_spacer = el()
            .key("tab-bar-drag-spacer")
            .grow(1.0)
            .min_w(0.0)
            .h_full()
            .window_drag()
            .a11y_hidden();

        row()
            .key("tab-bar")
            .role("tablist")
            .w_full()
            .h(44.0)
            .pl(left_pad)
            .pr(right_pad)
            .center_y()
            .window_drag()
            .child(scroll_strip)
            .child(add_btn)
            .child(drag_spacer)
    })
}
