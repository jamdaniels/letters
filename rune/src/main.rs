//! Letters — minimal, fast, native GPU plain-text editor built with Rune.

#![forbid(unsafe_code)]
// Release builds on Windows are GUI apps: no console window opens with them.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod menus;
mod model;
mod session;
mod state;
mod theme;
mod view;

use rune::{
    App, AppSpec, Chrome, ColorScheme, CpuFirst, GpuMemoryPolicy, PrewarmEffects, WindowPlacement,
};

use crate::model::{Tab, ThemePref, system_time_to_unix_secs};
use crate::session::SessionLoad;
use crate::state::LettersState;

const WINDOW_SIZE: (f32, f32) = (900.0, 640.0);
const WINDOW_MIN_SIZE: (f32, f32) = (520.0, 380.0);

fn seed_demo_tabs(s: &mut LettersState) {
    let now_secs = system_time_to_unix_secs(rune::time::system_now());
    let body = "Here's to the crazy ones. The misfits. The rebels. The troublemakers. The round pegs in the square holes. The ones who see things differently.\n\n\
They're not fond of rules. And they have no respect for the status quo. You can quote them, disagree with them, glorify or vilify them. About the only thing you can't do is ignore them.\n\n\
Because they change things. They push the human race forward. And while some may see them as the crazy ones, we see genius.\n\n\
Because the people who are crazy enough to think they can change the world, are the ones who do.";

    s.tabs = vec![
        Tab::from_content(
            1,
            "Think different".into(),
            body.into(),
            None,
            false,
            Some(now_secs - 12 * 60),
        ),
        Tab::from_content(
            2,
            "AI prompts".into(),
            "Draft prompt ideas for daily writing workflows.".into(),
            None,
            false,
            Some(now_secs - 86_400),
        ),
        Tab::from_content(
            3,
            "Thoughts.md".into(),
            "Unsaved draft edits on a disk-backed file.".into(),
            Some("/tmp/Thoughts.md".into()),
            true,
            Some(now_secs - 4 * 86_400),
        ),
    ];
    s.active = 0;
    s.next_tab_id = 4;
}

fn scene_demo_dark(s: &mut LettersState) {
    seed_demo_tabs(s);
    s.settings.theme = ThemePref::Dark;
}

fn scene_demo_light(s: &mut LettersState) {
    seed_demo_tabs(s);
    s.settings.theme = ThemePref::Light;
}

fn scene_find_and_settings(s: &mut LettersState) {
    seed_demo_tabs(s);
    s.settings.theme = ThemePref::Dark;
    s.find.open = true;
    s.find.query.replace_text("crazy");
    s.recompute_find(Some(0));
    s.settings_open = true;
}

fn scene_empty(s: &mut LettersState) {
    s.tabs = vec![Tab::new_untitled(1)];
    s.active = 0;
    s.next_tab_id = 2;
    s.settings.theme = ThemePref::Dark;
}

fn app_spec() -> AppSpec<LettersState> {
    AppSpec::<LettersState> {
        min_size: Some(WINDOW_MIN_SIZE),
        families: (model::DEFAULT_SANS_FAMILY, "ui-monospace"),
        scenes: &[
            ("default", scene_demo_dark),
            ("light", scene_demo_light),
            ("find-settings", scene_find_and_settings),
            ("empty", scene_empty),
        ],
        setup: Some(|s, waker| s.set_find_waker(waker)),
        poll: Some(|s, now, tx| s.poll(now, tx)),
        ..AppSpec::new(
            "Letters",
            WINDOW_SIZE,
            LettersState::default_ephemeral,
            view::view,
        )
    }
}

/// With `LETTERS_LAUNCH_MARKS` set, prints Rune's launch marks to stderr once the first frame is
/// up, in microseconds since the process started (`launch-mark <name> <µs>`).
fn print_launch_marks((main_at, age): (rune::time::Instant, std::time::Duration)) {
    for (name, at) in rune::marks::marks() {
        let since_start = age + at.saturating_duration_since(main_at);
        eprintln!("launch-mark {name} {}", since_start.as_micros());
    }
}

