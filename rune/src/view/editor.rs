//! Main plain-text editor canvas with windowed Find highlights and idle caret blink control.

use rune::{
    El, Family, KeyEvent, ScrollSpec, Spring, TextHighlight, TextStyle, Transition, Tx, col,
    edit_access_opt, text_input,
};
use rune_kit::{ScrollBar, ScrollBarStyle};

use crate::model::SPELLCHECK_MAX_BYTES;
use crate::state::LettersState;
use crate::theme::Palette;

const MAX_FIND_HIGHLIGHTS: usize = 200;

pub(super) fn editor_pane(s: &LettersState, p: Palette) -> El {
    let tab = s.active_tab();
    let tab_id = tab.id;
    let editor_key = format!("editor-{tab_id}");

    let size = s.settings.font_size;
    let line_height = (size * 1.6).round();
    let editor_style = TextStyle::new(size, 400.0)
        .family(Family::Sans)
        .lh(line_height);

    let mut field = text_input(&tab.edit, editor_style)
        .key(editor_key)
        .label("Note editor")
        .w_full()
        .min_h(360.0)
        .motion(Spring::NONE)
        .transition(Transition::none())
        .return_inserts_newline(true)
        .reveal_caret_on_focus(true)
        .caret_blink(s.caret_blinking_active())
        .spellcheck(s.settings.spellcheck && tab.edit.text.len() <= SPELLCHECK_MAX_BYTES)
        .color(p.text)
        .caret(p.caret, p.selection)
        .placeholder("Start writing...", p.placeholder)
        .on_edit_opt(edit_access_opt(move |s: &mut LettersState| {
            s.tab_by_id_mut(tab_id).map(|t| &mut t.edit)
        }))
        .on_input_change(|s: &mut LettersState, tx: &mut Tx| s.on_editor_changed(tx))
        .on_focus_change(|s: &mut LettersState, focused: bool, tx: &mut Tx| {
            s.on_editor_focus_change(focused, tx)
        })
        .on_input_key(|s: &mut LettersState, _ev: &KeyEvent, tx: &mut Tx| {
            s.poke_caret_blink(tx);
            false
        });

    if s.find.open && !s.find.matches.is_empty() {
        let total = s.find.matches.len();
        let active_match = s.find.active;
        let center = active_match.unwrap_or(0).min(total.saturating_sub(1));
        let half = MAX_FIND_HIGHLIGHTS / 2;
        let win_start = center
            .saturating_sub(half)
            .min(total.saturating_sub(MAX_FIND_HIGHLIGHTS));
        let win_end = (win_start + MAX_FIND_HIGHLIGHTS).min(total);
        let highlights: Vec<TextHighlight> = s.find.matches[win_start..win_end]
            .iter()
            .enumerate()
            .map(|(offset, &(start, end))| {
                let i = win_start + offset;
                if Some(i) == active_match {
                    TextHighlight::new(start..end, p.find_active)
                        .ring(p.find_active_ring, 1.0)
                        .radius(3.0)
                        .pad(1.0)
                        .vpad(0.5)
                        .key("find-active")
                } else {
                    TextHighlight::new(start..end, p.find_match)
                        .radius(3.0)
                        .pad(1.0)
                        .vpad(0.5)
                }
            })
            .collect();
        field = field.text_highlights(highlights);
    }

    let canvas = col()
        .key(format!("editor-canvas-{tab_id}"))
        .w_full()
        .px(18.0)
        .pt(12.0)
        .pb(28.0)
        .motion(Spring::NONE)
        .transition(Transition::none())
        .on_background_press(|s: &mut LettersState, tx: &mut Tx| {
            s.focus_active_editor(tx);
        })
        .child(field);

    let scroll_style = ScrollBarStyle::native(p.scrollbar_rest, p.scrollbar_hover).inside();

    col()
        .key("editor-scroll")
        .w_full()
        .grow(1.0)
        .min_h(0.0)
        .scroll(ScrollSpec {
            stick_bottom: false,
        })
        .child(canvas)
        .scroll_bar_styled(scroll_style)
}
