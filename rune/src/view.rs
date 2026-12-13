//! Pure-Rust Rune view tree for Letters: tab strip, inline find bar, editor canvas,
//! bottom monospace status bar, and anchored settings popover.

use rune::tok::motion;
use rune::{
    Align, Anim, Color, Cx, Drag, DragAutoScroll, El, Family, HelpLook, InputMode, Key, KeyEvent,
    PointerPress, PopupItem, PopupMenu, ScrollFade, ScrollSpec, Shadow, Side, Spring,
    TextHighlight, TextStyle, Transition, Tx, col, edit_access, edit_access_opt, el, icon, row,
    text, text_input,
};
use rune_kit::headless::{Segmented, SegmentedItem};
use rune_kit::{ScrollBar, ScrollBarStyle};

use crate::menus::shortcut;
use crate::model::{
    DEFAULT_FONT_SIZE, FontPreset, MAX_FONT_SIZE, MIN_FONT_SIZE, ThemePref,
    format_edited_indicator, format_word_count, next_local_midnight_unix_ms,
};
use crate::state::{LettersState, TAB_GAP};
use crate::theme::{
    ICON_CHEVRON_DOWN, ICON_CHEVRON_UP, ICON_CLOSE, ICON_MINUS, ICON_PLUS, ICON_SEARCH,
    ICON_SETTINGS, Palette,
};

/// Spring for tabs and the "+" button when tabs are added, closed or moved.
const TAB_MOTION: Spring = Spring::new(0.18, 0.0);

/// One combined keycap for a shortcut's tooltip, as its menu item shows it (`⌘T` / `Ctrl+T`).
fn keys(spec: &str) -> [String; 1] {
    let sep = if cfg!(target_os = "macos") { " " } else { "+" };
    [shortcut(spec).menu_keycaps().join(sep)]
}

fn ui_font(size: f32, weight: f32) -> TextStyle {
    TextStyle::new(size, weight)
        .family(Family::Named("Inter"))
        .lh((size * 1.35).round())
}

fn mono_status_font(size: f32) -> TextStyle {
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
        .child(tab_bar(s, insets, titlebar_inset, p));

    if s.drop_hover {
        root = root.border(2.0, p.accent.alpha(0.75));
    }

    if s.find.open {
        root = root.child(find_bar(s, p));
    }

    root = root.child(editor_pane(s, p)).child(status_bar(s, cx, p));

    if s.settings_open {
        root = root.child(settings_scrim()).child(settings_popover(s, p));
    }

    root
}

