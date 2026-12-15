package main

import (
	"path/filepath"

	"github.com/egoist/mygo/ui"
)

func (a *AppState) newUntitledTab() *Tab {
	a.nextTabID++
	return &Tab{
		ID:         a.nextTabID,
		Title:      ui.NewSignal(DefaultTitle),
		FilePath:   ui.NewSignal(""),
		Dirty:      ui.NewSignal(false),
		LastEdited: ui.NewSignal(int64(0)),
		Buf:        ui.NewTextBuffer(""),
		encoding:   EncodingUTF8,
		renaming:   ui.NewSignal(false),
	}
}

func (a *AppState) newTabFromDocument(cleanPath string, doc Document) *Tab {
	a.nextTabID++
	fp := FingerprintString(doc.Text)
	return &Tab{
		ID:           a.nextTabID,
		Title:        ui.NewSignal(SanitizeTabTitle(filepath.Base(cleanPath))),
		FilePath:     ui.NewSignal(cleanPath),
		Dirty:        ui.NewSignal(false),
		LastEdited:   ui.NewSignal(versionUnixSeconds(doc.Version)),
		Buf:          ui.NewTextBuffer(doc.Text),
		diskHash:     &fp,
		deferredLoad: false,
		encoding:     NormalizeEncoding(doc.Encoding),
		diskVersion:  cloneVersion(doc.Version),
		renaming:     ui.NewSignal(false),
	}
}

func (a *AppState) newTabFromClosedScratchpad(st SessionTab) *Tab {
	a.nextTabID++
	return &Tab{
		ID:           a.nextTabID,
		Title:        ui.NewSignal(SanitizeTabTitle(st.Title)),
		FilePath:     ui.NewSignal(""),
		Dirty:        ui.NewSignal(false),
		LastEdited:   ui.NewSignal(st.LastEdited),
		Buf:          ui.NewTextBuffer(st.Content),
		deferredLoad: false,
		encoding:     EncodingUTF8,
		renaming:     ui.NewSignal(false),
	}
}

func (a *AppState) commitOtherRenames(exceptID int) {
	for _, t := range a.Tabs.Peek() {
		if t.ID != exceptID && t.renaming.Peek() {
			t.renaming.Set(false)
		}
	}
}

func (a *AppState) insertTab(tab *Tab, index int) {
	prevActive := a.ActiveTabPeek()
	a.commitOtherRenames(0)
	if prevActive != nil && a.disk != nil {
		prevActive.evictCleanContent()
	}

	prev := a.Tabs.Peek()
	if index < 0 {
		index = 0
	}
	if index > len(prev) {
		index = len(prev)
	}
	next := make([]*Tab, len(prev)+1)
	copy(next[:index], prev[:index])
	next[index] = tab
	copy(next[index+1:], prev[index:])

	a.lastActiveID = tab.ID
	a.Tabs.Set(next)
	a.ActiveIndex.Set(index)
	a.loadDeferredTab(tab)
	a.refreshFindAfterTabSwitch()
	a.ScrollActiveTabIntoView()
	a.ScheduleSave()
}

// NewTab creates a fresh empty Untitled tab, activates it, and schedules a session save.
func (a *AppState) NewTab() *Tab {
	tab := a.newUntitledTab()
	a.insertTab(tab, len(a.Tabs.Peek()))
	return tab
}

// SelectTabIndex activates the tab at 0-based index idx.
func (a *AppState) SelectTabIndex(idx int) {
	tabs := a.Tabs.Peek()
	if idx < 0 || idx >= len(tabs) {
		return
	}
	target := tabs[idx]

	a.commitOtherRenames(target.ID)
	if target.renaming.Peek() {
		return
	}

	prev := a.ActiveTabPeek()
	if prev == nil || prev.ID != a.lastActiveID {
		if byLast := a.TabByID(a.lastActiveID); byLast != nil {
			prev = byLast
		}
	}
	if prev != nil && prev.ID != target.ID && a.disk != nil {
		prev.evictCleanContent()
	}

	a.lastActiveID = target.ID
	a.ActiveIndex.Set(idx)
	a.loadDeferredTab(target)
	a.refreshFindAfterTabSwitch()
	a.ScrollActiveTabIntoView()
	a.ScheduleSave()
}

