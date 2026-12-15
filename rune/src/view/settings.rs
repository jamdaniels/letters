//! Anchored modal Settings popover: theme, font size, font family, custom font, and spellcheck.

use rune::tok::motion;
use rune::{Align, Color, El, Icon, Side, Transition, Tx, col, el, icon, row, text, text_input};
use rune_kit::headless::{Button, Segmented, SegmentedItem, Switch};

use crate::model::{DEFAULT_FONT_SIZE, FontPreset, MAX_FONT_SIZE, MIN_FONT_SIZE, ThemePref};
use crate::state::LettersState;
use crate::theme::{ICON_CLOSE, ICON_MINUS, ICON_PLUS, Palette};

use super::{KEYCAPS, mono_status_font, ui_font};

pub(super) fn settings_popover(s: &LettersState, p: Palette) -> El {
    let section_label = |label: &'static str| {
        text(label)
            .font(ui_font(11.5, 500.0))
            .color(p.text_secondary)
    };

    let theme_row = segmented_picker(
        "theme-segments",
        "theme",
        "Theme",
        &ThemePref::ALL.map(ThemePref::label),
        ThemePref::ALL.iter().position(|&t| t == s.settings.theme),
        p,
        |s, i, tx| s.set_theme(ThemePref::ALL[i], tx),
    );

    let size_pt = s.settings.font_size.round() as i32;
    let can_dec = s.settings.font_size > MIN_FONT_SIZE;
    let can_inc = s.settings.font_size < MAX_FONT_SIZE;
    let is_default_size = (s.settings.font_size - DEFAULT_FONT_SIZE).abs() < 0.01;

    let step_btn = |key: &'static str,
                    label: &'static str,
                    help: &'static str,
                    keycap: &'static str,
                    glyph: &'static Icon,
                    enabled: bool,
                    action: fn(&mut LettersState, &mut Tx)| {
        let mut visual = el()
            .key(key)
            .help(help)
            .help_keys([keycap])
            .size(26.0, 26.0)
            .radius(6.0)
            .center()
            .fill(p.segment_track)
            .child(icon(glyph, 13.0).color(if enabled {
                p.text
            } else {
                p.text_muted.alpha(0.4)
            }));
        if enabled {
            visual = visual.hover(p.button_hover).press(p.button_press);
        }
        Button::new(visual)
            .label(label)
            .disabled(!enabled)
            .on_press(action)
            .build()
    };

    let mut reset_visual = el()
        .key("font-size-value")
        .help(format!("Reset to {DEFAULT_FONT_SIZE} pt"))
        .help_keys([KEYCAPS.zoom_reset.as_str()])
        .h(26.0)
        .min_w(48.0)
        .px(6.0)
        .radius(6.0)
        .center()
        .child(
            text(format!("{size_pt} pt"))
                .font(mono_status_font(12.0))
                .color(p.text),
        );
    if !is_default_size {
        reset_visual = reset_visual.hover(p.button_hover).press(p.button_press);
    }

    let size_controls = row()
        .key("font-size-row")
        .w_full()
        .center_y()
        .justify_between()
        .child(section_label("Font size"))
        .child(
            row()
                .center_y()
                .gap(4.0)
                .child(step_btn(
                    "font-size-dec",
                    "Decrease font size",
                    "Smaller",
                    KEYCAPS.zoom_out.as_str(),
                    &ICON_MINUS,
                    can_dec,
                    LettersState::zoom_out,
                ))
                .child(
                    Button::new(reset_visual)
                        .label(format!("Reset font size to {DEFAULT_FONT_SIZE} pt"))
                        .disabled(is_default_size)
                        .on_press(LettersState::zoom_reset)
                        .build(),
                )
                .child(step_btn(
                    "font-size-inc",
                    "Increase font size",
                    "Bigger",
                    KEYCAPS.zoom_in.as_str(),
                    &ICON_PLUS,
                    can_inc,
                    LettersState::zoom_in,
                )),
        );

    let has_custom = !s.settings.custom_font.trim().is_empty();
    let font_row = segmented_picker(
        "font-preset-segments",
        "font-preset",
        "Font family",
        &FontPreset::ALL.map(FontPreset::label),
        FontPreset::ALL
            .iter()
            .position(|&f| f == s.settings.font_preset)
            .filter(|_| !has_custom),
        p,
        |s, i, tx| s.set_font_preset(FontPreset::ALL[i], tx),
    );

    let custom_input = text_input(&s.custom_font_edit, ui_font(12.5, 400.0))
        .key("custom-font-input")
        .single_line()
        .label("Custom font family")
        .grow(1.0)
        .min_w(0.0)
        .color(p.text)
        .caret(p.caret, p.selection)
        .placeholder("Any installed font name...", p.placeholder)
        .on_edit(|s: &mut LettersState| &mut s.custom_font_edit)
        .on_input_change(|s: &mut LettersState, tx: &mut Tx| s.on_custom_font_changed(tx))
        .on_submit(|s: &mut LettersState, tx: &mut Tx| {
            s.on_custom_font_changed(tx);
            s.close_settings(tx);
        });

    let mut custom_box = row()
        .key("custom-font-box")
        .w_full()
        .h(30.0)
        .px(9.0)
        .gap(4.0)
        .center_y()
        .radius(6.0)
        .fill(p.input_bg)
        .border(1.0, p.input_border)
        .child(custom_input);

    if has_custom {
        custom_box = custom_box.child(
            Button::new(
                el().key("custom-font-clear")
                    .help("Clear")
                    .size(18.0, 18.0)
                    .radius(4.0)
                    .center()
                    .hover(p.button_hover)
                    .press(p.button_press)
                    .child(icon(&ICON_CLOSE, 13.5).color(p.text_muted)),
            )
            .label("Clear custom font")
            .on_press(LettersState::clear_custom_font)
            .build(),
        );
    }

    let spell_on = s.settings.spellcheck;
    let spell_switch = Switch::new(
        spell_on,
        el().key("spellcheck-toggle")
            .size(36.0, 20.0)
            .radius(10.0)
            .fill(if spell_on { p.accent } else { p.segment_track })
            .motion(motion::SNAPPY)
            .child(
                el().key("spellcheck-knob")
                    .size(16.0, 16.0)
                    .radius(8.0)
                    .fill(Color::WHITE)
                    .absolute(if spell_on { 18.0 } else { 2.0 }, 2.0)
                    .motion(motion::SNAPPY)
                    .a11y_hidden(),
            ),
    )
    .label("Spellcheck")
    .on_toggle_tx(LettersState::toggle_spellcheck)
    .build();

    let spell_row = row()
        .key("spellcheck-row")
        .w_full()
        .center_y()
        .justify_between()
        .child(section_label("Spellcheck"))
        .child(spell_switch);

    col()
        .key("settings-popover")
        .role("dialog")
        .label("Settings")
        .w(268.0)
        .padding(14.0)
        .gap(12.0)
        .radius(10.0)
        .fill(p.surface)
        .border(1.0, p.border)
        .shadow(4.0, 16.0, p.shadow_lg)
        .shadow(1.0, 3.0, p.shadow_sm)
        .anchored("settings-trigger", Side::Top, Align::End, 8.0)
        .modal_tx(true, LettersState::close_settings)
        .focus_return("settings-trigger")
        .on_escape(|s: &mut LettersState, tx: &mut Tx| s.close_settings(tx))
        .transition(Transition::opacity())
        .motion(motion::SNAPPY)
        .child(
            col()
                .w_full()
                .gap(6.0)
                .child(section_label("Theme"))
                .child(theme_row),
        )
        .child(size_controls)
        .child(
            col()
                .w_full()
                .gap(6.0)
                .child(section_label("Font family"))
                .child(font_row),
        )
        .child(
            col()
                .w_full()
                .gap(6.0)
                .child(section_label("Custom font"))
                .child(custom_box),
        )
        .child(spell_row)
}

