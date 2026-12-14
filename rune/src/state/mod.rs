//! Application state, user actions, keyboard shortcuts, debounced session auto-save, and disk I/O.

mod files;
mod find;
mod settings;
mod tabs;

use std::ops::ControlFlow;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::mpsc::channel;
use std::time::Duration;

use rune::{
    AppHandle, CopyError, Latest, Live, LiveRegion, Selector, TextEdit, Tx, WakeKey,
    WindowPlacement,
};

use crate::model::{DEFAULT_TAB_TITLE, FindState, Settings, Tab};
use crate::session::{
    ClosedTabs, SessionData, SessionLoad, backup_path, save_session_to, write_atomic,
};

pub use find::FindOutcome;
pub use tabs::{RenameState, TAB_GAP, TabDragState};

pub const AUTOSAVE_WAKE: WakeKey = WakeKey::new(1);
pub const NOTICE_WAKE: WakeKey = WakeKey::new(2);
pub const CARET_IDLE_WAKE: WakeKey = WakeKey::new(3);
pub const COPY_FEEDBACK_WAKE: WakeKey = WakeKey::new(4);
const AUTOSAVE_DEBOUNCE_SECS: f64 = 0.45;
const NOTICE_DURATION_SECS: f64 = 3.5;
const CARET_BLINK_IDLE_SECS: f64 = 6.0;
const COPY_FEEDBACK_SECS: f64 = 1.5;
const FIND_DEBOUNCE_MS: u64 = 40;
/// Longest close or quit waits for queued disk writes.
const QUIT_DISK_TIMEOUT: Duration = Duration::from_secs(5);

/// Caret blink activity state machine: blinks briefly after user input, then settles steady so
/// an idle window wakes zero times per second.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum CaretBlink {
    #[default]
    Steady,
    Blinking {
        idle_at: f64,
    },
}

/// Session autosave state machine.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum AutosaveState {
    #[default]
    Clean,
    Scheduled {
        due: f64,
    },
    InFlight {
        dirty_again: bool,
    },
    /// Last write failed; stays dirty for next edit or quit flush without spin-retrying at rest.
    Failed,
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

pub struct LettersState {
    pub tabs: Vec<Tab>,
    pub active: usize,
    pub next_tab_id: u64,
    pub settings: Settings,
    pub find: FindState,
    pub find_results: Latest<FindOutcome>,
    pub(super) find_async: bool,
    pub(super) find_text_cache: Option<(u64, u64, Arc<str>)>,
    pub settings_open: bool,
    pub custom_font_edit: TextEdit,
    pub renaming: Option<RenameState>,
    pub tab_drag: Option<TabDragState>,
    pub tab_drag_offset: Live<[f32; 2]>,
    pub tab_strip_rect: Live<[f32; 4]>,
    pub swallow_tab_click_id: Option<u64>,
    pub tab_bar_rev: u64,
    pub caret_blink: CaretBlink,
    /// Where the session autosaves; `None` (tests, headless runs) never persists.
    pub session_path: Option<PathBuf>,
    pub autosave: AutosaveState,
    pub notice: Option<(String, bool, f64)>,
    /// `(tab_id, deadline)` while the status-bar copy button shows its confirmation checkmark.
    pub copy_feedback: Option<(u64, f64)>,
    pub needs_initial_sync: bool,
    pub drop_hover: bool,
    pub window_placement: Option<WindowPlacement>,
    pub app_handle: Option<AppHandle<LettersState>>,
    /// Background disk work; `None` in tests, where it runs inline.
    pub disk: Option<Disk>,
    /// Recently closed tabs for Reopen Closed Tab (persisted).
    pub closed: ClosedTabs,
    /// A session load problem to tell the user about once after launch.
    pub session_problem: Option<(&'static str, &'static str)>,
    /// The status bar's word count, cached per tab and text revision.
    pub word_count: Selector<String>,
}

