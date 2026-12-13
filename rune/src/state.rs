//! Application state, user actions, keyboard shortcuts, debounced session auto-save, and disk I/O.

use std::ops::ControlFlow;
use std::path::{Path, PathBuf};
use std::sync::mpsc::channel;
use std::time::Duration;

use rune::tok::motion;
use rune::{
    AppHandle, Chord, Drag, FileDialogOptions, KeyEvent, Phase, TextEdit, Tx, WakeKey,
    WindowPlacement,
};

use crate::model::{
    DEFAULT_FONT_SIZE, DEFAULT_TAB_TITLE, FindState, FontPreset, MAX_FONT_SIZE, MIN_FONT_SIZE,
    Settings, Tab, ThemePref,
};
use crate::session::{
    DiskText, SessionData, file_modified_secs, read_files_for_open, save_session_to,
    write_disk_file,
};

pub const AUTOSAVE_WAKE: WakeKey = WakeKey::new(1);
pub const NOTICE_WAKE: WakeKey = WakeKey::new(2);
const AUTOSAVE_DEBOUNCE_SECS: f64 = 0.45;
const NOTICE_DURATION_SECS: f64 = 3.5;
/// Longest close or quit waits for queued disk writes.
const QUIT_DISK_TIMEOUT: Duration = Duration::from_secs(5);

pub const TAB_GAP: f32 = 4.0;
const TAB_DRAG_SLOP: f32 = 4.0;

#[derive(Clone, Debug)]
pub struct RenameState {
    pub tab_id: u64,
    pub edit: TextEdit,
}

#[derive(Clone, Debug)]
pub struct TabDragState {
    pub tab_id: u64,
    pub from: usize,
    pub to: usize,
    /// Visual horizontal shift of the dragged tab from its starting slot (in points).
    pub delta_x: f32,
    /// True once pointer travel exceeds `TAB_DRAG_SLOP`.
    pub active: bool,
    pub start_window_x: f32,
    pub last_window_x: f32,
    /// Laid-out window X of `tab-strip-inner` when the press started (tracks edge auto-scroll).
    pub start_strip_x: Option<f32>,
    /// Most recently measured window X of `tab-strip-inner`.
    pub cur_strip_x: Option<f32>,
    /// Measured tab widths (in points) for each tab index captured at press time.
    pub widths: Vec<f32>,
}

impl TabDragState {
    /// Horizontal visual offset (in points) for tab at `index` during an active reorder drag.
    pub fn visual_shift(&self, index: usize) -> f32 {
        if !self.active {
            return 0.0;
        }
        if index == self.from {
            return self.delta_x;
        }
        let pitch = self.widths.get(self.from).copied().unwrap_or(0.0) + TAB_GAP;
        if self.from < index && index <= self.to {
            -pitch
        } else if self.to <= index && index < self.from {
            pitch
        } else {
            0.0
        }
    }

    pub fn recompute(&mut self) {
        if self.widths.is_empty() || self.from >= self.widths.len() {
            self.delta_x = 0.0;
            self.to = self.from;
            return;
        }
        let scroll_delta = match (self.start_strip_x, self.cur_strip_x) {
            (Some(start), Some(cur)) => start - cur,
            _ => 0.0,
        };
        let raw_dx = (self.last_window_x - self.start_window_x) + scroll_delta;
        if !self.active {
            if raw_dx.abs() < TAB_DRAG_SLOP {
                return;
            }
            self.active = true;
        }

        let start_left: f32 = self.widths[..self.from].iter().map(|&w| w + TAB_GAP).sum();
        let dragged_w = self.widths[self.from];
        let total_w: f32 = self.widths.iter().sum::<f32>()
            + TAB_GAP * (self.widths.len().saturating_sub(1) as f32);
        let max_left = (total_w - dragged_w).max(0.0);
        let dragged_left = (start_left + raw_dx).clamp(0.0, max_left);
        self.delta_x = dragged_left - start_left;

        let mut slot_left = 0.0f32;
        let mut best_slot = 0usize;
        let mut best_dist = (dragged_left - slot_left).abs();
        let mut slot = 0usize;
        for (i, &w) in self.widths.iter().enumerate() {
            if i == self.from {
                continue;
            }
            slot += 1;
            slot_left += w + TAB_GAP;
            let dist = (dragged_left - slot_left).abs();
            if dist < best_dist {
                best_dist = dist;
                best_slot = slot;
            }
        }
        self.to = best_slot;
    }
}

