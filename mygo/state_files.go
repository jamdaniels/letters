package main

import (
	"path/filepath"
	"strings"
)

func (a *AppState) tabIndexForPath(path string) int {
	clean := filepath.Clean(path)
	for i, t := range a.Tabs.Peek() {
		if p := t.FilePath.Peek(); p != "" && filepath.Clean(p) == clean {
			return i
		}
	}
	return -1
}

// MarkTabEdited records a user edit on tab.
// Safety rule: NEVER writes to tab.FilePath on disk; updates LastEdited & Dirty
// and schedules a debounced backup to session storage.
func (a *AppState) MarkTabEdited(tab *Tab) {
	if tab == nil {
		return
	}
	tab.deferredLoad = false
	tab.LastEdited.Set(a.Now().Unix())
	if a.CopyFeedbackTabID.Peek() == tab.ID {
		a.clearCopyFeedback()
	}
	tab.SyncDirty()
	if a.FindOpen.Peek() && a.ActiveTabIDPeek() == tab.ID {
		caret := 0
		if tab.editor != nil {
			_, caret = tab.editor.TextSelection()
		}
		a.scheduleFind(caret, false)
	}
	a.ScheduleSave()
}

// OpenPaths opens each path in a tab (reading via DiskQueue when enabled).
// Already-open paths are switched to immediately and checked for changes on disk.
func (a *AppState) OpenPaths(paths []string) {
	if len(paths) == 0 {
		return
	}
	seen := make(map[string]bool, len(paths))
	toRead := make([]string, 0, len(paths))
	for _, p := range paths {
		if strings.TrimSpace(p) == "" {
			continue
		}
		clean := filepath.Clean(p)
		if idx := a.tabIndexForPath(clean); idx >= 0 {
			a.SelectTabIndex(idx)
		}
		if !seen[clean] {
			seen[clean] = true
			toRead = append(toRead, clean)
		}
	}
	if len(toRead) == 0 {
		return
	}
	runIO(a, func() []OpenFileResult {
		return ReadFilesForOpen(toRead)
	}, func(results []OpenFileResult) {
		for _, res := range results {
			a.finishOpen(res)
		}
	})
}

func (a *AppState) finishOpen(res OpenFileResult) {
	if res.Err != nil {
		a.SetNotice(res.Err.Error(), true)
		return
	}
	cleanPath := filepath.Clean(res.Path)
	if idx := a.tabIndexForPath(cleanPath); idx >= 0 {
		a.SelectTabIndex(idx)
		a.reconcileTab(a.Tabs.Peek()[idx], res.Doc)
		return
	}

	if active := a.ActiveTabPeek(); active != nil && active.IsBlankUntitled() {
		active.Buf.Set(res.Doc.Text)
		if active.editor != nil {
			active.editor.SetTextSelection(0, 0)
		}
		active.Title.Set(SanitizeTabTitle(filepath.Base(cleanPath)))
		active.FilePath.Set(cleanPath)
		active.Dirty.Set(false)
		active.LastEdited.Set(versionUnixSeconds(res.Doc.Version))
		fp := FingerprintString(res.Doc.Text)
		active.diskHash = &fp
		active.deferredLoad = false
		active.encoding = NormalizeEncoding(res.Doc.Encoding)
		active.diskVersion = cloneVersion(res.Doc.Version)
		a.refreshFindAfterTabSwitch()
		a.ScrollActiveTabIntoView()
		a.FocusActiveEditor()
		a.ScheduleSave()
		return
	}

	tab := a.newTabFromDocument(cleanPath, res.Doc)
	a.insertTab(tab, len(a.Tabs.Peek()))
	a.FocusActiveEditor()
}

// reconcileTab updates an already-open tab when its backing file is opened again,
// prompting before discarding unsaved edits.
func (a *AppState) reconcileTab(tab *Tab, doc Document) {
	if tab == nil {
		return
	}
	if tab.canApplyDeferred() {
		a.applyDeferredDoc(tab, doc)
		return
	}
	if FileVersionsEqual(doc.Version, tab.diskVersion) {
		return
	}
	if tab.Dirty.Peek() {
		if a.confirmDialog == nil {
			return
		}
		tabID := tab.ID
		title := tab.Title.Peek()
		a.confirmDialog(
			"“"+title+"” changed on disk",
			"Keep your edits or reload the file?",
			[]string{"Keep Edits", "Reload"},
			0,
			0,
			[]int{1},
			func(btn int) {
				if btn != 1 {
					return
				}
				if cur := a.TabByID(tabID); cur != nil {
					a.applyDocToTab(cur, doc)
				}
			},
		)
		return
	}
	a.applyDocToTab(tab, doc)
}