// OnTabsSelectedFromUI reconciles state when ui.TabsBase updates ActiveIndex directly
// (via click, keyboard arrow navigation, or drag/drop).
func (a *AppState) OnTabsSelectedFromUI() {
	tabs := a.Tabs.Peek()
	if len(tabs) == 0 {
		return
	}
	rawIdx := a.ActiveIndex.Peek()
	idx := clampTabIndex(rawIdx, len(tabs))
	if idx != rawIdx {
		a.ActiveIndex.Set(idx)
	}
	cur := tabs[idx]
	if cur.ID == a.lastActiveID {
		return
	}

	prev := a.TabByID(a.lastActiveID)
	a.commitOtherRenames(cur.ID)
	if prev != nil && prev.ID != cur.ID && a.disk != nil {
		prev.evictCleanContent()
	}

	a.lastActiveID = cur.ID
	a.loadDeferredTab(cur)
	a.refreshFindAfterTabSwitch()
	a.ScrollActiveTabIntoView()
	a.ScheduleSave()
	if !cur.renaming.Peek() {
		a.FocusActiveEditor()
	}
}

// SwitchTab activates the tab with id if it exists.
func (a *AppState) SwitchTab(id int) {
	idx := a.TabIndexByID(id)
	if idx < 0 {
		return
	}
	if a.ActiveTabIDPeek() == id && a.lastActiveID == id {
		return
	}
	a.SelectTabIndex(idx)
}

// SwitchTabIndex activates the 0-based tab index; when nineIsLast is true, index 8 selects the last tab.
func (a *AppState) SwitchTabIndex(idx int, nineIsLast bool) {
	tabs := a.Tabs.Peek()
	if len(tabs) == 0 {
		return
	}
	if nineIsLast && idx == 8 {
		idx = len(tabs) - 1
	}
	if idx < 0 || idx >= len(tabs) {
		return
	}
	a.SelectTabIndex(idx)
}

// CycleTab switches forward (+1) or backward (-1) across tabs with wrap-around.
func (a *AppState) CycleTab(delta int) {
	tabs := a.Tabs.Peek()
	if len(tabs) <= 1 {
		return
	}
	cur := clampTabIndex(a.ActiveIndex.Peek(), len(tabs))
	next := (cur + delta) % len(tabs)
	if next < 0 {
		next += len(tabs)
	}
	a.SelectTabIndex(next)
}

// ReorderTab moves the tab at index from to before index to (matching ui.TabsParts.Reorder).
func (a *AppState) ReorderTab(from, to int) {
	tabs := a.Tabs.Peek()
	if from < 0 || from >= len(tabs) || to < 0 || to > len(tabs) {
		return
	}
	if to == from || to == from+1 {
		return
	}

	activeID := a.ActiveTabIDPeek()
	moved := ui.MoveItems(tabs, []int{from}, to)
	newActive := 0
	for i, t := range moved {
		if t.ID == activeID {
			newActive = i
			break
		}
	}

	a.lastActiveID = moved[newActive].ID
	a.Tabs.Set(moved)
	a.ActiveIndex.Set(newActive)
	a.ScrollActiveTabIntoView()
	a.ScheduleSave()
}

// StartRename enters inline rename mode for the tab with id, activating it first if needed.
func (a *AppState) StartRename(id int) {
	idx := a.TabIndexByID(id)
	if idx < 0 {
		return
	}
	if a.ActiveIndex.Peek() != idx {
		a.SelectTabIndex(idx)
	}
	if tab := a.TabByID(id); tab != nil {
		tab.renaming.Set(true)
	}
}