impl LettersState {
    /// Builds the state from a session already read at launch. Persists only with a `session_path`.
    pub fn new(
        app_handle: Option<AppHandle<LettersState>>,
        session_path: Option<PathBuf>,
        loaded: SessionLoad,
    ) -> Self {
        let disk = app_handle.clone().map(Disk::new);
        let window_placement = loaded
            .data
            .as_ref()
            .and_then(|d| d.window_placement)
            .map(WindowPlacement::from);
        let (tabs, active, settings, closed) = match loaded.data {
            Some(mut data) => {
                let closed = std::mem::take(&mut data.recently_closed);
                let (tabs, active, settings) = data.into_tabs_and_settings();
                (tabs, active, settings, closed)
            }
            None => (
                vec![Tab::new_untitled(1)],
                0,
                Settings::default(),
                ClosedTabs::default(),
            ),
        };
        // Keep the session that loaded cleanly as the backup, off the UI thread.
        if let (Some(bytes), Some(path)) = (loaded.backup, &session_path) {
            let backup = backup_path(path);
            let job = move || {
                let _ = write_atomic(&backup, &bytes);
            };
            match &disk {
                Some(disk) => {
                    disk.send(job);
                }
                None => job(),
            }
        }
        let next_tab_id = tabs.iter().map(|t| t.id).max().unwrap_or(0) + 1;
        let custom_font_edit = TextEdit::new(settings.custom_font.clone());

        Self {
            tabs,
            active,
            next_tab_id,
            settings,
            find: FindState::new(),
            find_results: Latest::default().debounce(Duration::from_millis(FIND_DEBOUNCE_MS)),
            find_async: false,
            find_text_cache: None,
            settings_open: false,
            custom_font_edit,
            renaming: None,
            tab_drag: None,
            tab_drag_offset: Live::new([0.0, 0.0]),
            tab_strip_rect: Live::new([0.0; 4]),
            swallow_tab_click_id: None,
            tab_bar_rev: 0,
            caret_blink: CaretBlink::Steady,
            session_path,
            autosave: AutosaveState::Clean,
            notice: None,
            copy_feedback: None,
            needs_initial_sync: true,
            drop_hover: false,
            window_placement,
            app_handle,
            disk,
            closed,
            session_problem: loaded.problem,
            word_count: Selector::new(),
        }
    }

    pub fn default_ephemeral() -> Self {
        Self::new(None, None, SessionLoad::default())
    }