fn main() {
    let launch_marks = rune::env::var("LETTERS_LAUNCH_MARKS")
        .is_some()
        .then(|| (rune::time::now(), rune::process_age().unwrap_or_default()));
    rune::marks::mark("main.entered");
    rune::set_app_id("app.letters.rune");
    // Windows: title bar, taskbar and Alt+Tab icon from the exe's icon resource (build.rs).
    #[cfg(windows)]
    rune::set_app_icon_resource(1);

    // Read the session once, before the event loop starts: it seeds both the window placement
    // and the initial state. Headless runs (`--snap`, `--tree`) never touch the real session.
    // A damaged session that couldn't be copied aside is never autosaved over.
    let (session_path, loaded) = if rune::is_headless() {
        (None, SessionLoad::default())
    } else {
        let path = session::default_session_path();
        let loaded = path
            .as_deref()
            .map(session::load_session)
            .unwrap_or_default();
        (path.filter(|_| !loaded.read_only), loaded)
    };
    let saved_placement = loaded
        .data
        .as_ref()
        .and_then(|d| d.window_placement)
        .map(WindowPlacement::from);

    let mut base = App::new(app_spec())
        .color_scheme(ColorScheme::System)
        .cpu_first(CpuFirst::Only)
        .gpu_memory_policy(GpuMemoryPolicy::MemoryUsage)
        .prewarm_effects(PrewarmEffects::NONE)
        .chrome(Chrome {
            full_size_content: true,
            traffic_lights: Some((16.0, 15.0)),
            drag_regions: true,
        })
        .standard_menus()
        .on_key_capture(|s, ev, tx| s.handle_key_capture(ev, tx))
        .on_open_files(|s, files, tx| s.open_paths(files, tx))
        .on_placement(|s, placement, tx| {
            s.record_placement(placement, tx);
            false
        })
        .on_close(|s, _| s.flush_session_now())
        .on_quit(|s, _| s.flush_session_now());
    if let Some(placement) = saved_placement {
        base = base.window_placement(placement);
    }
    // After the first frame: report session problems and check restored tabs' files.
    let ready = base.handle();
    base = base.on_ready(move |_| {
        ready.update(|s, tx| s.on_launched(tx));
        if let Some(launch) = launch_marks {
            print_launch_marks(launch);
        }
    });

    let app = menus::native_menu_items()
        .into_iter()
        .fold(base, App::menu_item);

    let handle = app.handle();
    app.init(move || LettersState::new(Some(handle), session_path, loaded))
        .run();
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::state::AutosaveState;
    use rune::memo::MemoVerifyMode;
    use rune::{Env, Key, KeyEvent, Mods, Runtime};

    fn strict_runtime(state: LettersState, size: (f32, f32)) -> Runtime<LettersState> {
        let mut rt = Runtime::new(state, view::view, size, Env::new(true, 2.0)).strict_keys(true);
        rt.verify_memos(MemoVerifyMode::STRICT);
        rt
    }

    #[test]
    fn headless_tabs_find_and_settings_interactions() {
        let mut state = LettersState::default_ephemeral();
        seed_demo_tabs(&mut state);
        let mut rt = strict_runtime(state, WINDOW_SIZE);
        rt.frame(0.0);

        // Switching tabs via click.
        let (x, y) = rt.find("tab-2").expect("second tab");
        rt.pointer_down(x, y);
        rt.pointer_up(x, y);
        rt.frame(0.0);
        assert_eq!(rt.state.active, 1);

        // Opening Settings popover via cog button.
        assert!(!rt.state.settings_open);
        let (sx, sy) = rt.find("settings-trigger").expect("settings trigger");
        rt.pointer_down(sx, sy);
        rt.pointer_up(sx, sy);
        rt.frame(0.0);
        assert!(rt.state.settings_open);
        assert!(rt.find("settings-popover").is_some());

        // Increasing font size updates settings.
        let (ix, iy) = rt.find("font-size-inc").expect("font size +");
        rt.pointer_down(ix, iy);
        rt.pointer_up(ix, iy);
        rt.frame(0.0);
        assert_eq!(rt.state.settings.font_size, 16.0);

        // Switching theme to Light inside popover.
        let (lx, ly) = rt.find("theme-light").expect("theme light");
        rt.pointer_down(lx, ly);
        rt.pointer_up(lx, ly);
        rt.frame(0.0);
        assert_eq!(rt.state.settings.theme, ThemePref::Light);

        // Clicking outside popover closes it via the scrim.
        let (ax, ay) = rt.find("tab-add").expect("add tab");
        rt.pointer_down(ax, ay);
        rt.pointer_up(ax, ay);
        rt.frame(0.0);
        assert!(!rt.state.settings_open);

        // Adding a new tab via + button.
        let count_before = rt.state.tabs.len();
        let (ax, ay) = rt.find("tab-add").expect("add tab");
        rt.pointer_down(ax, ay);
        rt.pointer_up(ax, ay);
        rt.frame(0.0);
        assert_eq!(rt.state.tabs.len(), count_before + 1);
        assert_eq!(rt.state.active_tab().title, "Untitled");

        // Inline rename via start_rename / commit_rename and cancel_rename.
        let new_tab_id = rt.state.active_tab().id;
        rt.update(|s, tx| s.start_rename(new_tab_id, tx));
        rt.frame(0.0);
        assert!(rt.find("tab-rename-input").is_some());
        rt.update(|s, tx| {
            s.renaming
                .as_mut()
                .unwrap()
                .edit
                .replace_text("Daily Scratch");
            s.commit_rename(tx);
        });
        rt.frame(0.0);
        assert_eq!(rt.state.active_tab().title, "Daily Scratch");
        assert!(rt.state.renaming.is_none());

        // Closing the unsaved Thoughts.md asks first; a headless run can't ask, so it stays.
        let thoughts = rt.state.tabs.iter().position(|t| t.dirty).unwrap();
        rt.update(|s, tx| s.close_tab(thoughts, tx));
        rt.frame(0.0);
        assert!(rt.state.tabs.iter().any(|t| t.title == "Thoughts.md"));

        // With its edits discarded, closing all tabs leaves one fresh Untitled tab.
        rt.update(|s, _| s.tabs[thoughts].dirty = false);
        let total = rt.state.tabs.len();
        for _ in 0..total {
            rt.update(|s, tx| s.close_active_tab(tx));
            rt.frame(0.0);
        }
        assert_eq!(rt.state.tabs.len(), 1);
        assert_eq!(rt.state.active_tab().title, "Untitled");
        assert!(rt.state.active_tab().edit.text.is_empty());

        // Find state stepping selects match range inside active editor.
        rt.update(|s, tx| {
            s.active_tab_mut()
                .edit
                .replace_text("Alpha beta ALPHA gamma");
            s.open_find(tx);
            s.find.query.replace_text("alpha");
            s.on_find_query_changed(tx);
        });
        rt.frame(0.0);
        assert_eq!(rt.state.find.matches.len(), 2);
        assert_eq!(rt.state.active_tab().edit.anchor, 0);
        assert_eq!(rt.state.active_tab().edit.focus, 5);

        rt.update(|s, tx| s.step_find(true, tx));
        rt.frame(0.0);
        assert_eq!(rt.state.active_tab().edit.anchor, 11);
        assert_eq!(rt.state.active_tab().edit.focus, 16);

        // Escape closes the topmost `on_escape` surface first: the settings popover (with the
        // find field focused), then the find bar (with the editor focused).
        rt.update(|s, _| s.settings_open = true);
        rt.frame(0.0);
        let escape = || KeyEvent {
            key: Key::Escape,
            mods: Mods::NONE,
        };
        rt.key(escape());
        rt.frame(0.0);
        assert!(!rt.state.settings_open);
        assert!(rt.state.find.open);
        rt.key(escape());
        rt.frame(0.0);
        assert!(!rt.state.find.open);
    }

    #[test]
    fn tab_bar_clears_macos_traffic_lights() {
        let mut state = LettersState::default_ephemeral();
        seed_demo_tabs(&mut state);
        let chrome = Chrome {
            full_size_content: true,
            traffic_lights: Some((16.0, 15.0)),
            drag_regions: true,
        };
        let inset = chrome.titlebar_inset();
        assert!(
            inset >= 70.0,
            "expected macOS traffic-light inset, got {inset}"
        );

        let mut rt = strict_runtime(state, WINDOW_SIZE);
        rt.frame(0.0);
        let (x_no_inset, _) = rt.find("tab-1").expect("first tab without inset");

        rt.set_titlebar_inset(inset);
        rt.frame(0.016);
        rt.rest();
        rt.frame(2.0);
        let (x_with_inset, _) = rt.find("tab-1").expect("first tab with inset");

        // Left padding shifts from 20.0 pt to inset + 14.0 pt, keeping the tab clear of traffic lights.
        let expected_shift = (inset + 14.0) - 20.0;
        assert!(
            (x_with_inset - x_no_inset - expected_shift).abs() < 0.5,
            "expected shift {expected_shift}, got {}",
            x_with_inset - x_no_inset
        );
        assert!(x_with_inset > inset + 14.0);
    }

    #[test]
    fn status_bar_shows_edited_time_and_full_date_tooltip_on_hover() {
        let state = LettersState::default_ephemeral();
        let mut rt = strict_runtime(state, WINDOW_SIZE);
        // Fix wall clock to 2026-12-13T14:01:00Z for deterministic behavior.
        let fixed_secs: u64 = 1_797_170_460;
        let wall_now = rune::time::UNIX_EPOCH + std::time::Duration::from_secs(fixed_secs);
        rt.set_wall_time(wall_now);
        rt.frame(0.0);

        // Fresh untouched tab has word count, no last-edited indicator yet.
        assert!(rt.find("status-words").is_some());
        assert!(rt.find("status-edited").is_none());

        // Writing in the tab sets last_edited and reveals the status-bar time indicator.
        rt.update(|s, tx| {
            s.active_tab_mut().edit.replace_text("Hello Letters");
            s.on_editor_changed(tx);
        });
        rt.frame(0.1);
        assert_eq!(rt.state.active_tab().last_edited, Some(fixed_secs as i64));
        let (ex, ey) = rt.find("status-edited").expect("status edited indicator");

        // Hovering over the time indicator opens the full date + time tooltip.
        rt.pointer_move(ex, ey);
        rt.frame(0.1);
        rt.frame(0.5);
        let (tip_text, _) = rt
            .help_tooltip()
            .expect("hovering edited time should show full date tooltip");
        let expected_full =
            crate::model::format_edited_full(rune::time::LocalTime::at((fixed_secs as i64) * 1000));
        assert_eq!(tip_text, expected_full);
    }

    #[test]
    fn add_button_hugs_last_tab_when_unfilled_and_pins_with_right_drag_margin_on_overflow() {
        let mut state = LettersState::default_ephemeral();
        seed_demo_tabs(&mut state);
        let mut rt = strict_runtime(state, (900.0, 640.0));
        rt.frame(0.0);

        let rect_of = |rt: &Runtime<LettersState>, key: &str| -> [f32; 4] {
            rt.elements()
                .iter()
                .find(|e| e.key.as_deref() == Some(key))
                .map(|e| e.rect)
                .unwrap_or_else(|| panic!("missing element {key}"))
        };

        // Few tabs on wide window: '+' sits right beside the last tab (4pt gap).
        let last_tab = rect_of(&rt, "tab-3");
        let add_few = rect_of(&rt, "tab-add");
        assert!(
            ((add_few[0] - (last_tab[0] + last_tab[2])) - 4.0).abs() < 1.0,
            "expected '+' right after last tab, got last={last_tab:?}, add={add_few:?}"
        );
        assert!(add_few[0] + add_few[2] < 600.0);

        // Add many tabs so they overflow the window width.
        for _ in 0..12 {
            rt.update(|s, tx| s.new_tab(tx));
        }
        rt.frame(0.0);
        rt.rest();
        rt.frame(1.0);

        let add_overflow = rect_of(&rt, "tab-add");
        let scroll_box = rect_of(&rt, "tab-strip-scroll");
        let add_right = add_overflow[0] + add_overflow[2];
        // '+' stays pinned cleanly inside the window with 36pt right-side drag margin.
        assert!(
            (add_right - (900.0 - 36.0)).abs() < 1.0,
            "expected '+' right edge at 864.0, got {add_overflow:?}"
        );
        assert!(
            scroll_box[0] + scroll_box[2] <= add_overflow[0] + 0.5,
            "scroll strip must not overlap '+' button: scroll={scroll_box:?}, add={add_overflow:?}"
        );

        // Resizing the window narrower keeps '+' pinned with the same 36pt right drag margin.
        rt.set_viewport((560.0, 640.0), 2.0);
        rt.frame(1.0);
        let add_narrow = rect_of(&rt, "tab-add");
        let add_narrow_right = add_narrow[0] + add_narrow[2];
        assert!(
            (add_narrow_right - (560.0 - 36.0)).abs() < 1.0,
            "expected '+' right edge at 524.0 after resize, got {add_narrow:?}"
        );
    }

    #[test]
    fn dragging_tabs_reorders_them_while_click_and_close_keep_working() {
        let mut state = LettersState::default_ephemeral();
        seed_demo_tabs(&mut state);
        let mut rt = strict_runtime(state, WINDOW_SIZE);
        rt.frame(0.0);

        let ids = |rt: &Runtime<LettersState>| -> Vec<u64> {
            rt.state.tabs.iter().map(|t| t.id).collect()
        };
        assert_eq!(ids(&rt), vec![1, 2, 3]);

        // Drag tab-1 right past tab-2 and tab-3 -> order becomes [2, 3, 1].
        let (x1, y1) = rt.find("tab-1").expect("tab-1");
        let (x3, _) = rt.find("tab-3").expect("tab-3");
        rt.pointer_down(x1, y1);
        rt.frame(0.016);
        rt.pointer_move(x1 + 10.0, y1);
        rt.frame(0.032);
        rt.pointer_move(x3 + 40.0, y1);
        rt.frame(0.048);
        assert!(
            rt.state
                .tab_drag
                .as_ref()
                .is_some_and(|d| d.active && d.to == 2)
        );
        rt.pointer_up(x3 + 40.0, y1);
        rt.frame(0.064);

        assert_eq!(ids(&rt), vec![2, 3, 1]);
        assert_eq!(rt.state.active_tab().id, 1);

        // Drag tab-1 back left to the front -> order becomes [1, 2, 3].
        rt.rest();
        rt.frame(1.0);
        let (x1_now, y1_now) = rt.find("tab-1").expect("tab-1 after move");
        let (x2_now, _) = rt.find("tab-2").expect("tab-2 after move");
        rt.pointer_down(x1_now, y1_now);
        rt.frame(1.016);
        rt.pointer_move(x2_now - 20.0, y1_now);
        rt.frame(1.032);
        rt.pointer_up(x2_now - 20.0, y1_now);
        rt.frame(1.048);
        assert_eq!(ids(&rt), vec![1, 2, 3]);
        assert_eq!(rt.state.active_tab().id, 1);

        // Clicking tab-2 without dragging still selects it.
        rt.rest();
        rt.frame(2.0);
        let (cx, cy) = rt.find("tab-2").expect("tab-2 click");
        rt.pointer_down(cx, cy);
        rt.pointer_up(cx, cy);
        rt.frame(2.016);
        assert_eq!(rt.state.active_tab().id, 2);

        // Clicking tab-2's close button closes it without starting a drag.
        let (close_x, close_y) = rt.find("tab-close-2").expect("tab-close-2");
        rt.pointer_down(close_x, close_y);
        rt.pointer_up(close_x, close_y);
        rt.frame(2.032);
        assert_eq!(ids(&rt), vec![1, 3]);
    }

    #[test]
    fn debounced_autosave_writes_the_session_file() {
        let dir = session::tests::temp_dir("autosave");
        let path = dir.join("session.json");
        // `App::headless_runtime` runs `AppSpec::poll`, which drives the debounce.
        let mut rt = App::new(app_spec())
            .strict_keys(true)
            .with_state(LettersState::new(
                None,
                Some(path.clone()),
                SessionLoad::default(),
            ))
            .headless_runtime(WINDOW_SIZE, Env::new(true, 2.0));
        rt.verify_memos(MemoVerifyMode::STRICT);
        rt.frame(0.0);

        rt.update(|s, tx| {
            s.active_tab_mut().edit.replace_text("kept across launches");
            s.on_editor_changed(tx);
        });
        rt.frame(0.1);
        assert!(!path.exists(), "autosave waits for the debounce");
        rt.frame(1.0);

        let saved = session::load_session_from(&path).expect("session written");
        assert_eq!(saved.tabs[0].content, "kept across launches");
        assert_eq!(rt.state.autosave, AutosaveState::Clean);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn switching_tabs_swaps_editor_content_immediately_without_fade() {
        let mut state = LettersState::default_ephemeral();
        seed_demo_tabs(&mut state);
        let mut rt = strict_runtime(state, WINDOW_SIZE);
        rt.frame(0.0);

        let (x2, y2) = rt.find("tab-2").expect("tab-2");
        rt.pointer_down(x2, y2);
        rt.pointer_up(x2, y2);
        rt.frame(0.016);

        // New editor is immediately at full opacity on the very first frame; old editor is not fading on screen.
        let (_, new_opacity) = rt.presented("editor-2").expect("editor-2 presented");
        assert!(
            (new_opacity - 1.0).abs() < 1e-4,
            "expected immediate full opacity on tab switch, got {new_opacity}"
        );
        let old_opacity = rt.presented("editor-1").map(|(_, op)| op).unwrap_or(0.0);
        assert!(
            old_opacity <= 1e-4,
            "expected previous tab editor to disappear immediately, got opacity {old_opacity}"
        );
    }

    #[test]
    fn idle_caret_blink_pauses_after_inactivity_and_restarts_on_input() {
        let mut rt = App::new(app_spec())
            .strict_keys(true)
            .with_state(LettersState::default_ephemeral())
            .headless_runtime(WINDOW_SIZE, Env::new(true, 2.0));
        rt.verify_memos(MemoVerifyMode::STRICT);
        rt.frame(0.0);

        // Editing wakes caret blinking.
        rt.update(|s, tx| {
            s.active_tab_mut().edit.replace_text("hello");
            s.on_editor_changed(tx);
        });
        rt.frame(0.1);
        assert!(rt.state.caret_blinking_active());

        // Still blinking before the 6s idle cutoff (`frame` takes delta seconds).
        rt.frame(3.0);
        assert!(rt.state.caret_blinking_active());

        // Pauses to steady caret after brief inactivity so CpuFirst::Only hits 0% idle CPU.
        rt.frame(3.5);
        assert!(!rt.state.caret_blinking_active());

        // New input immediately restarts blinking.
        rt.update(|s, tx| s.poke_caret_blink(tx));
        rt.frame(0.1);
        assert!(rt.state.caret_blinking_active());

        // And settles back to steady once idle again.
        rt.frame(6.5);
        assert!(!rt.state.caret_blinking_active());
    }

    #[test]
    fn async_find_via_latest_debounces_and_applies_matches() {
        let mut state = LettersState::default_ephemeral();
        state
            .active_tab_mut()
            .edit
            .replace_text("Alpha beta ALPHA gamma alpha");
        let mut rt = App::new(app_spec())
            .strict_keys(true)
            .with_state(state)
            .headless_runtime(WINDOW_SIZE, Env::new(true, 2.0));
        rt.verify_memos(MemoVerifyMode::STRICT);
        rt.frame(0.0);

        rt.update(|s, tx| {
            s.open_find(tx);
            s.find.query.replace_text("alpha");
            s.on_find_query_changed(tx);
        });

        // Wait for the 40ms debounce + worker thread to land, then poll via frame().
        for step in 1..=20 {
            std::thread::sleep(std::time::Duration::from_millis(15));
            rt.frame(step as f64 * 0.02);
            if rt.state.find.matches.len() == 3 {
                break;
            }
        }
        assert_eq!(rt.state.find.matches.len(), 3);
        assert_eq!(rt.state.active_tab().edit.anchor, 0);
        assert_eq!(rt.state.active_tab().edit.focus, 5);
    }

    #[test]
    fn handle_key_capture_ignores_plain_typing_and_handles_mod_digits() {
        let mut state = LettersState::default_ephemeral();
        seed_demo_tabs(&mut state);
        let mut rt = strict_runtime(state, WINDOW_SIZE);
        rt.frame(0.0);

        let plain = KeyEvent {
            key: Key::Text("a".into()),
            mods: Mods::NONE,
        };
        let mut handled_plain = true;
        rt.update(|s, tx| handled_plain = s.handle_key_capture(&plain, tx));
        assert!(!handled_plain);

        let mod_two = KeyEvent {
            key: Key::Command('2'),
            mods: Mods {
                cmd: cfg!(target_os = "macos"),
                ctrl: !cfg!(target_os = "macos"),
                ..Mods::NONE
            },
        };
        let mut handled_mod = false;
        rt.update(|s, tx| handled_mod = s.handle_key_capture(&mod_two, tx));
        rt.frame(0.016);
        assert!(handled_mod);
        assert_eq!(rt.state.active, 1);
    }

    #[test]
    fn status_error_notice_uses_alert_role_and_highlights_window_cleanly() {
        let mut state = LettersState::default_ephemeral();
        state.active_tab_mut().edit.replace_text("foo ".repeat(400));
        let mut rt = strict_runtime(state, WINDOW_SIZE);
        rt.frame(0.0);

        rt.update(|s, tx| {
            s.set_notice("Disk full", true, tx);
            s.open_find(tx);
            s.find.query.replace_text("foo");
            s.on_find_query_changed(tx);
        });
        rt.frame(0.1);
        assert_eq!(rt.state.find.matches.len(), 400);
        let a11y = rt.accessibility_json().to_string();
        assert!(
            a11y.contains("Disk full") && (a11y.contains("Alert") || a11y.contains("alert")),
            "expected error notice to expose Alert role in accessibility tree, got: {a11y}"
        );
    }

    #[test]
    fn copy_button_copies_complete_note_content_and_shows_transient_feedback() {
        let mut state = LettersState::default_ephemeral();
        seed_demo_tabs(&mut state);
        let mut rt = App::new(app_spec())
            .strict_keys(true)
            .with_state(state)
            .headless_runtime(WINDOW_SIZE, Env::new(true, 2.0));
        rt.verify_memos(MemoVerifyMode::STRICT);
        rt.frame(0.0);

        // Copy button sits immediately to the left of the settings trigger.
        let (cx, cy) = rt.find("copy-content").expect("copy button");
        let (sx, sy) = rt.find("settings-trigger").expect("settings trigger");
        assert!(cx < sx && (cy - sy).abs() < 1.0);

        // Clicking copy requests a clipboard write with the active tab's complete text.
        let expected = rt.state.active_tab().edit.text.clone();
        rt.pointer_down(cx, cy);
        rt.pointer_up(cx, cy);
        rt.frame(0.0);
        let write = rt.take_copy_request().expect("clipboard write requested");
        assert_eq!(write.content().text(), expected);
        assert!(rt.complete_copy(write.id().expect("callback id"), Ok(())));
        rt.frame(0.05);
        assert_eq!(
            rt.state.copy_feedback.map(|(id, _)| id),
            Some(rt.state.active_tab().id)
        );
        assert!(rt.state.notice.is_none());

        // Feedback expires cleanly after the brief confirmation window.
        rt.frame(2.0);
        assert!(rt.state.copy_feedback.is_none());

        // Mod+Shift+C shortcut triggers the same full-content copy.
        let copy_all = KeyEvent {
            key: Key::Command('c'),
            mods: Mods {
                cmd: cfg!(target_os = "macos"),
                ctrl: !cfg!(target_os = "macos"),
                shift: true,
                ..Mods::NONE
            },
        };
        let mut handled_copy = false;
        rt.update(|s, tx| handled_copy = s.handle_key_capture(&copy_all, tx));
        assert!(handled_copy);
        let write = rt
            .take_copy_request()
            .expect("shortcut clipboard write requested");
        assert_eq!(write.content().text(), expected);
        assert!(rt.complete_copy(write.id().unwrap(), Ok(())));
        rt.frame(0.05);
        assert!(rt.state.copy_feedback.is_some());
        rt.frame(2.0);
        assert!(rt.state.copy_feedback.is_none());

        // Editing clears active feedback immediately.
        rt.pointer_down(cx, cy);
        rt.pointer_up(cx, cy);
        rt.frame(0.0);
        let write = rt.take_copy_request().expect("second copy");
        assert!(rt.complete_copy(write.id().unwrap(), Ok(())));
        rt.frame(0.05);
        assert!(rt.state.copy_feedback.is_some());
        rt.update(|s, tx| {
            s.active_tab_mut().edit.replace_text("Updated note");
            s.on_editor_changed(tx);
        });
        rt.frame(0.05);
        assert!(rt.state.copy_feedback.is_none());

        // Clipboard write failures surface an error notice.
        rt.pointer_down(cx, cy);
        rt.pointer_up(cx, cy);
        rt.frame(0.0);
        let write = rt.take_copy_request().expect("failing copy");
        assert!(rt.complete_copy(
            write.id().unwrap(),
            Err(rune::CopyError::Failed("unavailable".into())),
        ));
        rt.frame(0.05);
        assert!(
            rt.state
                .notice
                .as_ref()
                .is_some_and(|(msg, is_err, _)| *is_err && msg.contains("Copy failed"))
        );

        // Empty note disables copy and does not overwrite the clipboard.
        rt.update(|s, tx| s.new_tab(tx));
        rt.frame(0.05);
        assert!(rt.state.active_tab().edit.text.is_empty());
        let (cx, cy) = rt.find("copy-content").expect("disabled copy button");
        rt.pointer_down(cx, cy);
        rt.pointer_up(cx, cy);
        rt.frame(0.0);
        assert!(rt.take_copy_request().is_none());
    }
}