// StartRenameActive enters inline rename mode for the currently active tab.
func (a *AppState) StartRenameActive() {
	if tab := a.ActiveTabPeek(); tab != nil {
		a.StartRename(tab.ID)
	}
}

// RenameTab updates the tab title after trimming whitespace.
func (a *AppState) RenameTab(id int, title string) {
	tab := a.TabByID(id)
	if tab == nil {
		return
	}
	clean := SanitizeTabTitle(title)
	if tab.Title.Peek() != clean {
		tab.Title.Set(clean)
		a.ScheduleSave()
	}
}

// CommitRename saves the sanitized draft title, exits rename mode, and refocuses the active editor.
func (a *AppState) CommitRename(id int, draft string) {
	tab := a.TabByID(id)
	if tab == nil || !tab.renaming.Peek() {
		return
	}
	a.RenameTab(id, draft)
	tab.renaming.Set(false)
	a.FocusActiveEditor()
}

// CancelRename exits rename mode without changing the title and refocuses the active editor.
func (a *AppState) CancelRename(id int) {
	tab := a.TabByID(id)
	if tab == nil {
		return
	}
	if tab.renaming.Peek() {
		tab.renaming.Set(false)
	}
	a.FocusActiveEditor()
}

// CloseTab closes the tab with id. Disk-backed tabs with unsaved edits ask to save first;
// when confirmDialog is nil (headless tests), closing a dirty tab is cancelled safely.
func (a *AppState) CloseTab(id int) {
	tab := a.TabByID(id)
	if tab == nil {
		return
	}
	if tab.Dirty.Peek() {
		if a.confirmDialog == nil {
			return
		}
		title := tab.Title.Peek()
		a.confirmDialog(
			"Save changes to “"+title+"”?",
			"Your changes will be lost if you don’t save them.",
			[]string{"Save", "Cancel", "Don’t Save"},
			0,
			1,
			[]int{2},
			func(btn int) {
				switch btn {
				case 0:
					a.saveTab(id, true)
				case 2:
					a.removeTabs([]int{id})
				}
			},
		)
		return
	}
	a.removeTabs([]int{id})
}

// CloseActiveTab closes the currently active tab.
func (a *AppState) CloseActiveTab() {
	if tab := a.ActiveTabPeek(); tab != nil {
		a.CloseTab(tab.ID)
	}
}

// CloseOtherTabs closes all tabs other than keepID. Prompts sequentially for any dirty tabs;
// Cancel aborts closing any tabs.
func (a *AppState) CloseOtherTabs(keepID int) {
	tabs := a.Tabs.Peek()
	if len(tabs) <= 1 || a.TabIndexByID(keepID) < 0 {
		return
	}

	others := make([]int, 0, len(tabs)-1)
	for _, t := range tabs {
		if t.ID != keepID {
			others = append(others, t.ID)
		}
	}

	var toSave, toClose []int
	var step func(i int)
	step = func(i int) {
		for i < len(others) {
			id := others[i]
			i++
			tab := a.TabByID(id)
			if tab == nil {
				continue
			}
			if !tab.Dirty.Peek() {
				toClose = append(toClose, id)
				continue
			}
			if a.confirmDialog == nil {
				return
			}
			title := tab.Title.Peek()
			nextIdx := i
			a.confirmDialog(
				"Save changes to “"+title+"”?",
				"Your changes will be lost if you don’t save them.",
				[]string{"Save", "Cancel", "Don’t Save"},
				0,
				1,
				[]int{2},
				func(btn int) {
					switch btn {
					case 0:
						toSave = append(toSave, id)
						step(nextIdx)
					case 2:
						toClose = append(toClose, id)
						step(nextIdx)
					}
				},
			)
			return
		}

		if keepIdx := a.TabIndexByID(keepID); keepIdx >= 0 && a.ActiveIndex.Peek() != keepIdx {
			a.SelectTabIndex(keepIdx)
		}
		if len(toClose) > 0 {
			a.removeTabs(toClose)
		}
		for _, id := range toSave {
			a.saveTab(id, true)
		}
	}

	step(0)
}