    /// Runs `work` on the disk queue and hands its result to `done` on the UI thread; `done`
    /// returns whether it changed what the view shows. Without a queue (tests), both run inline.
    /// Returns `false` if the disk queue has stopped.
    pub(super) fn run_io<T: Send + 'static>(
        &mut self,
        tx: &mut Tx,
        work: impl FnOnce() -> T + Send + 'static,
        done: impl FnOnce(&mut LettersState, T, &mut Tx) -> bool + Send + 'static,
    ) -> bool {
        let Some(disk) = &self.disk else {
            let out = work();
            done(self, out, tx);
            return true;
        };
        let handle = disk.handle.clone();
        let queued = disk.send(move || {
            let out = work();
            handle.update_if(move |s: &mut LettersState, tx: &mut Tx| done(s, out, tx));
        });
        if !queued {
            self.set_notice("Disk access stopped", true, tx);
        }
        queued
    }

    pub fn bump_tab_bar(&mut self) {
        self.tab_bar_rev = self.tab_bar_rev.wrapping_add(1);
    }

    pub fn caret_blinking_active(&self) -> bool {
        matches!(self.caret_blink, CaretBlink::Blinking { .. })
    }

    pub fn poke_caret_blink(&mut self, tx: &mut Tx) {
        let idle_at = tx.clock() + CARET_BLINK_IDLE_SECS;
        self.caret_blink = CaretBlink::Blinking { idle_at };
        tx.wake_after_key(
            CARET_IDLE_WAKE,
            Duration::from_secs_f64(CARET_BLINK_IDLE_SECS),
        );
    }

    pub fn on_editor_focus_change(&mut self, focused: bool, tx: &mut Tx) {
        if focused {
            self.poke_caret_blink(tx);
        } else {
            self.caret_blink = CaretBlink::Steady;
            tx.cancel_wake(CARET_IDLE_WAKE);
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
        match self.autosave {
            AutosaveState::Clean | AutosaveState::Scheduled { .. } | AutosaveState::Failed => {
                let due = tx.clock() + AUTOSAVE_DEBOUNCE_SECS;
                self.autosave = AutosaveState::Scheduled { due };
                tx.wake_after_key(
                    AUTOSAVE_WAKE,
                    Duration::from_secs_f64(AUTOSAVE_DEBOUNCE_SECS),
                );
            }
            AutosaveState::InFlight { .. } => {
                self.autosave = AutosaveState::InFlight { dirty_again: true };
            }
        }
    }

    fn snapshot_session(&self) -> Option<(PathBuf, SessionData)> {
        let path = self.session_path.clone()?;
        let data = SessionData::from_state(
            &self.tabs,
            self.active,
            &self.settings,
            self.window_placement,
            &self.closed,
        );
        Some((path, data))
    }

    /// Window close and quit: queues any unsaved session change behind pending disk work (file
    /// saves, autosaves) and waits for all of it, since the process may exit right after.
    pub fn flush_session_now(&mut self) {
        let needs_write = match self.autosave {
            AutosaveState::Clean => false,
            AutosaveState::Scheduled { .. } | AutosaveState::Failed => true,
            AutosaveState::InFlight { dirty_again } => dirty_again,
        };
        let snapshot = if needs_write {
            self.snapshot_session()
        } else {
            None
        };
        match &self.disk {
            Some(disk) => {
                if let Some((path, data)) = snapshot {
                    if disk.send(move || {
                        let _ = save_session_to(&path, &data);
                    }) {
                        self.autosave = AutosaveState::Clean;
                    } else {
                        self.autosave = AutosaveState::Failed;
                    }
                }
                disk.drain(QUIT_DISK_TIMEOUT);
            }
            None => {
                if let Some((path, data)) = snapshot {
                    self.autosave = if save_session_to(&path, &data).is_ok() {
                        AutosaveState::Clean
                    } else {
                        AutosaveState::Failed
                    };
                }
            }
        }
    }

    /// Debounced autosave: snapshots on the UI thread, writes on the disk queue. While a write is
    /// still running, coalesces edits into `InFlight { dirty_again: true }` instead of queueing a
    /// second copy of every tab.
    fn autosave(&mut self, tx: &mut Tx) {
        let Some((path, data)) = self.snapshot_session() else {
            self.autosave = AutosaveState::Clean;
            return;
        };
        self.autosave = AutosaveState::InFlight { dirty_again: false };
        let dispatched = self.run_io(
            tx,
            move || save_session_to(&path, &data),
            |s, result, tx| match result {
                Ok(()) => {
                    let dirty_again =
                        matches!(s.autosave, AutosaveState::InFlight { dirty_again: true });
                    if matches!(s.autosave, AutosaveState::InFlight { .. }) {
                        s.autosave = AutosaveState::Clean;
                    }
                    if dirty_again {
                        s.schedule_autosave(tx);
                    }
                    false
                }
                Err(err) => {
                    s.autosave = AutosaveState::Failed;
                    s.set_notice(format!("Autosave failed: {err}"), true, tx);
                    true
                }
            },
        );
        if !dispatched {
            self.autosave = AutosaveState::Failed;
        }
    }

    pub fn set_notice(&mut self, message: impl Into<String>, is_error: bool, tx: &mut Tx) {
        let msg = message.into();
        tx.announce(
            msg.clone(),
            if is_error {
                LiveRegion::Assertive
            } else {
                LiveRegion::Polite
            },
        );
        let deadline = tx.clock() + NOTICE_DURATION_SECS;
        self.notice = Some((msg, is_error, deadline));
        tx.wake_after_key(NOTICE_WAKE, Duration::from_secs_f64(NOTICE_DURATION_SECS));
    }

    pub fn copy_active_content(&mut self, tx: &mut Tx) {
        let tab = self.active_tab();
        if tab.edit.text.is_empty() {
            return;
        }
        let tab_id = tab.id;
        let content = tab.edit.text.clone();
        tx.copy_then(content, move |s: &mut LettersState, res, tx| match res {
            Ok(()) => {
                let deadline = tx.clock() + COPY_FEEDBACK_SECS;
                s.copy_feedback = Some((tab_id, deadline));
                tx.wake_after_key(
                    COPY_FEEDBACK_WAKE,
                    Duration::from_secs_f64(COPY_FEEDBACK_SECS),
                );
                tx.announce("Copied", LiveRegion::Polite);
            }
            Err(CopyError::Superseded) => {}
            Err(err) => {
                s.set_notice(format!("Copy failed: {err}"), true, tx);
            }
        });
    }

    // --- Editor edits ---

    pub fn on_editor_changed(&mut self, tx: &mut Tx) {
        let was_dirty = self.active_tab().dirty;
        let active_id = self.active_tab().id;
        let now_secs = tx.unix_ms().div_euclid(1000);
        {
            let tab = self.active_tab_mut();
            tab.deferred_load = false;
            tab.last_edited = Some(now_secs);
            tab.rev += 1;
            tab.sync_dirty_after_edit();
        }
        if self.copy_feedback.is_some_and(|(id, _)| id == active_id) {
            self.copy_feedback = None;
            tx.cancel_wake(COPY_FEEDBACK_WAKE);
        }
        if self.active_tab().dirty != was_dirty {
            self.bump_tab_bar();
            self.sync_window_title(tx);
        }
        if self.find.open {
            let caret = self.active_tab().edit.focus;
            self.schedule_find(Some(caret), false, tx);
        }
        self.poke_caret_blink(tx);
        self.schedule_autosave(tx);
    }

    // --- Frame poll (initial sync + async find + debounced autosave + notice & caret idle) ---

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
        if self.drain_find_results(tx) {
            changed = true;
        }
        if let AutosaveState::Scheduled { due } = self.autosave {
            if now >= due {
                self.autosave(tx);
            } else {
                tx.wake_at_key(AUTOSAVE_WAKE, due);
            }
        }
        if let Some((_, _, due)) = self.notice
            && now >= due
        {
            self.notice = None;
            changed = true;
        }
        if let Some((_, due)) = self.copy_feedback
            && now >= due
        {
            self.copy_feedback = None;
            changed = true;
        }
        if let CaretBlink::Blinking { idle_at } = self.caret_blink
            && now >= idle_at
        {
            self.caret_blink = CaretBlink::Steady;
            changed = true;
        }
        changed
    }
}