pub struct LettersState {
    pub tabs: Vec<Tab>,
    pub active: usize,
    pub next_tab_id: u64,
    pub settings: Settings,
    pub find: FindState,
    pub settings_open: bool,
    pub custom_font_edit: TextEdit,
    pub renaming: Option<RenameState>,
    pub tab_drag: Option<TabDragState>,
    pub swallow_tab_click_id: Option<u64>,
    /// Where the session autosaves; `None` (tests, headless runs) never persists.
    pub session_path: Option<PathBuf>,
    /// The session changed since the last snapshot was taken for writing.
    pub session_dirty: bool,
    pub autosave_due: Option<f64>,
    /// An autosave write is still on the disk queue.
    pub autosave_in_flight: bool,
    pub notice: Option<(String, bool, f64)>,
    pub needs_initial_sync: bool,
    pub drop_hover: bool,
    pub window_placement: Option<WindowPlacement>,
    pub app_handle: Option<AppHandle<LettersState>>,
    /// Background disk work; `None` in tests, where it runs inline.
    pub disk: Option<Disk>,
}

type DiskJob = Box<dyn FnOnce() + Send>;

/// Disk reads and writes, run off the UI thread one at a time in the order they were queued
/// (`rune::task::queue`); results come back to the UI thread through the app handle.
pub struct Disk {
    queue: rune::task::Queue<DiskJob>,
    handle: AppHandle<LettersState>,
}

impl Disk {
    fn new(handle: AppHandle<LettersState>) -> Self {
        let queue = rune::task::queue("letters disk", |job: DiskJob| {
            job();
            ControlFlow::Continue(())
        });
        Self { queue, handle }
    }

    fn send(&self, job: impl FnOnce() + Send + 'static) -> bool {
        self.queue.send(Box::new(job)).is_ok()
    }

    /// Blocks until everything queued so far has run, or `timeout` passes.
    fn drain(&self, timeout: Duration) {
        let (done, finished) = channel();
        if self.send(move || {
            let _ = done.send(());
        }) {
            let _ = finished.recv_timeout(timeout);
        }
    }
}

impl LettersState {
    /// Builds the state from a session already read at launch. Persists only with a `session_path`.
    pub fn new(
        app_handle: Option<AppHandle<LettersState>>,
        session_path: Option<PathBuf>,
        loaded: Option<SessionData>,
    ) -> Self {
        let disk = app_handle.clone().map(Disk::new);
        let window_placement = loaded
            .as_ref()
            .and_then(|d| d.window_placement)
            .map(WindowPlacement::from);
        let (tabs, active, settings) = match loaded {
            Some(data) => data.into_tabs_and_settings(),
            None => (vec![Tab::new_untitled(1)], 0, Settings::default()),
        };
        let next_tab_id = tabs.iter().map(|t| t.id).max().unwrap_or(0) + 1;
        let custom_font_edit = TextEdit::new(settings.custom_font.clone());

        Self {
            tabs,
            active,
            next_tab_id,
            settings,
            find: FindState::new(),
            settings_open: false,
            custom_font_edit,
            renaming: None,
            tab_drag: None,
            swallow_tab_click_id: None,
            session_path,
            session_dirty: false,
            autosave_due: None,
            autosave_in_flight: false,
            notice: None,
            needs_initial_sync: true,
            drop_hover: false,
            window_placement,
            app_handle,
            disk,
        }
    }

    pub fn default_ephemeral() -> Self {
        Self::new(None, None, None)
    }