// removeTabs removes the specified tabs without prompting, pushing them into recently closed history.
// Closing the last tab leaves a fresh empty Untitled tab so the window always stays usable.
func (a *AppState) removeTabs(ids []int) {
	if len(ids) == 0 {
		return
	}
	tabs := a.Tabs.Peek()
	if len(tabs) == 0 {
		return
	}

	drop := make(map[int]bool, len(ids))
	for _, id := range ids {
		drop[id] = true
	}

	activeIdx := clampTabIndex(a.ActiveIndex.Peek(), len(tabs))
	activeID := tabs[activeIdx].ID
	removedBeforeActive := 0
	anyRemoved := false
	kept := make([]*Tab, 0, len(tabs))

	for i, t := range tabs {
		if drop[t.ID] {
			anyRemoved = true
			if t.renaming.Peek() {
				t.renaming.Set(false)
			}
			if a.CopyFeedbackTabID.Peek() == t.ID {
				a.clearCopyFeedback()
			}
			fp := t.FilePath.Peek()
			content := ""
			if fp == "" {
				content = t.Buf.String()
			}
			a.closed = PushClosedTab(a.closed, SessionTab{
				ID:         t.ID,
				Title:      t.Title.Peek(),
				Content:    content,
				FilePath:   fp,
				LastEdited: t.LastEdited.Peek(),
				Encoding:   NormalizeEncoding(t.encoding),
			}, i)
			if i < activeIdx {
				removedBeforeActive++
			}
		} else {
			kept = append(kept, t)
		}
	}

	if !anyRemoved {
		return
	}
	if len(kept) == 0 {
		kept = []*Tab{a.newUntitledTab()}
	}

	newActiveIdx := -1
	for i, t := range kept {
		if t.ID == activeID {
			newActiveIdx = i
			break
		}
	}
	if newActiveIdx < 0 {
		newActiveIdx = activeIdx - removedBeforeActive
		if newActiveIdx < 0 {
			newActiveIdx = 0
		}
		if newActiveIdx >= len(kept) {
			newActiveIdx = len(kept) - 1
		}
	}

	a.lastActiveID = kept[newActiveIdx].ID
	a.Tabs.Set(kept)
	a.ActiveIndex.Set(newActiveIdx)
	a.loadDeferredTab(kept[newActiveIdx])
	a.refreshFindAfterTabSwitch()
	a.ScrollActiveTabIntoView()
	a.FocusActiveEditor()
	a.ScheduleSave()
}

// ReopenClosedTab restores the most recently closed tab at its former position.
func (a *AppState) ReopenClosedTab() {
	if len(a.closed) == 0 {
		return
	}
	entry := a.closed[len(a.closed)-1]
	a.closed = a.closed[:len(a.closed)-1]
	a.ScheduleSave()

	if entry.Tab.FilePath == "" {
		tab := a.newTabFromClosedScratchpad(entry.Tab)
		a.insertTab(tab, min(entry.Index, len(a.Tabs.Peek())))
		a.FocusActiveEditor()
		return
	}

	cleanPath := filepath.Clean(entry.Tab.FilePath)
	if idx := a.tabIndexForPath(cleanPath); idx >= 0 {
		a.SelectTabIndex(idx)
		a.FocusActiveEditor()
		return
	}

	type reopenResult struct {
		doc Document
		err error
	}
	runIO(a, func() reopenResult {
		doc, err := ReadDocument(cleanPath)
		return reopenResult{doc: doc, err: err}
	}, func(res reopenResult) {
		if res.err != nil {
			a.SetNotice(res.err.Error(), true)
			return
		}
		if idx := a.tabIndexForPath(cleanPath); idx >= 0 {
			a.SelectTabIndex(idx)
			a.FocusActiveEditor()
			return
		}
		tab := a.newTabFromDocument(cleanPath, res.doc)
		a.insertTab(tab, min(entry.Index, len(a.Tabs.Peek())))
		a.FocusActiveEditor()
	})
}