/// A settings picker drawn with the app palette: `rune_kit::headless::Segmented` supplies the
/// radio-group roles, one Tab stop and arrow-key navigation. Item keys are `{item_prefix}-{id}`.
fn segmented_picker(
    key: &'static str,
    item_prefix: &'static str,
    label: &'static str,
    labels: &[&'static str],
    selected: Option<usize>,
    p: Palette,
    on_select: impl Fn(&mut LettersState, usize, &mut Tx) + 'static,
) -> El {
    Segmented::new(key)
        .label(label)
        .selected_opt(selected)
        .items(
            labels
                .iter()
                .map(|&l| SegmentedItem::new(l.to_lowercase(), l)),
        )
        .container(
            row()
                .key(key)
                .w_full()
                .h(30.0)
                .padding(3.0)
                .gap(2.0)
                .radius(7.0)
                .fill(p.segment_track),
        )
        .render_item(move |st| {
            el().key(format!("{item_prefix}-{}", st.id))
                .grow(1.0)
                .h_full()
                .radius(5.0)
                .center()
                .fill(if st.selected {
                    p.segment_active
                } else {
                    Color::TRANSPARENT
                })
                .hover(if st.selected {
                    p.segment_active
                } else {
                    p.button_hover
                })
                .child(
                    text(st.label.to_owned())
                        .font(ui_font(12.0, if st.selected { 500.0 } else { 400.0 }))
                        .color(if st.selected {
                            p.text
                        } else {
                            p.text_secondary
                        })
                        .a11y_hidden(),
                )
        })
        .on_select_tx(move |s: &mut LettersState, i, _: &str, tx: &mut Tx| on_select(s, i, tx))
        .build()
}