    /// Runs `work` on the disk queue and hands its result to `done` on the UI thread; `done`
    /// returns whether it changed what the view shows. Without a queue (tests), both run inline.
    fn run_io<T: Send + 'static>(
        &mut self,
        tx: &mut Tx,
        work: impl FnOnce() -> T + Send + 'static,
        done: impl FnOnce(&mut LettersState, T, &mut Tx) -> bool + Send + 'static,
    ) {
        let Some(disk) = &self.disk else {
            let out = work();
            done(self, out, tx);
            return;
        };
        let handle = disk.handle.clone();
        let queued = disk.send(move || {
            let out = work();
            handle.update_if(move |s: &mut LettersState, tx: &mut Tx| done(s, out, tx));
        });
        if !queued {
            self.set_notice("Disk access stopped", true, tx);
        }
    }

    pub fn active_tab(&self) -> &Tab {
        &self.tabs[self.active.min(self.tabs.len() - 1)]
    }

    pub fn active_tab_mut(&mut self) -> &mut Tab {
        let idx = self.active.min(self.tabs.len() - 1);
        &mut self.tabs[idx]
    }

    pub fn active_editor_key(&self) -> String {
        format!("editor-{}", self.active_tab().id)
    }

    pub fn focus_active_editor(&self, tx: &mut Tx) {
        tx.focus_when_shown(self.active_editor_key(), false);
    }

    pub fn apply_editor_font(&self, tx: &mut Tx) {
        tx.set_font_families(self.settings.editor_font_stack(), "ui-monospace");
    }

    pub fn apply_theme(&self, tx: &mut Tx) {
        let scheme = self.settings.theme.color_scheme();
        tx.set_color_scheme(scheme);
        if let Some(handle) = &self.app_handle {
            handle.set_color_scheme(scheme);
        }
    }

    pub fn sync_window_title(&self, tx: &mut Tx) {
        let tab = self.active_tab();
        let title = if tab.title == DEFAULT_TAB_TITLE && tab.file_path.is_none() {
            "Letters".to_owned()
        } else if tab.dirty {
            format!("{} • — Letters", tab.title)
        } else {
            format!("{} — Letters", tab.title)
        };
        tx.set_title(title);
        tx.set_document_edited(tab.dirty);
        tx.set_represented_file(tab.file_path.clone());
    }

    pub fn record_placement(&mut self, placement: WindowPlacement, tx: &mut Tx) {
        if self.window_placement != Some(placement) {
            self.window_placement = Some(placement);
            self.schedule_autosave(tx);
        }
    }

    pub fn schedule_autosave(&mut self, tx: &mut Tx) {
        if self.session_path.is_none() {
            return;
        }
        self.session_dirty = true;
        self.arm_autosave(tx);
    }

    fn arm_autosave(&mut self, tx: &mut Tx) {
        self.autosave_due = Some(tx.clock() + AUTOSAVE_DEBOUNCE_SECS);
        tx.wake_after_key(
            AUTOSAVE_WAKE,
            Duration::from_secs_f64(AUTOSAVE_DEBOUNCE_SECS),
        );
    }

    /// Takes the session to write, if it changed since the last snapshot.
    fn session_snapshot(&mut self) -> Option<(PathBuf, SessionData)> {
        if !self.session_dirty {
            return None;
        }
        let path = self.session_path.clone()?;
        self.session_dirty = false;
        let data = SessionData::from_state(
            &self.tabs,
            self.active,
            &self.settings,
            self.window_placement,
        );
        Some((path, data))
    }

    /// Window close and quit: queues any unsaved session change behind pending disk work (file
    /// saves, autosaves) and waits for all of it, since the process may exit right after.
    pub fn flush_session_now(&mut self) {
        self.autosave_due = None;
        let snapshot = self.session_snapshot();
        match &self.disk {
            Some(disk) => {
                if let Some((path, data)) = snapshot {
                    disk.send(move || {
                        let _ = save_session_to(&path, &data);
                    });
                }
                disk.drain(QUIT_DISK_TIMEOUT);
            }
            None => {
                if let Some((path, data)) = snapshot
                    && save_session_to(&path, &data).is_err()
                {
                    self.session_dirty = true;
                }
            }
        }
    }

    /// Debounced autosave: snapshots on the UI thread, writes on the disk queue. While a write is
    /// still running, waits another debounce instead of queueing a second copy of every tab.
    fn autosave(&mut self, tx: &mut Tx) {
        if self.autosave_in_flight {
            self.arm_autosave(tx);
            return;
        }
        self.autosave_due = None;
        let Some((path, data)) = self.session_snapshot() else {
            return;
        };
        self.autosave_in_flight = true;
        self.run_io(
            tx,
            move || save_session_to(&path, &data),
            |s, result, tx| {
                s.autosave_in_flight = false;
                let Err(err) = result else {
                    return false;
                };
                s.session_dirty = true;
                s.set_notice(format!("Autosave failed: {err}"), true, tx);
                true
            },
        );
    }

    pub fn set_notice(&mut self, message: impl Into<String>, is_error: bool, tx: &mut Tx) {
        let deadline = tx.clock() + NOTICE_DURATION_SECS;
        self.notice = Some((message.into(), is_error, deadline));
        tx.wake_after_key(NOTICE_WAKE, Duration::from_secs_f64(NOTICE_DURATION_SECS));
    }

    // --- Tab lifecycle ---

    pub fn new_tab(&mut self, tx: &mut Tx) {
        self.commit_rename(tx);
        self.tab_drag = None;
        let id = self.next_tab_id;
        self.next_tab_id += 1;
        self.tabs.push(Tab::new_untitled(id));
        self.active = self.tabs.len() - 1;
        self.refresh_find_after_tab_switch();
        self.sync_window_title(tx);
        self.focus_active_editor(tx);
        tx.scroll_into_view(format!("tab-{id}"));
        self.schedule_autosave(tx);
    }

    pub fn close_tab(&mut self, index: usize, tx: &mut Tx) {
        if index >= self.tabs.len() {
            return;
        }
        self.tab_drag = None;
        if let Some(renaming) = &self.renaming
            && self.tabs[index].id == renaming.tab_id
        {
            self.renaming = None;
        }
        if self.tabs.len() <= 1 {
            // Closing the last tab resets to a fresh empty Untitled tab so the window stays usable.
            let id = self.next_tab_id;
            self.next_tab_id += 1;
            self.tabs[0] = Tab::new_untitled(id);
            self.active = 0;
        } else {
            self.tabs.remove(index);
            if self.active >= self.tabs.len() {
                self.active = self.tabs.len() - 1;
            } else if index < self.active {
                self.active -= 1;
            }
        }
        self.refresh_find_after_tab_switch();
        self.sync_window_title(tx);
        self.focus_active_editor(tx);
        tx.scroll_into_view(format!("tab-{}", self.active_tab().id));
        self.schedule_autosave(tx);
    }

    pub fn close_active_tab(&mut self, tx: &mut Tx) {
        self.close_tab(self.active, tx);
    }

    pub fn close_other_tabs(&mut self, keep_index: usize, tx: &mut Tx) {
        if keep_index >= self.tabs.len() || self.tabs.len() <= 1 {
            return;
        }
        self.tab_drag = None;
        let kept = self.tabs.remove(keep_index);
        if let Some(renaming) = &self.renaming
            && renaming.tab_id != kept.id
        {
            self.renaming = None;
        }
        self.tabs.clear();
        self.tabs.push(kept);
        self.active = 0;
        self.refresh_find_after_tab_switch();
        self.sync_window_title(tx);
        self.focus_active_editor(tx);
        self.schedule_autosave(tx);
    }

    pub fn toggle_spellcheck(&mut self, tx: &mut Tx) {
        self.settings.spellcheck = !self.settings.spellcheck;
        self.schedule_autosave(tx);
    }

    pub fn select_tab(&mut self, index: usize, tx: &mut Tx) {
        if index >= self.tabs.len() {
            return;
        }
        if let Some(renaming) = &self.renaming {
            if self.tabs[index].id != renaming.tab_id {
                self.commit_rename(tx);
            } else {
                return;
            }
        }
        self.active = index;
        self.refresh_find_after_tab_switch();
        self.sync_window_title(tx);
        self.focus_active_editor(tx);
        tx.scroll_into_view(format!("tab-{}", self.active_tab().id));
        self.schedule_autosave(tx);
    }

    pub fn reorder_tab(&mut self, from: usize, to: usize, tx: &mut Tx) {
        if from == to || from >= self.tabs.len() || to >= self.tabs.len() {
            return;
        }
        let active_id = self.active_tab().id;
        let moved = self.tabs.remove(from);
        let moved_id = moved.id;
        self.tabs.insert(to, moved);
        self.active = self
            .tabs
            .iter()
            .position(|t| t.id == active_id)
            .unwrap_or(0);
        tx.scroll_into_view(format!("tab-{moved_id}"));
        self.schedule_autosave(tx);
    }

    pub fn handle_tab_drag(&mut self, tab_id: u64, d: &mut Drag, tx: &mut Tx) {
        match d.phase {
            Phase::Down => {
                self.swallow_tab_click_id = None;
                let Some(from) = self.tabs.iter().position(|t| t.id == tab_id) else {
                    self.tab_drag = None;
                    return;
                };
                if self.renaming.as_ref().is_some_and(|r| r.tab_id == tab_id) {
                    return;
                }
                let wx = d.window_point()[0];
                let count = self.tabs.len();
                let tab_ids: Vec<u64> = self.tabs.iter().map(|t| t.id).collect();
                self.tab_drag = Some(TabDragState {
                    tab_id,
                    from,
                    to: from,
                    delta_x: 0.0,
                    active: false,
                    start_window_x: wx,
                    last_window_x: wx,
                    start_strip_x: None,
                    cur_strip_x: None,
                    widths: vec![d.w.max(48.0); count],
                });
                tx.read_layout("tab-strip-inner", move |s: &mut LettersState, rect, _| {
                    if let (Some(drag), Some(rect)) = (s.tab_drag.as_mut(), rect)
                        && drag.tab_id == tab_id
                    {
                        drag.start_strip_x = Some(rect[0]);
                        drag.cur_strip_x = Some(rect[0]);
                    }
                });
                for (i, id) in tab_ids.into_iter().enumerate() {
                    tx.read_layout(format!("tab-{id}"), move |s: &mut LettersState, rect, _| {
                        if let (Some(drag), Some(rect)) = (s.tab_drag.as_mut(), rect)
                            && drag.tab_id == tab_id
                            && i < drag.widths.len()
                        {
                            drag.widths[i] = rect[2];
                        }
                    });
                }
            }
            Phase::Move => {
                let was_active = self.tab_drag.as_ref().is_some_and(|st| st.active);
                let Some(drag) = self.tab_drag.as_mut() else {
                    return;
                };
                if drag.tab_id != tab_id {
                    return;
                }
                drag.last_window_x = d.window_point()[0];
                drag.recompute();
                let became_active = !was_active && drag.active;
                let drag_from = drag.from;
                if became_active {
                    self.commit_rename(tx);
                    if self.active != drag_from && drag_from < self.tabs.len() {
                        self.active = drag_from;
                        self.refresh_find_after_tab_switch();
                        self.sync_window_title(tx);
                    }
                }
                tx.read_layout("tab-strip-inner", move |s: &mut LettersState, rect, _| {
                    if let (Some(drag), Some(rect)) = (s.tab_drag.as_mut(), rect)
                        && drag.tab_id == tab_id
                    {
                        if drag.start_strip_x.is_none() {
                            drag.start_strip_x = Some(rect[0]);
                        }
                        if drag.cur_strip_x != Some(rect[0]) {
                            drag.cur_strip_x = Some(rect[0]);
                            drag.recompute();
                        }
                    }
                });
            }
            Phase::Up => {
                let Some(drag) = self.tab_drag.take() else {
                    return;
                };
                if drag.tab_id != tab_id || !drag.active {
                    return;
                }
                self.swallow_tab_click_id = Some(tab_id);
                if !d.cancelled() && drag.from != drag.to {
                    self.reorder_tab(drag.from, drag.to, tx);
                }
            }
        }
    }

    pub fn cycle_tab(&mut self, forward: bool, tx: &mut Tx) {
        if self.tabs.len() <= 1 {
            return;
        }
        let next = if forward {
            (self.active + 1) % self.tabs.len()
        } else if self.active == 0 {
            self.tabs.len() - 1
        } else {
            self.active - 1
        };
        self.select_tab(next, tx);
    }

    pub fn start_rename(&mut self, tab_id: u64, tx: &mut Tx) {
        let Some(pos) = self.tabs.iter().position(|t| t.id == tab_id) else {
            return;
        };
        self.active = pos;
        let current = self.tabs[pos].title.clone();
        let mut edit = TextEdit::new(current);
        edit.anchor = 0;
        edit.focus = edit.text.len();
        self.renaming = Some(RenameState { tab_id, edit });
        tx.focus_when_shown("tab-rename-input", false);
    }

    pub fn commit_rename(&mut self, tx: &mut Tx) {
        let Some(rename) = self.renaming.take() else {
            return;
        };
        let trimmed = rename.edit.text.trim();
        if !trimmed.is_empty() {
            if let Some(tab) = self.tabs.iter_mut().find(|t| t.id == rename.tab_id) {
                tab.title = trimmed.to_owned();
            }
            self.sync_window_title(tx);
            self.schedule_autosave(tx);
        }
        self.focus_active_editor(tx);
    }

    pub fn cancel_rename(&mut self, tx: &mut Tx) {
        if self.renaming.take().is_some() {
            self.focus_active_editor(tx);
        }
    }

    // --- Editor edits ---

    pub fn on_editor_changed(&mut self, tx: &mut Tx) {
        let was_dirty = self.active_tab().dirty;
        let now_secs = tx.unix_ms().div_euclid(1000);
        {
            let tab = self.active_tab_mut();
            tab.last_edited = Some(now_secs);
            tab.sync_dirty_after_edit();
        }
        if self.active_tab().dirty != was_dirty {
            self.sync_window_title(tx);
        }
        if self.find.open {
            let text = self.active_tab().edit.text.clone();
            let caret = self.active_tab().edit.focus;
            self.find.recompute(&text, Some(caret));
        }
        self.schedule_autosave(tx);
    }

    // --- Inline Find ---

    pub fn toggle_find(&mut self, tx: &mut Tx) {
        if self.find.open {
            self.close_find(tx);
        } else {
            self.open_find(tx);
        }
    }

    pub fn open_find(&mut self, tx: &mut Tx) {
        self.settings_open = false;
        self.find.open = true;
        // Pre-fill with active single-line selection if any.
        let selected_prefill = {
            let tab = self.active_tab();
            let (a, b) = (
                tab.edit.anchor.min(tab.edit.focus),
                tab.edit.anchor.max(tab.edit.focus),
            );
            if a < b && b <= tab.edit.text.len() {
                let selected = &tab.edit.text[a..b];
                if !selected.contains('\n') && selected.len() <= 120 {
                    Some(selected.to_owned())
                } else {
                    None
                }
            } else {
                None
            }
        };
        if let Some(selected) = selected_prefill {
            self.find.query.replace_text(selected);
        }
        self.find.query.anchor = 0;
        self.find.query.focus = self.find.query.text.len();
        let text = self.active_tab().edit.text.clone();
        let caret = self.active_tab().edit.focus;
        self.find.recompute(&text, Some(caret));
        if let Some(range) = self.find.active_range() {
            self.apply_find_selection(range, tx);
        }
        tx.focus_when_shown("find-input", false);
    }

    pub fn close_find(&mut self, tx: &mut Tx) {
        if !self.find.open {
            return;
        }
        self.find.open = false;
        self.focus_active_editor(tx);
    }

    pub fn on_find_query_changed(&mut self, tx: &mut Tx) {
        let text = self.active_tab().edit.text.clone();
        let caret = self
            .active_tab()
            .edit
            .anchor
            .min(self.active_tab().edit.focus);
        self.find.recompute(&text, Some(caret));
        if let Some(range) = self.find.active_range() {
            self.apply_find_selection(range, tx);
        }
    }

    pub fn step_find(&mut self, forward: bool, tx: &mut Tx) {
        if !self.find.open {
            self.open_find(tx);
            return;
        }
        if let Some(range) = self.find.step(forward) {
            self.apply_find_selection(range, tx);
        }
    }

    fn apply_find_selection(&mut self, (start, end): (usize, usize), tx: &mut Tx) {
        let tab = self.active_tab_mut();
        if end <= tab.edit.text.len()
            && tab.edit.text.is_char_boundary(start)
            && tab.edit.text.is_char_boundary(end)
        {
            tab.edit.anchor = start;
            tab.edit.focus = end;
            tx.scroll_into_view("find-active");
        }
    }

    fn refresh_find_after_tab_switch(&mut self) {
        if self.find.open {
            let text = self.active_tab().edit.text.clone();
            self.find.recompute(&text, Some(0));
        }
    }

    // --- Settings & Typography ---

    pub fn toggle_settings(&mut self) {
        self.settings_open = !self.settings_open;
    }

    pub fn close_settings(&mut self, tx: &mut Tx) {
        self.settings_open = false;
        self.focus_active_editor(tx);
    }

    pub fn set_theme(&mut self, pref: ThemePref, tx: &mut Tx) {
        if self.settings.theme == pref {
            return;
        }
        self.settings.theme = pref;
        self.apply_theme(tx);
        tx.color_motion(motion::CALM);
        self.schedule_autosave(tx);
    }

    pub fn set_font_size(&mut self, size: f32, tx: &mut Tx) {
        let clamped = size.round().clamp(MIN_FONT_SIZE, MAX_FONT_SIZE);
        if (self.settings.font_size - clamped).abs() < f32::EPSILON {
            return;
        }
        self.settings.font_size = clamped;
        self.schedule_autosave(tx);
    }

    pub fn zoom_in(&mut self, tx: &mut Tx) {
        self.set_font_size(self.settings.font_size + 1.0, tx);
    }

    pub fn zoom_out(&mut self, tx: &mut Tx) {
        self.set_font_size(self.settings.font_size - 1.0, tx);
    }

    pub fn zoom_reset(&mut self, tx: &mut Tx) {
        self.set_font_size(DEFAULT_FONT_SIZE, tx);
    }

    pub fn set_font_preset(&mut self, preset: FontPreset, tx: &mut Tx) {
        self.settings.font_preset = preset;
        // Selecting a preset clears any custom font override so the preset takes effect right away.
        if !self.settings.custom_font.is_empty() {
            self.settings.custom_font.clear();
            self.custom_font_edit.replace_text("");
        }
        self.apply_editor_font(tx);
        self.schedule_autosave(tx);
    }

    pub fn on_custom_font_changed(&mut self, tx: &mut Tx) {
        let next = self.custom_font_edit.text.trim().to_owned();
        if self.settings.custom_font != next {
            self.settings.custom_font = next;
            self.apply_editor_font(tx);
            self.schedule_autosave(tx);
        }
    }

    pub fn clear_custom_font(&mut self, tx: &mut Tx) {
        self.custom_font_edit.replace_text("");
        self.settings.custom_font.clear();
        self.apply_editor_font(tx);
        self.schedule_autosave(tx);
    }

    // --- Disk File Open / Save / Save As ---

    pub fn open_file_dialog(&mut self, tx: &mut Tx) {
        let mut opts = FileDialogOptions {
            title: "Open Files".into(),
            ..Default::default()
        }
        .filter(
            "Text & Markdown",
            &["txt", "md", "markdown", "text", "log", "rs", "json", "toml"],
        );
        if let Some(dir) = self
            .active_tab()
            .file_path
            .as_ref()
            .and_then(|p| p.parent())
            .map(|p| p.to_path_buf())
        {
            opts.directory = Some(dir);
        }
        tx.open_files(opts, |s: &mut LettersState, result, tx| match result {
            Ok(Some(paths)) => s.open_paths(&paths, tx),
            Ok(None) => {}
            Err(err) => s.set_notice(format!("Open failed: {err}"), true, tx),
        });
    }

    fn tab_index_for_path(&self, path: &Path) -> Option<usize> {
        self.tabs
            .iter()
            .position(|t| t.file_path.as_deref() == Some(path))
    }

    /// Opens `paths` in tabs. Files already open are switched to; the rest are read on the disk
    /// thread and open once read.
    pub fn open_paths(&mut self, paths: &[PathBuf], tx: &mut Tx) {
        let mut to_read: Vec<PathBuf> = Vec::new();
        for path in paths {
            if let Some(idx) = self.tab_index_for_path(path) {
                self.select_tab(idx, tx);
            } else if !to_read.contains(path) {
                to_read.push(path.clone());
            }
        }
        if to_read.is_empty() {
            return;
        }
        self.run_io(
            tx,
            move || read_files_for_open(to_read),
            |s, opened, tx| {
                for (path, file) in opened {
                    s.finish_open(path, file, tx);
                }
                true
            },
        );
    }

    fn finish_open(&mut self, path: PathBuf, file: DiskText, tx: &mut Tx) {
        // Opened again while it was being read: switch to it instead of duplicating.
        if let Some(idx) = self.tab_index_for_path(&path) {
            self.select_tab(idx, tx);
            return;
        }
        let (content, last_edited) = match file {
            Ok(opened) => opened,
            Err(err) => {
                self.set_notice(err, true, tx);
                return;
            }
        };
        let title = path
            .file_name()
            .and_then(|n| n.to_str())
            .filter(|n| !n.is_empty())
            .unwrap_or(DEFAULT_TAB_TITLE)
            .to_owned();

        if self.active_tab().is_untouched_untitled() {
            let id = self.active_tab().id;
            self.tabs[self.active] =
                Tab::from_content(id, title, content, Some(path), false, last_edited);
        } else {
            let id = self.next_tab_id;
            self.next_tab_id += 1;
            self.tabs.push(Tab::from_content(
                id,
                title,
                content,
                Some(path),
                false,
                last_edited,
            ));
            self.active = self.tabs.len() - 1;
        }
        self.tab_drag = None;
        self.refresh_find_after_tab_switch();
        self.sync_window_title(tx);
        self.focus_active_editor(tx);
        tx.scroll_into_view(format!("tab-{}", self.active_tab().id));
        self.schedule_autosave(tx);
    }

    pub fn save_active(&mut self, tx: &mut Tx) {
        let tab = self.active_tab();
        match tab.file_path.clone() {
            Some(path) => self.write_tab(tab.id, path, tx),
            None => self.save_active_as(tx),
        }
    }

    pub fn save_active_as(&mut self, tx: &mut Tx) {
        let tab = self.active_tab();
        let tab_id = tab.id;
        let mut opts = FileDialogOptions {
            title: "Save As".into(),
            file_name: Some(tab.suggested_file_name()),
            ..Default::default()
        }
        .filter("Plain Text", &["txt"])
        .filter("Markdown", &["md"]);
        if let Some(dir) = tab
            .file_path
            .as_ref()
            .and_then(|p| p.parent())
            .map(|p| p.to_path_buf())
        {
            opts.directory = Some(dir);
        }
        tx.save_file(opts, move |s: &mut LettersState, result, tx| match result {
            Ok(Some(path)) => s.write_tab(tab_id, path, tx),
            Ok(None) => {}
            Err(err) => s.set_notice(format!("Save failed: {err}"), true, tx),
        });
    }

    /// Writes tab `tab_id`'s current text to `path` on the disk thread.
    fn write_tab(&mut self, tab_id: u64, path: PathBuf, tx: &mut Tx) {
        let Some(tab) = self.tabs.iter().find(|t| t.id == tab_id) else {
            return;
        };
        let content = tab.edit.text.clone();
        self.run_io(
            tx,
            move || {
                let written =
                    write_disk_file(&path, &content).map(|()| (content, file_modified_secs(&path)));
                (path, written)
            },
            move |s, (path, written), tx| {
                s.finish_save(tab_id, path, written, tx);
                true
            },
        );
    }

    fn finish_save(&mut self, tab_id: u64, path: PathBuf, result: DiskText, tx: &mut Tx) {
        let (written, modified) = match result {
            Ok(saved) => saved,
            Err(err) => {
                self.set_notice(err, true, tx);
                return;
            }
        };
        let saved_at = modified.or_else(|| Some(tx.unix_ms().div_euclid(1000)));
        let Some(tab) = self.tabs.iter_mut().find(|t| t.id == tab_id) else {
            return;
        };
        tab.mark_saved_to(path, written, saved_at);
        self.sync_window_title(tx);
        self.schedule_autosave(tx);
    }

    // --- Edit menu dispatch (works across Windows/Linux; macOS uses standard_menus) ---

    #[cfg(not(target_os = "macos"))]
    pub fn send_edit_chord(&mut self, ch: char, shift: bool, tx: &mut Tx) {
        if !tx.text_focused() {
            self.focus_active_editor(tx);
        }
        tx.send_key(KeyEvent {
            key: rune::Key::Command(ch),
            mods: rune::Mods {
                cmd: true,
                shift,
                ..rune::Mods::default()
            },
        });
    }

    // --- Frame poll (initial font/theme sync + debounced autosave + notice expiry) ---

    pub fn poll(&mut self, now: f64, tx: &mut Tx) -> bool {
        let mut changed = false;
        if self.needs_initial_sync {
            self.needs_initial_sync = false;
            self.apply_editor_font(tx);
            self.apply_theme(tx);
            self.sync_window_title(tx);
            self.focus_active_editor(tx);
            tx.instant();
        }
        if let Some(due) = self.autosave_due {
            if now >= due {
                self.autosave(tx);
            } else {
                tx.wake_after_key(
                    AUTOSAVE_WAKE,
                    Duration::from_secs_f64((due - now).max(0.01)),
                );
            }
        }
        if let Some((_, _, due)) = self.notice
            && now >= due
        {
            self.notice = None;
            changed = true;
        }
        changed
    }

    // --- Window-wide key capture ---

    /// Window-wide shortcuts. Escape is not handled here: the rename field, the settings popover
    /// (`El::on_escape`) and the find bar (`El::on_escape`) each close themselves.
    pub fn handle_key_capture(&mut self, ev: &KeyEvent, tx: &mut Tx) -> bool {
        // Cross-platform primary shortcuts (`mod` = Cmd on macOS, Ctrl on Windows/Linux).
        let is = |spec: &str| {
            Chord::parse(spec)
                .map(|c| c.matches_tx(ev, tx))
                .unwrap_or(false)
        };

        if is("mod+t") {
            self.new_tab(tx);
            return true;
        }
        if is("mod+w") {
            self.close_active_tab(tx);
            return true;
        }
        if is("mod+o") {
            self.open_file_dialog(tx);
            return true;
        }
        if is("mod+shift+s") {
            self.save_active_as(tx);
            return true;
        }
        if is("mod+s") {
            self.save_active(tx);
            return true;
        }
        if is("mod+f") {
            self.toggle_find(tx);
            return true;
        }
        if is("mod+g") && self.find.open {
            self.step_find(true, tx);
            return true;
        }
        if is("mod+shift+g") && self.find.open {
            self.step_find(false, tx);
            return true;
        }
        if is("mod+=") || is("mod++") || is("mod+shift+=") {
            self.zoom_in(tx);
            return true;
        }
        if is("mod+-") {
            self.zoom_out(tx);
            return true;
        }
        if is("mod+0") {
            self.zoom_reset(tx);
            return true;
        }
        if is("ctrl+tab") {
            self.cycle_tab(true, tx);
            return true;
        }
        if is("ctrl+shift+tab") {
            self.cycle_tab(false, tx);
            return true;
        }

        // Cmd/Ctrl+1..9 switches tabs.
        for n in 1..=9usize {
            let chord = format!("mod+{n}");
            if is(&chord) {
                if n <= self.tabs.len() {
                    self.select_tab(n - 1, tx);
                } else if n == 9 && !self.tabs.is_empty() {
                    self.select_tab(self.tabs.len() - 1, tx);
                }
                return true;
            }
        }

        false
    }
}
