//! Inline Find bar actions and latest-wins background search.

use std::sync::Arc;

use rune::Tx;

use crate::model::find_matches;

use super::LettersState;

/// Completed background search result landed by `LettersState::find_results`.
pub struct FindOutcome {
    pub tab_id: u64,
    pub tab_rev: u64,
    pub query: String,
    pub matches: Vec<(usize, usize)>,
    pub prefer_offset: Option<usize>,
    pub apply_selection: bool,
}

impl LettersState {
    /// Attaches the window waker from `AppSpec::setup`, enabling debounced off-thread Find.
    pub fn set_find_waker(&mut self, waker: rune::Waker) {
        self.find_results.set_waker(waker);
        self.find_async = true;
    }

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
        let caret = self.active_tab().edit.focus;
        self.schedule_find(Some(caret), true, tx);
        self.poke_caret_blink(tx);
        tx.focus_when_shown("find-input", false);
    }

    pub fn close_find(&mut self, tx: &mut Tx) {
        if !self.find.open {
            return;
        }
        self.find.open = false;
        self.find_results.cancel();
        self.find_text_cache = None;
        self.focus_active_editor(tx);
    }

    pub fn on_find_query_changed(&mut self, tx: &mut Tx) {
        let edit = &self.active_tab().edit;
        let caret = edit.anchor.min(edit.focus);
        self.schedule_find(Some(caret), true, tx);
        self.poke_caret_blink(tx);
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

    pub(super) fn apply_find_selection(&mut self, (start, end): (usize, usize), tx: &mut Tx) {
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

    pub(super) fn refresh_find_after_tab_switch(&mut self, tx: &mut Tx) {
        if self.find.open {
            self.schedule_find(Some(0), false, tx);
        }
    }

    pub(super) fn schedule_find(
        &mut self,
        prefer_offset: Option<usize>,
        apply_selection: bool,
        tx: &mut Tx,
    ) {
        if !self.find.open {
            return;
        }
        if self.find.query.text.is_empty() {
            self.find_results.cancel();
            self.find.matches.clear();
            self.find.active = None;
            return;
        }
        if !self.find_async {
            self.recompute_find(prefer_offset);
            if apply_selection && let Some(range) = self.find.active_range() {
                self.apply_find_selection(range, tx);
            }
            return;
        }
        let tab = self.active_tab();
        let tab_id = tab.id;
        let tab_rev = tab.rev;
        let text_arc = match &self.find_text_cache {
            Some((id, rev, cached)) if *id == tab_id && *rev == tab_rev => Arc::clone(cached),
            _ => {
                let fresh: Arc<str> = Arc::from(tab.edit.text.as_str());
                self.find_text_cache = Some((tab_id, tab_rev, Arc::clone(&fresh)));
                fresh
            }
        };
        let query = self.find.query.text.clone();
        self.find_results.request(
            (
                tab_id,
                tab_rev,
                query,
                text_arc,
                prefer_offset,
                apply_selection,
            ),
            |(tab_id, tab_rev, query, text, prefer_offset, apply_selection)| {
                let matches = find_matches(&text, &query);
                FindOutcome {
                    tab_id,
                    tab_rev,
                    query,
                    matches,
                    prefer_offset,
                    apply_selection,
                }
            },
        );
    }

    /// Reruns Find synchronously over the active tab's text (borrowed, not copied).
    pub fn recompute_find(&mut self, prefer_offset: Option<usize>) {
        let tab = &self.tabs[self.active.min(self.tabs.len() - 1)];
        self.find.recompute(&tab.edit.text, prefer_offset);
    }

    /// Applies any landed background Find result if it still matches the active tab and query.
    pub(super) fn drain_find_results(&mut self, tx: &mut Tx) -> bool {
        let Some(outcome) = self.find_results.take() else {
            return false;
        };
        if !self.find.open || self.find.query.text != outcome.query {
            return false;
        }
        let active = self.active_tab();
        if active.id != outcome.tab_id || active.rev != outcome.tab_rev {
            return false;
        }
        self.find
            .apply_matches(outcome.matches, outcome.prefer_offset);
        if outcome.apply_selection
            && let Some(range) = self.find.active_range()
        {
            self.apply_find_selection(range, tx);
        }
        true
    }
}