func (a *AppState) applyDeferredDoc(tab *Tab, doc Document) {
	tab.applyDeferredDoc(doc)
	if a.ActiveTabIDPeek() == tab.ID && a.FindOpen.Peek() {
		a.scheduleFind(0, false)
	}
}

func (a *AppState) applyDocToTab(tab *Tab, doc Document) {
	tab.applyDoc(doc)
	if a.ActiveTabIDPeek() == tab.ID && a.FindOpen.Peek() {
		caret := 0
		if tab.editor != nil {
			_, caret = tab.editor.TextSelection()
		}
		a.scheduleFind(caret, false)
	}
	a.ScheduleSave()
}

// OpenFileFromPath synchronously reads and opens a plain-text file from disk (helper for tests).
func (a *AppState) OpenFileFromPath(path string) error {
	cleanPath := filepath.Clean(path)
	if idx := a.tabIndexForPath(cleanPath); idx >= 0 {
		a.SelectTabIndex(idx)
		return nil
	}
	doc, err := ReadDocument(cleanPath)
	if err != nil {
		return err
	}
	a.finishOpen(OpenFileResult{Path: cleanPath, Doc: doc})
	return nil
}

// RequestOpenFile opens the native file open dialog if wired, starting in the active tab's folder.
func (a *AppState) RequestOpenFile() {
	if a.openFileDialog == nil {
		return
	}
	startDir := ""
	if tab := a.ActiveTabPeek(); tab != nil {
		startDir = tab.ParentDir()
	}
	a.openFileDialog(startDir)
}

// SaveActiveTab explicitly writes the active tab to its linked disk file,
// or triggers Save As for scratchpads.
func (a *AppState) SaveActiveTab() error {
	tab := a.ActiveTabPeek()
	if tab == nil {
		return nil
	}
	path := tab.FilePath.Peek()
	if path == "" {
		a.saveTabAs(tab.ID, false)
		return nil
	}
	return a.saveTabToPathInternal(tab, path, false, false)
}

// SaveAsActiveTab opens the native Save As dialog for the active tab.
func (a *AppState) SaveAsActiveTab() {
	if tab := a.ActiveTabPeek(); tab != nil {
		a.saveTabAs(tab.ID, false)
	}
}

// SaveTabByID explicitly saves the tab with id (or triggers Save As if unlinked).
func (a *AppState) SaveTabByID(id int) {
	a.saveTab(id, false)
}

func (a *AppState) saveTab(id int, thenClose bool) {
	tab := a.TabByID(id)
	if tab == nil {
		return
	}
	if path := tab.FilePath.Peek(); path != "" {
		_ = a.saveTabToPathInternal(tab, path, false, thenClose)
		return
	}
	a.saveTabAs(id, thenClose)
}

func (a *AppState) saveTabAs(id int, thenClose bool) {
	tab := a.TabByID(id)
	if tab == nil || a.saveFileDialog == nil {
		return
	}
	a.saveFileDialog(tab, tab.ParentDir(), thenClose)
}

// SaveTabToPath synchronously writes tab's current text to path (helper for tests).
func (a *AppState) SaveTabToPath(tab *Tab, path string) error {
	if tab == nil || strings.TrimSpace(path) == "" {
		return nil
	}
	cleanPath := filepath.Clean(path)
	snap := tab.Buf.Snapshot()
	writtenFP := FingerprintSnapshot(snap)
	ver, _, err := WriteDocument(cleanPath, snap.String(), NormalizeEncoding(tab.encoding), nil, true)
	if err != nil {
		return err
	}
	savedAt := versionUnixSeconds(ver)
	if savedAt == 0 {
		savedAt = a.Now().Unix()
	}
	tab.markSavedTo(cleanPath, writtenFP, ver, savedAt)
	a.ScheduleSave()
	return nil
}

// SaveTabToPathAsync writes tab's current snapshot to path via DiskQueue (or inline when disk is nil),
// performing optimistic conflict detection unless overwrite is true.
func (a *AppState) SaveTabToPathAsync(tab *Tab, path string, overwrite, thenClose bool) {
	_ = a.saveTabToPathInternal(tab, path, overwrite, thenClose)
}

