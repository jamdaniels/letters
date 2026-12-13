//! Letters — minimal, fast, native GPU plain-text editor built with Rune.

#![forbid(unsafe_code)]

mod menus;
mod model;
mod session;
mod state;
mod theme;
mod view;

use rune::{
    App, AppSpec, Chrome, ColorScheme, CpuFirst, GpuMemoryPolicy, PrewarmEffects, WindowOptions,
    WindowPlacement,
};

use crate::model::{Tab, ThemePref};
use crate::state::LettersState;

const WINDOW_SIZE: (f32, f32) = (900.0, 640.0);
const WINDOW_MIN_SIZE: (f32, f32) = (520.0, 380.0);

fn seed_demo_tabs(s: &mut LettersState) {
    let body = "Here's to the crazy ones. The misfits. The rebels. The troublemakers. The round pegs in the square holes. The ones who see things differently.\n\n\
They're not fond of rules. And they have no respect for the status quo. You can quote them, disagree with them, glorify or vilify them. About the only thing you can't do is ignore them.\n\n\
Because they change things. They push the human race forward. And while some may see them as the crazy ones, we see genius.\n\n\
Because the people who are crazy enough to think they can change the world, are the ones who do.";

    s.tabs = vec![
        Tab::from_content(1, "Think different".into(), body.into(), None, false),
        Tab::from_content(
            2,
            "AI prompts".into(),
            "Draft prompt ideas for daily writing workflows.".into(),
            None,
            false,
        ),
        Tab::from_content(
            3,
            "Thoughts.md".into(),
            "Unsaved draft edits on a disk-backed file.".into(),
            Some("/tmp/Thoughts.md".into()),
            true,
        ),
    ];
    s.active = 0;
    s.next_tab_id = 4;
    s.persist_enabled = false;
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
    let text = s.active_tab().edit.text.clone();
    s.find.recompute(&text, Some(0));
    s.settings_open = true;
}

fn scene_empty(s: &mut LettersState) {
    s.tabs = vec![Tab::new_untitled(1)];
    s.active = 0;
    s.next_tab_id = 2;
    s.settings.theme = ThemePref::Dark;
    s.persist_enabled = false;
}

fn main() {
    rune::set_app_id("dev.letters.rune");

    let spec = AppSpec::<LettersState> {
        min_size: Some(WINDOW_MIN_SIZE),
        scenes: &[
            ("default", scene_demo_dark),
            ("light", scene_demo_light),
            ("find-settings", scene_find_and_settings),
            ("empty", scene_empty),
        ],
        poll: Some(|s, now, tx| s.poll(now, tx)),
        ..AppSpec::new("Letters", WINDOW_SIZE, LettersState::default_ephemeral, view::view)
    };

    let saved_placement: Option<WindowPlacement> = if rune::is_headless() {
        None
    } else {
        session::default_session_path()
            .as_deref()
            .and_then(session::load_session_from)
            .and_then(|d| d.window_placement)
            .map(WindowPlacement::from)
    };

    let mut base = App::new(spec)
        .color_scheme(ColorScheme::System)
        .cpu_first(CpuFirst::Only)
        .gpu_memory_policy(GpuMemoryPolicy::MemoryUsage)
        .prewarm_effects(PrewarmEffects::NONE)
        .chrome(Chrome {
            full_size_content: true,
            traffic_lights: Some((16.0, 15.0)),
            drag_regions: true,
        })
        .window_options(WindowOptions::default().min_size(WINDOW_MIN_SIZE))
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

    let app = menus::native_menu_items()
        .into_iter()
        .fold(base, App::menu_item);

    let handle = app.handle();
    app.init(move || LettersState::from_os_session(Some(handle)))
        .run();
}

#[cfg(test)]
mod tests {
    use super::*;
    use rune::{Env, Key, KeyEvent, Mods, Runtime};

    #[test]
    fn headless_tabs_find_and_settings_interactions() {
        let mut state = LettersState::default_ephemeral();
        seed_demo_tabs(&mut state);
        let mut rt = Runtime::new(state, view::view, WINDOW_SIZE, Env::new(true, 2.0));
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
            s.renaming.as_mut().unwrap().edit.replace_text("Daily Scratch");
            s.commit_rename(tx);
        });
        rt.frame(0.0);
        assert_eq!(rt.state.active_tab().title, "Daily Scratch");
        assert!(rt.state.renaming.is_none());

        // Closing all tabs leaves one fresh Untitled tab.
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

        // Key capture handles Escape closing find bar.
        let handled = rt.state.handle_key_capture(
            &KeyEvent {
                key: Key::Escape,
                mods: Mods::NONE,
            },
            &mut rune::Tx::default(),
        );
        assert!(handled);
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
        assert!(inset >= 70.0, "expected macOS traffic-light inset, got {inset}");

        let mut rt = Runtime::new(state, view::view, WINDOW_SIZE, Env::new(true, 2.0));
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
}