fn tab_bar(s: &LettersState, insets: rune::ChromeInsets, titlebar_inset: f32, p: Palette) -> El {
    let mut strip = row().key("tab-strip-inner").center_y().gap(TAB_GAP);

    for (idx, tab) in s.tabs.iter().enumerate() {
        let is_active = idx == s.active;
        let tab_id = tab.id;
        let is_renaming = s.renaming.as_ref().is_some_and(|r| r.tab_id == tab_id);

        if is_renaming {
            let rename = s.renaming.as_ref().unwrap();
            let input = text_input(&rename.edit, ui_font(13.0, 500.0))
                .key("tab-rename-input")
                .single_line()
                .select_all_on_focus(true)
                .min_w(72.0)
                .max_w(180.0)
                .color(p.text)
                .caret(p.caret, p.selection)
                .on_edit_opt(edit_access_opt(|s: &mut LettersState| {
                    s.renaming.as_mut().map(|r| &mut r.edit)
                }))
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
        let shift_x = s.tab_drag.as_ref().map_or(0.0, |d| d.visual_shift(idx));

        let tab_path = tab.file_path.clone();
        let tab_dirty = tab.dirty;
        let can_close_others = s.tabs.len() > 1;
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
            .offset(shift_x, 0.0)
            .offset_motion(if is_dragging_this {
                Anim::INSTANT
            } else {
                motion::SNAPPY.into()
            })
            .on_drag(move |s: &mut LettersState, d: &mut Drag, tx: &mut Tx| {
                s.handle_tab_drag(tab_id, d, tx);
            })
            .on_press(move |s: &mut LettersState, tx: &mut Tx| {
                if s.swallow_tab_click_id == Some(tab_id) {
                    s.swallow_tab_click_id = None;
                    return;
                }
                s.select_tab(idx, tx);
            })
            .on_double_press(move |s: &mut LettersState, tx: &mut Tx| s.start_rename(tab_id, tx))
            .on_middle_press(move |s: &mut LettersState, tx: &mut Tx| s.close_tab(idx, tx))
            .on_secondary_press(
                move |_s: &mut LettersState, press: PointerPress, tx: &mut Tx| {
                    let mut menu = PopupMenu::new()
                        .item(PopupItem::new("rename", "Rename"))
                        .item(
                            PopupItem::new("save", "Save").enabled(tab_dirty || tab_path.is_none()),
                        );
                    if tab_path.is_some() {
                        menu = menu.item(PopupItem::new("reveal", "Reveal in Finder"));
                    }
                    menu = menu
                        .separator()
                        .item(PopupItem::new("close", "Close Tab"))
                        .item(
                            PopupItem::new("close-others", "Close Other Tabs")
                                .enabled(can_close_others),
                        );
                    let reveal_path = tab_path.clone();
                    tx.popup_menu(
                        menu,
                        press,
                        move |s: &mut LettersState, picked, tx: &mut Tx| match picked {
                            Some("rename") => s.start_rename(tab_id, tx),
                            Some("save") => {
                                s.select_tab(idx, tx);
                                s.save_active(tx);
                            }
                            Some("reveal") => {
                                if let Some(path) = &reveal_path
                                    && let Err(err) = tx.reveal_path(path)
                                {
                                    s.set_notice(format!("Reveal failed: {err}"), true, tx);
                                }
                            }
                            Some("close") => s.close_tab(idx, tx),
                            Some("close-others") => s.close_other_tabs(idx, tx),
                            _ => {}
                        },
                    );
                },
            );

        if is_dragging_this {
            tab_el = tab_el.paint_order(10).shadow(2.0, 8.0, p.shadow_sm);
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

        title_group = title_group.child(
            text(tab.title.clone())
                .key(format!("tab-title-{tab_id}"))
                .font(ui_font(13.0, if is_active { 500.0 } else { 400.0 }))
                .color(if is_active { p.text } else { p.text_secondary })
                .max_w(180.0)
                .truncate()
                .a11y_hidden(),
        );
        tab_el = tab_el.child(title_group);

        let close_btn = el()
            .key(format!("tab-close-{tab_id}"))
            .role("button")
            .label(format!("Close {}", tab.title))
            .help("Close Tab")
            .help_keys(keys("mod+w"))
            .help_side(Side::Bottom)
            .w(26.0)
            .h_full()
            .center()
            .hover(p.tab_close_hover)
            .press(p.tab_close_press)
            .on_press(move |s: &mut LettersState, tx: &mut Tx| s.close_tab(idx, tx))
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
        .help_keys(keys("mod+t"))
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

    let leading = insets.leading.max(titlebar_inset);
    let left_pad = if leading > 0.0 { leading + 14.0 } else { 20.0 };
    let right_pad = if insets.trailing > 0.0 {
        (insets.trailing + 14.0).max(36.0)
    } else {
        36.0
    };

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
}

fn find_bar(s: &LettersState, p: Palette) -> El {
    let status = s.find.status_label();
    let has_matches = !s.find.matches.is_empty();
    let is_zero = !s.find.query.text.is_empty() && s.find.matches.is_empty();

    let query_input = text_input(&s.find.query, ui_font(13.0, 400.0))
        .key("find-input")
        .single_line()
        .input_mode(InputMode::Search)
        .label("Find in note")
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
        .help_keys(keys("mod+shift+g"))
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
        .help_keys(keys("mod+g"))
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
        .help_keys(keys("escape"))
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

fn editor_pane(s: &LettersState, p: Palette) -> El {
    let active_idx = s.active.min(s.tabs.len() - 1);
    let tab = &s.tabs[active_idx];
    let editor_key = format!("editor-{}", tab.id);

    let size = s.settings.font_size;
    let line_height = (size * 1.6).round();
    let editor_style = TextStyle::new(size, 400.0)
        .family(Family::Sans)
        .lh(line_height);

    let mut field = text_input(&tab.edit, editor_style)
        .key(editor_key.clone())
        .label("Note editor")
        .w_full()
        .min_h(360.0)
        .motion(Spring::NONE)
        .transition(Transition::none())
        .return_inserts_newline(true)
        .reveal_caret_on_focus(true)
        .spellcheck(s.settings.spellcheck)
        .color(p.text)
        .caret(p.caret, p.selection)
        .placeholder("Start writing...", p.placeholder)
        .on_edit(edit_access(move |s: &mut LettersState| {
            let idx = active_idx.min(s.tabs.len() - 1);
            &mut s.tabs[idx].edit
        }))
        .on_input_change(|s: &mut LettersState, tx: &mut Tx| s.on_editor_changed(tx));

    if s.find.open && !s.find.matches.is_empty() {
        let active_match = s.find.active;
        let highlights: Vec<TextHighlight> = s
            .find
            .matches
            .iter()
            .enumerate()
            .map(|(i, &(start, end))| {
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
        .key(format!("editor-canvas-{}", tab.id))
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

fn status_bar(s: &LettersState, cx: &mut Cx<LettersState>, p: Palette) -> El {
    let tab = s.active_tab();
    let words_str = format_word_count(&tab.edit.text);

    let mut meta = row().key("status-meta").center_y().child(
        text(words_str)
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

    let mut left = row().key("status-left").center_y().gap(12.0).child(meta);

    if let Some((msg, is_error, _)) = &s.notice {
        left = left.child(
            text(msg.clone())
                .key("status-notice")
                .font(ui_font(11.5, 400.0))
                .color(if *is_error {
                    p.danger_text
                } else {
                    p.text_secondary
                }),
        );
    }

    let cog_btn = el()
        .key("settings-trigger")
        .role("button")
        .label("Settings")
        .help("Settings")
        .expanded(s.settings_open)
        .focusable(true)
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
        .on_press(|s: &mut LettersState| s.toggle_settings())
        .child(icon(&ICON_SETTINGS, 15.0).color(if s.settings_open {
            p.text
        } else {
            p.text_muted
        }));

    row()
        .key("status-bar")
        .w_full()
        .h(30.0)
        .pl(14.0)
        .pr(6.0)
        .pb(4.0)
        .center_y()
        .justify_between()
        .child(left)
        .child(cog_btn)
}

fn settings_scrim() -> El {
    el().key("settings-scrim")
        .anchored_backdrop("settings-trigger")
        .w_full()
        .h_full()
        .on_background_press(|s: &mut LettersState, tx: &mut Tx| s.close_settings(tx))
        .a11y_hidden()
}

fn settings_popover(s: &LettersState, p: Palette) -> El {
    let section_label = |label: &'static str| {
        text(label)
            .font(ui_font(11.5, 500.0))
            .color(p.text_secondary)
    };

    // --- Theme selector (Auto / Dark / Light) ---
    let theme_row = segmented_picker(
        "theme-segments",
        "theme",
        "Theme",
        &ThemePref::ALL.map(ThemePref::label),
        ThemePref::ALL.iter().position(|&t| t == s.settings.theme),
        p,
        |s, i, tx| s.set_theme(ThemePref::ALL[i], tx),
    );

    // --- Font size stepper (12–28 pt) ---
    let size_pt = s.settings.font_size.round() as i32;
    let can_dec = s.settings.font_size > MIN_FONT_SIZE;
    let can_inc = s.settings.font_size < MAX_FONT_SIZE;
    let is_default_size = (s.settings.font_size - DEFAULT_FONT_SIZE).abs() < 0.01;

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
                .child(
                    el().key("font-size-dec")
                        .role("button")
                        .label("Decrease font size")
                        .help("Smaller")
                        .help_keys(keys("mod+-"))
                        .focusable(true)
                        .size(26.0, 26.0)
                        .radius(6.0)
                        .center()
                        .fill(p.segment_track)
                        .hover(if can_dec {
                            p.button_hover
                        } else {
                            Color::TRANSPARENT
                        })
                        .on_press(|s: &mut LettersState, tx: &mut Tx| s.zoom_out(tx))
                        .child(icon(&ICON_MINUS, 13.0).color(if can_dec {
                            p.text
                        } else {
                            p.text_muted.alpha(0.4)
                        })),
                )
                .child(
                    el().key("font-size-value")
                        .role("button")
                        .label(format!("Reset font size to {DEFAULT_FONT_SIZE} pt"))
                        .help(format!("Reset to {DEFAULT_FONT_SIZE} pt"))
                        .help_keys(keys("mod+0"))
                        .focusable(true)
                        .h(26.0)
                        .min_w(48.0)
                        .px(6.0)
                        .radius(6.0)
                        .center()
                        .hover(if is_default_size {
                            Color::TRANSPARENT
                        } else {
                            p.button_hover
                        })
                        .on_press(|s: &mut LettersState, tx: &mut Tx| s.zoom_reset(tx))
                        .child(
                            text(format!("{size_pt} pt"))
                                .font(mono_status_font(12.0))
                                .color(p.text),
                        ),
                )
                .child(
                    el().key("font-size-inc")
                        .role("button")
                        .label("Increase font size")
                        .help("Bigger")
                        .help_keys(keys("mod+="))
                        .focusable(true)
                        .size(26.0, 26.0)
                        .radius(6.0)
                        .center()
                        .fill(p.segment_track)
                        .hover(if can_inc {
                            p.button_hover
                        } else {
                            Color::TRANSPARENT
                        })
                        .on_press(|s: &mut LettersState, tx: &mut Tx| s.zoom_in(tx))
                        .child(icon(&ICON_PLUS, 13.0).color(if can_inc {
                            p.text
                        } else {
                            p.text_muted.alpha(0.4)
                        })),
                ),
        );

    // --- Font family presets (Sans / Mono / Serif) ---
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

    // --- Custom font family text input ---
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
            el().key("custom-font-clear")
                .role("button")
                .label("Clear custom font")
                .help("Clear")
                .focusable(true)
                .size(18.0, 18.0)
                .radius(4.0)
                .center()
                .hover(p.button_hover)
                .on_press(|s: &mut LettersState, tx: &mut Tx| s.clear_custom_font(tx))
                .child(icon(&ICON_CLOSE, 13.5).color(p.text_muted)),
        );
    }

    let spell_on = s.settings.spellcheck;
    let spell_row = row()
        .key("spellcheck-row")
        .w_full()
        .center_y()
        .justify_between()
        .child(section_label("Spellcheck"))
        .child(
            el().key("spellcheck-toggle")
                .role("switch")
                .label("Spellcheck")
                .checked(spell_on)
                .focusable(true)
                .size(36.0, 20.0)
                .radius(10.0)
                .fill(if spell_on { p.accent } else { p.segment_track })
                .motion(motion::SNAPPY)
                .on_press(|s: &mut LettersState, tx: &mut Tx| s.toggle_spellcheck(tx))
                .child(
                    el().key("spellcheck-knob")
                        .size(16.0, 16.0)
                        .radius(8.0)
                        .fill(Color::WHITE)
                        .absolute(if spell_on { 18.0 } else { 2.0 }, 2.0)
                        .motion(motion::SNAPPY)
                        .a11y_hidden(),
                ),
        );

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