func (a *AppState) saveTabToPathInternal(tab *Tab, path string, overwrite, thenClose bool) error {
	if tab == nil || strings.TrimSpace(path) == "" {
		return nil
	}
	cleanPath := filepath.Clean(path)
	tabID := tab.ID
	snap := tab.Buf.Snapshot()
	writtenFP := FingerprintSnapshot(snap)
	enc := NormalizeEncoding(tab.encoding)
	expected := cloneVersion(tab.diskVersion)

	type writeResult struct {
		ver     *FileVersion
		outcome WriteOutcome
		err     error
	}

	if a.disk == nil {
		ver, outcome, err := WriteDocument(cleanPath, snap.String(), enc, expected, overwrite)
		a.finishSave(tabID, cleanPath, writtenFP, ver, outcome, err, thenClose)
		return err
	}

	runIO(a, func() writeResult {
		ver, outcome, err := WriteDocument(cleanPath, snap.String(), enc, expected, overwrite)
		return writeResult{ver: ver, outcome: outcome, err: err}
	}, func(res writeResult) {
		a.finishSave(tabID, cleanPath, writtenFP, res.ver, res.outcome, res.err, thenClose)
	})
	return nil
}

func (a *AppState) finishSave(
	tabID int,
	cleanPath string,
	writtenFP ContentFingerprint,
	ver *FileVersion,
	outcome WriteOutcome,
	err error,
	thenClose bool,
) {
	if err != nil {
		a.SetNotice(err.Error(), true)
		return
	}
	if outcome == WriteConflict {
		a.resolveSaveConflict(tabID, thenClose)
		return
	}
	tab := a.TabByID(tabID)
	if tab == nil {
		return
	}
	savedAt := versionUnixSeconds(ver)
	if savedAt == 0 {
		savedAt = a.Now().Unix()
	}
	tab.markSavedTo(cleanPath, writtenFP, ver, savedAt)
	a.ScheduleSave()
	if thenClose && !tab.Dirty.Peek() {
		a.removeTabs([]int{tabID})
	}
}

func (a *AppState) resolveSaveConflict(tabID int, thenClose bool) {
	tab := a.TabByID(tabID)
	if tab == nil || a.confirmDialog == nil {
		return
	}
	title := tab.Title.Peek()
	a.confirmDialog(
		"“"+title+"” changed on disk",
		"It was changed by another app since you opened it.",
		[]string{"Save As…", "Reload", "Overwrite", "Cancel"},
		0,
		3,
		[]int{2},
		func(btn int) {
			cur := a.TabByID(tabID)
			if cur == nil {
				return
			}
			switch btn {
			case 0:
				a.saveTabAs(tabID, thenClose)
			case 1:
				a.ReloadTab(tabID)
			case 2:
				if p := cur.FilePath.Peek(); p != "" {
					a.SaveTabToPathAsync(cur, p, true, thenClose)
				}
			}
		},
	)
}

// ReloadTab re-reads the tab's linked file from disk and applies it to the tab.
func (a *AppState) ReloadTab(id int) {
	tab := a.TabByID(id)
	if tab == nil {
		return
	}
	path := tab.FilePath.Peek()
	if path == "" {
		return
	}
	type reloadResult struct {
		doc Document
		err error
	}
	runIO(a, func() reloadResult {
		doc, err := ReadDocument(path)
		return reloadResult{doc: doc, err: err}
	}, func(res reloadResult) {
		if res.err != nil {
			a.SetNotice(res.err.Error(), true)
			return
		}
		if cur := a.TabByID(id); cur != nil {
			a.applyDocToTab(cur, res.doc)
		}
	})
}

// loadDeferredTab asynchronously loads a deferred (unloaded or evicted) disk-backed tab when selected.
func (a *AppState) loadDeferredTab(tab *Tab) {
	if a.disk == nil || tab == nil || !tab.deferredLoad {
		return
	}
	path := tab.FilePath.Peek()
	if path == "" {
		return
	}
	tabID := tab.ID
	type deferredReadResult struct {
		doc *Document
		err error
	}
	runIO(a, func() deferredReadResult {
		doc, err := ReadDocumentIfExists(path)
		return deferredReadResult{doc: doc, err: err}
	}, func(res deferredReadResult) {
		cur := a.TabByID(tabID)
		if cur == nil {
			return
		}
		if res.err != nil {
			a.SetNotice(res.err.Error(), true)
			return
		}
		if res.doc == nil {
			if !cur.deferredLoad {
				return
			}
			cur.markFileMissing()
			a.ScheduleSave()
			return
		}
		if cur.canApplyDeferred() {
			a.applyDeferredDoc(cur, *res.doc)
		}
	})
}

