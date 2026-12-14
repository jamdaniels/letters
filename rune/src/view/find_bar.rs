//! Inline case-insensitive Find bar shown between the tab strip and editor.

use rune::{Color, El, InputMode, Key, KeyEvent, Side, Tx, col, el, icon, row, text, text_input};

use crate::state::LettersState;
use crate::theme::{ICON_CHEVRON_DOWN, ICON_CHEVRON_UP, ICON_CLOSE, ICON_SEARCH, Palette};

use super::{keys_escape, keys_find_next, keys_find_prev, mono_status_font, ui_font};

pub(super) fn find_bar(s: &LettersState, p: Palette) -> El {
    let status = s.find.status_label();
    let has_matches = !s.find.matches.is_empty();
    let is_zero = !s.find.query.text.is_empty() && s.find.matches.is_empty();

    let query_input = text_input(&s.find.query, ui_font(13.0, 400.0))
        .key("find-input")
        .single_line()
        .input_mode(InputMode::Search)
        .label("Find in note")
        .caret_blink(s.caret_blinking_active())
        .grow(1.0)
        .min_w(120.0)
        .color(p.text)
        .caret(p.caret, p.selection)
        .placeholder("Find...", p.placeholder)
        .on_edit(|s: &mut LettersState| &mut s.find.query)
        .on_input_change(|s: &mut LettersState, tx: &mut Tx| s.on_find_query_changed(tx))
        .on_input_key(|s: &mut LettersState, ev: &KeyEvent, tx: &mut Tx| {
            if ev.key == Key::Enter && !ev.mods.cmd && !ev.mods.ctrl && !ev.mods.alt {
                s.step_find(!ev.mods.shift, tx);
                return true;
            }
            false
        });

    let search_box = row()
        .key("find-box")
        .h(28.0)
        .grow(1.0)
        .max_w(320.0)
        .px(9.0)
        .gap(7.0)
        .center_y()
        .radius(6.0)
        .fill(p.input_bg)
        .border(1.0, p.input_border)
        .child(icon(&ICON_SEARCH, 14.0).color(p.text_muted))
        .child(query_input);

    let prev_btn = el()
        .key("find-prev")
        .role("button")
        .label("Previous match")
        .help("Previous Match")
        .help_keys(keys_find_prev())
        .help_side(Side::Bottom)
        .keeps_text_selection()
        .size(26.0, 26.0)
        .radius(5.0)
        .center()
        .hover(if has_matches {
            p.button_hover
        } else {
            Color::TRANSPARENT
        })
        .press(p.button_press)
        .on_press(|s: &mut LettersState, tx: &mut Tx| s.step_find(false, tx))
        .child(icon(&ICON_CHEVRON_UP, 14.5).color(if has_matches {
            p.text_secondary
        } else {
            p.text_muted.alpha(0.45)
        }));

    let next_btn = el()
        .key("find-next")
        .role("button")
        .label("Next match")
        .help("Next Match")
        .help_keys(keys_find_next())
        .help_side(Side::Bottom)
        .keeps_text_selection()
        .size(26.0, 26.0)
        .radius(5.0)
        .center()
        .hover(if has_matches {
            p.button_hover
        } else {
            Color::TRANSPARENT
        })
        .press(p.button_press)
        .on_press(|s: &mut LettersState, tx: &mut Tx| s.step_find(true, tx))
        .child(icon(&ICON_CHEVRON_DOWN, 14.5).color(if has_matches {
            p.text_secondary
        } else {
            p.text_muted.alpha(0.45)
        }));

    let close_btn = el()
        .key("find-close")
        .role("button")
        .label("Close find bar")
        .help("Close")
        .help_keys(keys_escape())
        .help_side(Side::Bottom)
        .size(26.0, 26.0)
        .radius(5.0)
        .center()
        .hover(p.button_hover)
        .press(p.button_press)
        .on_press(|s: &mut LettersState, tx: &mut Tx| s.close_find(tx))
        .child(icon(&ICON_CLOSE, 15.0).color(p.text_secondary));

    // Search field and match count on the left; the buttons pinned to the right edge.
    let mut query = row()
        .key("find-query")
        .grow(1.0)
        .min_w(0.0)
        .gap(8.0)
        .center_y()
        .child(search_box);

    if !status.is_empty() {
        query = query.child(
            text(status)
                .key("find-count")
                .font(mono_status_font(11.5))
                .color(if is_zero {
                    p.danger_text
                } else {
                    p.text_secondary
                })
                .px(4.0),
        );
    }

    col()
        .key("find-bar")
        .role("search")
        .w_full()
        .on_escape(|s: &mut LettersState, tx: &mut Tx| s.close_find(tx))
        .child(
            row()
                .key("find-bar-row")
                .w_full()
                .h(38.0)
                .px(14.0)
                .gap(8.0)
                .center_y()
                .fill(p.surface_subtle)
                .child(query)
                .child(prev_btn)
                .child(next_btn)
                .child(close_btn),
        )
        .child(el().w_full().h(1.0).fill(p.hairline).a11y_hidden())
}
