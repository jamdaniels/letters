//! Bottom monospace status bar: word count, last-edited timestamp, notices, copy and settings buttons.

use rune::tok::motion;
use rune::{Color, Cx, El, LiveRegion, Tx, el, icon, row, text};
use rune_kit::headless::Button;

use crate::model::{format_edited_indicator, format_word_count, next_local_midnight_unix_ms};
use crate::state::LettersState;
use crate::theme::{ICON_CHECK, ICON_COPY, ICON_SETTINGS, Palette};

use super::{KEYCAPS, mono_status_font, ui_font};

pub(super) fn status_bar(s: &LettersState, cx: &mut Cx<LettersState>, p: Palette) -> El {
    let tab = s.active_tab();
    let words = s
        .word_count
        .get_or_compute((tab.id, tab.rev), || format_word_count(&tab.edit.text));

    let mut meta = row().key("status-meta").center_y().child(
        text(words.as_str())
            .key("status-words")
            .font(mono_status_font(12.0))
            .color(p.text_muted),
    );

    if let Some(edited_secs) = tab.last_edited {
        // Subscribe to OS timezone/clock changes and schedule a zero-polling rollover wake at
        // local midnight so "14:32" -> "Yesterday, 14:32" -> "Sat, 14:32" -> "6 Dec 2026" updates live.
        let _ = cx.clock_generation();
        let now_ms = cx.unix_ms();
        cx.wake_at_unix(next_local_midnight_unix_ms(now_ms));

        let (short_time, full_tooltip) = format_edited_indicator(edited_secs, now_ms);
        meta = meta
            .child(
                text("·")
                    .font(mono_status_font(12.0))
                    .color(p.text_muted.alpha(0.65))
                    .pl(7.0)
                    .pr(2.0)
                    .a11y_hidden(),
            )
            .child(
                el().key("status-edited")
                    .label(full_tooltip.clone())
                    .px(5.0)
                    .py(2.0)
                    .radius(4.0)
                    .hover(p.button_hover)
                    .motion(motion::SNAPPY)
                    .help(full_tooltip)
                    .help_above()
                    .child(
                        text(short_time)
                            .key("status-edited-text")
                            .font(mono_status_font(12.0))
                            .color(p.text_muted)
                            .a11y_hidden(),
                    ),
            );
    }

    let mut left = row()
        .key("status-left")
        .shrink()
        .min_w(0.0)
        .center_y()
        .gap(12.0)
        .child(meta);

    if let Some((msg, is_error, _)) = &s.notice {
        left = left.child(
            text(msg.clone())
                .key("status-notice")
                .truncate()
                .role(if *is_error { "alert" } else { "status" })
                .live_region(if *is_error {
                    LiveRegion::Assertive
                } else {
                    LiveRegion::Polite
                })
                .font(ui_font(11.5, 400.0))
                .color(if *is_error {
                    p.danger_text
                } else {
                    p.text_secondary
                }),
        );
    }

    let has_content = !tab.edit.text.is_empty();
    let copied = s.copy_feedback.is_some_and(|(id, _)| id == tab.id);

    let mut copy_visual = el()
        .key("copy-content")
        .help(if copied { "Copied" } else { "Copy all" })
        .keeps_text_selection()
        .size(26.0, 26.0)
        .radius(6.0)
        .center()
        .child(
            icon(
                if copied { &ICON_CHECK } else { &ICON_COPY },
                if copied { 15.0 } else { 14.5 },
            )
            .color(if copied {
                p.text
            } else if has_content {
                p.text_muted
            } else {
                p.text_muted.alpha(0.4)
            }),
        );

    if !copied {
        copy_visual = copy_visual.help_keys([KEYCAPS.copy_all.as_str()]);
    }
    if has_content {
        copy_visual = copy_visual.hover(p.button_hover).press(p.button_press);
    }

    let copy_btn = Button::new(copy_visual)
        .label(if copied { "Copied" } else { "Copy all" })
        .disabled(!has_content)
        .on_press(|s: &mut LettersState, tx: &mut Tx| s.copy_active_content(tx))
        .build();

    let cog_btn = Button::new(
        el().key("settings-trigger")
            .help("Settings")
            .help_keys([KEYCAPS.settings.as_str()])
            .size(26.0, 26.0)
            .radius(6.0)
            .center()
            .fill(if s.settings_open {
                p.button_hover
            } else {
                Color::TRANSPARENT
            })
            .hover(p.button_hover)
            .press(p.button_press)
            .child(icon(&ICON_SETTINGS, 15.0).color(if s.settings_open {
                p.text
            } else {
                p.text_muted
            })),
    )
    .label("Settings")
    .expanded(s.settings_open)
    .on_press(|s: &mut LettersState| s.toggle_settings())
    .build();

    let actions = row()
        .key("status-actions")
        .center_y()
        .gap(2.0)
        .child(copy_btn)
        .child(cog_btn);

    row()
        .key("status-bar")
        .w_full()
        .h(30.0)
        .pl(14.0)
        .pr(6.0)
        .pb(4.0)
        .gap(8.0)
        .center_y()
        .justify_between()
        .child(left)
        .child(actions)
}
