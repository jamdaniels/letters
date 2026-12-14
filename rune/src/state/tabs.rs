//! Tab lifecycle, selection, closing, reopening, live drag-to-reorder, and inline renaming.

use rune::{Drag, MessageButton, MessageDialog, Phase, TextEdit, Tx};

use crate::model::Tab;
use crate::session::read_document;

use super::LettersState;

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
    /// Horizontal visual offset (in points) for displaced sibling tabs during an active reorder
    /// drag. The dragged tab itself is positioned via `LettersState::tab_drag_offset` (`Live`).
    pub fn visual_shift(&self, index: usize) -> f32 {
        if !self.active || index == self.from {
            return 0.0;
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

enum SaveChoice {
    Save,
    Discard,
    Cancel,
}

/// Asks whether to save a dirty tab before closing it. Headless runs can't ask: they cancel.
fn ask_to_save(title: &str) -> SaveChoice {
    let answer = MessageDialog::warning(format!("Save changes to “{title}”?"))
        .detail("Your changes will be lost if you don’t save them.")
        .button(MessageButton::default_action("Save"))
        .button(MessageButton::cancel("Cancel"))
        .button(MessageButton::destructive("Don’t Save"))
        .show();
    match answer {
        Some(0) => SaveChoice::Save,
        Some(2) => SaveChoice::Discard,
        _ => SaveChoice::Cancel,
    }
}

impl LettersState {
    pub fn tab_index(&self, tab_id: u64) -> Option<usize> {
        self.tabs.iter().position(|t| t.id == tab_id)
    }

    pub fn tab_by_id(&self, tab_id: u64) -> Option<&Tab> {
        self.tabs.iter().find(|t| t.id == tab_id)
    }

    pub fn tab_by_id_mut(&mut self, tab_id: u64) -> Option<&mut Tab> {
        self.tabs.iter_mut().find(|t| t.id == tab_id)
    }

    pub(super) fn alloc_tab_id(&mut self) -> u64 {
        let id = self.next_tab_id;
        self.next_tab_id += 1;
        id
    }

    pub fn new_tab(&mut self, tx: &mut Tx) {
        let id = self.alloc_tab_id();
        self.insert_tab(Tab::new_untitled(id), self.tabs.len(), tx);
    }

    /// Closes a tab. A tab with unsaved edits to its file asks to save first.
    pub fn close_tab(&mut self, index: usize, tx: &mut Tx) {
        let Some(tab) = self.tabs.get(index) else {
            return;
        };
        let id = tab.id;
        if tab.dirty {
            match ask_to_save(&tab.title) {
                SaveChoice::Save => return self.save_tab(id, true, tx),
                SaveChoice::Discard => {}
                SaveChoice::Cancel => return,
            }
        }
        self.remove_tabs(&[id], tx);
    }

    pub fn close_tab_by_id(&mut self, tab_id: u64, tx: &mut Tx) {
        if let Some(idx) = self.tab_index(tab_id) {
            self.close_tab(idx, tx);
        }
    }

    pub fn close_active_tab(&mut self, tx: &mut Tx) {
        self.close_tab(self.active, tx);
    }

    /// Asks about every other tab with unsaved edits first; Cancel keeps them all open.
    pub fn close_other_tabs(&mut self, keep_index: usize, tx: &mut Tx) {
        if keep_index >= self.tabs.len() || self.tabs.len() <= 1 {
            return;
        }
        let keep_id = self.tabs[keep_index].id;
        let (mut to_save, mut to_close) = (Vec::new(), Vec::new());
        for tab in self.tabs.iter().filter(|t| t.id != keep_id) {
            if !tab.dirty {
                to_close.push(tab.id);
                continue;
            }
            match ask_to_save(&tab.title) {
                SaveChoice::Save => to_save.push(tab.id),
                SaveChoice::Discard => to_close.push(tab.id),
                SaveChoice::Cancel => return,
            }
        }
        if self.active != keep_index {
            self.active = keep_index;
            self.bump_tab_bar();
        }
        self.remove_tabs(&to_close, tx);
        for id in to_save {
            self.save_tab(id, true, tx);
        }
    }

    pub fn close_other_tabs_by_id(&mut self, keep_id: u64, tx: &mut Tx) {
        if let Some(idx) = self.tab_index(keep_id) {
            self.close_other_tabs(idx, tx);
        }
    }

    /// Removes tabs without asking, keeping them in the closed-tab history. The last tab closed
    /// leaves a fresh empty Untitled tab so the window stays usable.
    pub(super) fn remove_tabs(&mut self, ids: &[u64], tx: &mut Tx) {
        if ids.is_empty() {
            return;
        }
        self.tab_drag = None;
        self.tab_drag_offset.set([0.0, 0.0]);
        if self
            .renaming
            .as_ref()
            .is_some_and(|r| ids.contains(&r.tab_id))
        {
            self.renaming = None;
        }
        if self
            .find_text_cache
            .as_ref()
            .is_some_and(|(id, _, _)| ids.contains(id))
        {
            self.find_text_cache = None;
        }
        let active = self.active.min(self.tabs.len() - 1);
        let active_id = self.tabs[active].id;
        let mut removed_before_active = 0;
        let mut kept = Vec::with_capacity(self.tabs.len());
        for (i, tab) in std::mem::take(&mut self.tabs).into_iter().enumerate() {
            if ids.contains(&tab.id) {
                self.closed.push(&tab, i);
                removed_before_active += usize::from(i < active);
            } else {
                kept.push(tab);
            }
        }
        self.tabs = kept;
        if self.tabs.is_empty() {
            let id = self.alloc_tab_id();
            self.tabs.push(Tab::new_untitled(id));
        }
        // The closed active tab hands over to its right neighbour (or the new last tab).
        self.active = self
            .tab_index(active_id)
            .unwrap_or_else(|| (active - removed_before_active).min(self.tabs.len() - 1));
        self.bump_tab_bar();
        self.show_active_tab(tx);
    }

    /// After the active tab changed: deferred load, find, title, focus, caret blink and scroll
    /// follow it.
    pub(super) fn show_active_tab(&mut self, tx: &mut Tx) {
        let active_id = self.active_tab().id;
        self.follow_active_tab(tx);
        self.focus_active_editor(tx);
        self.poke_caret_blink(tx);
        tx.scroll_into_view(format!("tab-{active_id}"));
        self.schedule_autosave(tx);
    }

    /// Loads a deferred tab's text and moves Find and the window title to the active tab.
    fn follow_active_tab(&mut self, tx: &mut Tx) {
        self.load_deferred_tab(self.active_tab().id, tx);
        self.refresh_find_after_tab_switch(tx);
        self.sync_window_title(tx);
    }

    pub(super) fn insert_tab(&mut self, tab: Tab, index: usize, tx: &mut Tx) {
        self.commit_rename(tx);
        self.tab_drag = None;
        self.tab_drag_offset.set([0.0, 0.0]);
        let index = index.min(self.tabs.len());
        self.tabs.insert(index, tab);
        self.active = index;
        self.bump_tab_bar();
        self.show_active_tab(tx);
    }

    /// Reopens the most recently closed tab where it was: a scratchpad with its text, a file
    /// read again from disk.
    pub fn reopen_closed_tab(&mut self, tx: &mut Tx) {
        let Some(entry) = self.closed.pop() else {
            return;
        };
        self.schedule_autosave(tx);
        let Some(path) = entry.tab.file_path.clone() else {
            let id = self.alloc_tab_id();
            return self.insert_tab(entry.tab.into_tab(id), entry.index, tx);
        };
        if let Some(idx) = self.tab_index_for_path(&path) {
            return self.select_tab(idx, tx);
        }
        let read_path = path.clone();
        self.run_io(
            tx,
            move || read_document(&read_path),
            move |s, doc, tx| {
                match doc {
                    Ok(doc) => match s.tab_index_for_path(&path) {
                        Some(idx) => s.select_tab(idx, tx),
                        None => {
                            let id = s.alloc_tab_id();
                            s.insert_tab(Tab::from_document(id, path, doc), entry.index, tx);
                        }
                    },
                    Err(err) => s.set_notice(err, true, tx),
                }
                true
            },
        );
    }

    /// Switches `self.active` to `index`, evicting large clean content from the previous tab.
    fn switch_active_index(&mut self, index: usize) {
        let prev = self.active;
        self.active = index;
        if prev != index {
            if self.disk.is_some() && prev < self.tabs.len() {
                self.tabs[prev].evict_clean_content();
            }
            self.bump_tab_bar();
        }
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
        self.switch_active_index(index);
        self.show_active_tab(tx);
    }

    pub fn select_tab_by_id(&mut self, tab_id: u64, tx: &mut Tx) {
        if let Some(idx) = self.tab_index(tab_id) {
            self.select_tab(idx, tx);
        }
    }

    pub fn reorder_tab(&mut self, from: usize, to: usize, tx: &mut Tx) {
        if from == to || from >= self.tabs.len() || to >= self.tabs.len() {
            return;
        }
        let active_id = self.active_tab().id;
        let moved = self.tabs.remove(from);
        let moved_id = moved.id;
        self.tabs.insert(to, moved);
        self.active = self.tab_index(active_id).unwrap_or(0);
        self.bump_tab_bar();
        tx.scroll_into_view(format!("tab-{moved_id}"));
        self.schedule_autosave(tx);
    }

    pub fn handle_tab_drag(&mut self, tab_id: u64, d: &mut Drag, tx: &mut Tx) {
        match d.phase {
            Phase::Down => self.start_tab_drag(tab_id, d, tx),
            Phase::Move => self.move_tab_drag(tab_id, d, tx),
            Phase::Up => {
                self.tab_drag_offset.set([0.0, 0.0]);
                let Some(drag) = self.tab_drag.take() else {
                    return;
                };
                if drag.tab_id != tab_id || !drag.active {
                    return;
                }
                self.swallow_tab_click_id = Some(tab_id);
                // Land the drop in place: without this the reorder commit animates the
                // dropped tab's layout from its old slot to the new one.
                tx.instant();
                if !d.cancelled() && drag.from != drag.to {
                    self.reorder_tab(drag.from, drag.to, tx);
                }
                self.bump_tab_bar();
            }
        }
    }

    fn start_tab_drag(&mut self, tab_id: u64, d: &Drag, tx: &mut Tx) {
        self.swallow_tab_click_id = None;
        self.tab_drag_offset.set([0.0, 0.0]);
        let Some(from) = self.tab_index(tab_id) else {
            self.tab_drag = None;
            return;
        };
        if self.renaming.as_ref().is_some_and(|r| r.tab_id == tab_id) {
            return;
        }
        let wx = d.window_point()[0];
        let tab_ids: Vec<u64> = self.tabs.iter().map(|t| t.id).collect();
        let strip = self.tab_strip_rect.get();
        let strip_x = (strip[2] > 0.0).then_some(strip[0]);
        self.tab_drag = Some(TabDragState {
            tab_id,
            from,
            to: from,
            delta_x: 0.0,
            active: false,
            start_window_x: wx,
            last_window_x: wx,
            start_strip_x: strip_x,
            cur_strip_x: strip_x,
            widths: vec![d.w.max(48.0); tab_ids.len()],
        });
        if strip_x.is_none() {
            tx.read_layout("tab-strip-inner", move |s: &mut LettersState, rect, _| {
                if let (Some(drag), Some(rect)) = (s.tab_drag.as_mut(), rect)
                    && drag.tab_id == tab_id
                {
                    drag.start_strip_x = Some(rect[0]);
                    drag.cur_strip_x = Some(rect[0]);
                }
            });
        }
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

    fn move_tab_drag(&mut self, tab_id: u64, d: &Drag, tx: &mut Tx) {
        let strip = self.tab_strip_rect.get();
        let Some(drag) = self.tab_drag.as_mut() else {
            return;
        };
        if drag.tab_id != tab_id {
            return;
        }
        if strip[2] > 0.0 {
            if drag.start_strip_x.is_none() {
                drag.start_strip_x = Some(strip[0]);
            }
            drag.cur_strip_x = Some(strip[0]);
        }
        let (was_active, prev_to) = (drag.active, drag.to);
        drag.last_window_x = d.window_point()[0];
        drag.recompute();
        let (now_active, now_to, drag_from, delta_x) =
            (drag.active, drag.to, drag.from, drag.delta_x);
        self.tab_drag_offset
            .set([if now_active { delta_x } else { 0.0 }, 0.0]);

        if !was_active && now_active {
            self.commit_rename(tx);
            if self.active != drag_from && drag_from < self.tabs.len() {
                self.switch_active_index(drag_from);
                self.follow_active_tab(tx);
            }
            self.bump_tab_bar();
        } else if now_active && now_to != prev_to {
            self.bump_tab_bar();
        } else {
            tx.live_only();
        }
    }

    pub fn cycle_tab(&mut self, forward: bool, tx: &mut Tx) {
        let len = self.tabs.len();
        if len <= 1 {
            return;
        }
        let next = if forward {
            (self.active + 1) % len
        } else {
            (self.active + len - 1) % len
        };
        self.select_tab(next, tx);
    }

    pub fn start_rename(&mut self, tab_id: u64, tx: &mut Tx) {
        let Some(pos) = self.tab_index(tab_id) else {
            return;
        };
        self.active = pos;
        let mut edit = TextEdit::new(self.tabs[pos].title.clone());
        edit.anchor = 0;
        edit.focus = edit.text.len();
        self.renaming = Some(RenameState { tab_id, edit });
        self.bump_tab_bar();
        tx.focus_when_shown("tab-rename-input", false);
    }

    pub fn on_rename_changed(&mut self) {
        self.bump_tab_bar();
    }

    pub fn commit_rename(&mut self, tx: &mut Tx) {
        let Some(rename) = self.renaming.take() else {
            return;
        };
        let trimmed = rename.edit.text.trim();
        if !trimmed.is_empty() {
            if let Some(tab) = self.tab_by_id_mut(rename.tab_id) {
                tab.title = trimmed.to_owned();
            }
            self.sync_window_title(tx);
            self.schedule_autosave(tx);
        }
        self.bump_tab_bar();
        self.focus_active_editor(tx);
    }

    pub fn cancel_rename(&mut self, tx: &mut Tx) {
        if self.renaming.take().is_some() {
            self.bump_tab_bar();
            self.focus_active_editor(tx);
        }
    }

    pub fn rename_active_tab(&mut self, tx: &mut Tx) {
        self.start_rename(self.active_tab().id, tx);
    }
}