// RefreshRestoredTabs reconciles restored disk-backed tabs on launch without pulling
// inactive large deferred bodies into RAM.
func (a *AppState) RefreshRestoredTabs() {
	type restoredDesc struct {
		id           int
		path         string
		version      *FileVersion
		dirty        bool
		deferredLoad bool
		isActive     bool
	}

	activeID := a.ActiveTabIDPeek()
	tabs := a.Tabs.Peek()
	descs := make([]restoredDesc, 0, len(tabs))
	for _, t := range tabs {
		p := t.FilePath.Peek()
		if p == "" {
			continue
		}
		descs = append(descs, restoredDesc{
			id:           t.ID,
			path:         p,
			version:      cloneVersion(t.diskVersion),
			dirty:        t.Dirty.Peek(),
			deferredLoad: t.deferredLoad,
			isActive:     t.ID == activeID,
		})
	}
	if len(descs) == 0 {
		return
	}

	type restoredResult struct {
		id           int
		version      *FileVersion
		wasDirty     bool
		deferredStat bool
		statOnlyVer  *FileVersion
		doc          *Document
		err          error
	}

	runIO(a, func() []restoredResult {
		results := make([]restoredResult, 0, len(descs))
		for _, d := range descs {
			// Inactive deferred tabs stay unloaded: only stat them so missing files
			// and mtime updates are caught without loading large bodies into RAM.
			if d.deferredLoad && !d.isActive {
				cur := StatFileVersion(d.path)
				if cur != nil && FileVersionsEqual(cur, d.version) {
					continue
				}
				results = append(results, restoredResult{
					id:           d.id,
					version:      d.version,
					wasDirty:     d.dirty,
					deferredStat: true,
					statOnlyVer:  cur,
				})
				continue
			}

			// Clean non-deferred tabs whose disk version is unchanged skip reading.
			if !d.deferredLoad && !d.dirty && d.version != nil && FileVersionsEqual(StatFileVersion(d.path), d.version) {
				continue
			}

			doc, err := ReadDocumentIfExists(d.path)
			results = append(results, restoredResult{
				id:       d.id,
				version:  d.version,
				wasDirty: d.dirty,
				doc:      doc,
				err:      err,
			})
		}
		return results
	}, func(results []restoredResult) {
		persist := false
		for _, r := range results {
			cur := a.TabByID(r.id)
			if cur == nil {
				continue
			}
			// Saved or reloaded in the meantime.
			if !FileVersionsEqual(cur.diskVersion, r.version) {
				continue
			}

			if r.deferredStat {
				if r.statOnlyVer != nil {
					if cur.canApplyDeferred() {
						cur.diskVersion = cloneVersion(r.statOnlyVer)
						if ts := versionUnixSeconds(r.statOnlyVer); ts != 0 {
							cur.LastEdited.Set(ts)
						}
						persist = true
					}
				} else if cur.deferredLoad {
					cur.markFileMissing()
					persist = true
				}
				continue
			}

			if r.err != nil {
				continue
			}
			if r.doc == nil {
				cur.markFileMissing()
				persist = true
				continue
			}

			// Dirty tab: update disk baseline only if the file did not change externally.
			// If changed externally, keep the old diskVersion so Save prompts a conflict.
			if r.wasDirty {
				if r.version == nil || FileVersionsEqual(r.doc.Version, r.version) {
					cur.updateBaseline(*r.doc)
					persist = true
				}
				continue
			}

			if cur.canApplyDeferred() {
				versionChanged := !FileVersionsEqual(r.doc.Version, r.version)
				a.applyDeferredDoc(cur, *r.doc)
				if versionChanged {
					persist = true
				}
				continue
			}

			if !cur.Dirty.Peek() && !FileVersionsEqual(r.doc.Version, r.version) {
				a.applyDocToTab(cur, *r.doc)
				persist = true
			}
		}
		if persist {
			a.ScheduleSave()
		}
	})
}

// RevealTabByID reveals the tab's linked file in the OS file manager if wired.
func (a *AppState) RevealTabByID(id int) {
	if a.revealInFolder == nil {
		return
	}
	tab := a.TabByID(id)
	if tab == nil {
		return
	}
	if p := tab.FilePath.Peek(); p != "" {
		a.revealInFolder(p)
	}
}

// RevealActiveFile reveals the active tab's linked file in the OS file manager if wired.
func (a *AppState) RevealActiveFile() {
	if tab := a.ActiveTabPeek(); tab != nil {
		a.RevealTabByID(tab.ID)
	}
}
