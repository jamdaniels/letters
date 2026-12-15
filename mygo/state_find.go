package main

import (
	"strings"
	"time"
)

const findDebounce = 40 * time.Millisecond

// ToggleFind toggles the inline find bar.
func (a *AppState) ToggleFind() {
	if a.FindOpen.Peek() {
		a.CloseFind()
	} else {
		a.OpenFind()
	}
}

// OpenFind shows the inline find bar, pre-filling from a short single-line selection
// if present, schedules Find anchored at the editor selection/caret, and focuses the input.
func (a *AppState) OpenFind() {
	a.SettingsOpen.Set(false)

	preferOffset := 0
	if tab := a.ActiveTabPeek(); tab != nil && tab.editor != nil {
		start, end := tab.editor.TextSelection()
		if start > end {
			start, end = end, start
		}
		if start > 0 {
			preferOffset = start
		}
		bufLen := tab.Buf.Len()
		if start >= 0 && start < end && end <= bufLen {
			selected := tab.Buf.Slice(start, end)
			if selected != "" && !strings.ContainsAny(selected, "\n\r") && len(selected) <= 120 {
				a.FindQuery.Set(selected)
			}
		}
	}

	a.FindOpen.Set(true)
	a.scheduleFind(preferOffset, true)

	if a.findInput != nil {
		qLen := len([]rune(a.FindQuery.Peek()))
		a.findInput.SetTextSelection(0, qLen)
		a.findInput.Focus()
	}
}

// CloseFind hides the inline find bar, cancels pending search work, clears matches,
// and restores focus to the active editor.
func (a *AppState) CloseFind() {
	a.cancelFind()
	if a.FindOpen.Peek() {
		a.FindOpen.Set(false)
	}
	a.FindMatches.Set(nil)
	a.FindIndex.Set(0)
	a.FocusActiveEditor()
}

// OnFindQueryChanged reschedules Find anchored at the editor selection start with reveal.
func (a *AppState) OnFindQueryChanged() {
	preferOffset := 0
	if tab := a.ActiveTabPeek(); tab != nil && tab.editor != nil {
		start, end := tab.editor.TextSelection()
		if start > end {
			start = end
		}
		if start > 0 {
			preferOffset = start
		}
	}
	a.scheduleFind(preferOffset, true)
}

// StepFind opens Find if closed, or steps forward (+1) / backward (-1) across matches with wrap.
func (a *AppState) StepFind(delta int) {
	if !a.FindOpen.Peek() {
		a.OpenFind()
		return
	}
	matches := a.FindMatches.Peek()
	if len(matches) == 0 {
		a.FindIndex.Set(0)
		return
	}
	next := StepMatch(a.FindIndex.Peek(), len(matches), delta)
	a.FindIndex.Set(next)
	a.RevealMatch(matches[next])
}

// RevealMatch selects and scrolls the active tab's editor to m.
func (a *AppState) RevealMatch(m FindMatch) {
	tab := a.ActiveTabPeek()
	if tab == nil || tab.editor == nil {
		return
	}
	tab.editor.SetTextSelection(m.Start, m.End)
}

func (a *AppState) cancelFind() {
	a.findMu.Lock()
	a.findGen++
	if a.findTimer != nil {
		a.findTimer.Stop()
		a.findTimer = nil
	}
	a.findMu.Unlock()
}

func (a *AppState) refreshFindAfterTabSwitch() {
	if a.FindOpen.Peek() {
		a.scheduleFind(0, false)
		return
	}
	a.cancelFind()
	if len(a.FindMatches.Peek()) > 0 {
		a.FindMatches.Set(nil)
	}
	if a.FindIndex.Peek() != 0 {
		a.FindIndex.Set(0)
	}
}

func (a *AppState) applyFindMatches(matches []FindMatch, preferOffset int, reveal bool) {
	var copyMatches []FindMatch
	if len(matches) > 0 {
		copyMatches = make([]FindMatch, len(matches))
		copy(copyMatches, matches)
	}
	a.FindMatches.Set(copyMatches)
	if len(copyMatches) == 0 {
		a.FindIndex.Set(0)
		return
	}
	idx := AnchorMatchIndex(copyMatches, preferOffset)
	a.FindIndex.Set(idx)
	if reveal {
		a.RevealMatch(copyMatches[idx])
	}
}

func (a *AppState) scheduleFind(preferOffset int, reveal bool) {
	if !a.FindOpen.Peek() {
		a.cancelFind()
		a.FindMatches.Set(nil)
		a.FindIndex.Set(0)
		return
	}
	query := a.FindQuery.Peek()
	tab := a.ActiveTabPeek()
	if query == "" || tab == nil {
		a.cancelFind()
		a.FindMatches.Set(nil)
		a.FindIndex.Set(0)
		return
	}

	if a.postUI == nil {
		a.cancelFind()
		matches := FindMatches(tab.Buf.String(), query)
		a.applyFindMatches(matches, preferOffset, reveal)
		return
	}

	tabID := tab.ID
	snap := tab.Buf.Snapshot()
	snapVer := snap.Version()

	a.findMu.Lock()
	a.findGen++
	gen := a.findGen
	if a.findTimer != nil {
		a.findTimer.Stop()
	}
	a.findTimer = time.AfterFunc(findDebounce, func() {
		a.findMu.Lock()
		stale := gen != a.findGen
		a.findMu.Unlock()
		if stale {
			return
		}

		matches := FindMatches(snap.String(), query)

		a.findMu.Lock()
		stale = gen != a.findGen
		a.findMu.Unlock()
		if stale {
			return
		}

		a.post(func() {
			a.findMu.Lock()
			current := a.findGen
			a.findMu.Unlock()
			if gen != current || !a.FindOpen.Peek() || a.FindQuery.Peek() != query {
				return
			}
			active := a.ActiveTabPeek()
			if active == nil || active.ID != tabID || active.Buf.Version() != snapVer {
				return
			}
			a.applyFindMatches(matches, preferOffset, reveal)
		})
	})
	a.findMu.Unlock()
}
