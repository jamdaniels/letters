package main

import (
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

const (
	defaultSaveDebounce = 400 * time.Millisecond
	noticeDuration      = 3500 * time.Millisecond
	copyFeedbackDur     = 1500 * time.Millisecond
	quitDiskTimeout     = 5 * time.Second
)

// StatusNotice holds a transient status-bar message.
type StatusNotice struct {
	Text    string
	IsError bool
}

// Tab holds the live reactive state for one open tab.
type Tab struct {
	ID         int
	Title      *ui.Signal[string]
	FilePath   *ui.Signal[string]
	Dirty      *ui.Signal[bool]
	LastEdited *ui.Signal[int64] // Unix seconds, 0 = untouched
	Buf        *ui.TextBuffer

	diskHash     *ContentFingerprint
	deferredLoad bool
	encoding     TextEncoding
	diskVersion  *FileVersion

	// UI state owned by the tab's mounted view elements.
	renaming *ui.Signal[bool]
	editor   *ui.TextAreaElement
	pill     ui.Element
}

// IsBlankUntitled reports whether this tab is an untouched empty scratchpad tab
// that can be reused when opening a file from disk.
func (t *Tab) IsBlankUntitled() bool {
	if t == nil {
		return false
	}
	return t.FilePath.Peek() == "" &&
		!t.Dirty.Peek() &&
		t.Title.Peek() == DefaultTitle &&
		t.Buf.Len() == 0 &&
		!t.deferredLoad
}

// SyncDirty recomputes Dirty relative to diskHash (scratchpads are never disk-dirty).
func (t *Tab) SyncDirty() {
	if t == nil {
		return
	}
	if t.FilePath.Peek() == "" {
		t.Dirty.Set(false)
		return
	}
	if t.diskHash != nil {
		dirty := t.Buf.ByteLen() != t.diskHash.ByteLen ||
			FingerprintSnapshot(t.Buf.Snapshot()) != *t.diskHash
		t.Dirty.Set(dirty)
		return
	}
	t.Dirty.Set(!t.deferredLoad)
}

// SuggestedFileName returns the default file name proposed by Save As dialogs.
func (t *Tab) SuggestedFileName() string {
	if t == nil {
		return DefaultTitle + ".txt"
	}
	if p := t.FilePath.Peek(); p != "" {
		if base := filepath.Base(p); base != "" && base != "." && base != string(filepath.Separator) {
			return base
		}
	}
	base := SanitizeTabTitle(t.Title.Peek())
	if !strings.Contains(base, ".") {
		return base + ".txt"
	}
	return base
}

// ParentDir returns the parent directory of the tab's linked file, or "" for scratchpads.
func (t *Tab) ParentDir() string {
	if t == nil {
		return ""
	}
	if p := t.FilePath.Peek(); p != "" {
		return filepath.Dir(p)
	}
	return ""
}

func (t *Tab) canApplyDeferred() bool {
	return t != nil && t.deferredLoad && !t.Dirty.Peek() && t.Buf.Len() == 0
}

func (t *Tab) evictCleanContent() bool {
	if t == nil || t.FilePath.Peek() == "" || t.Dirty.Peek() || t.deferredLoad {
		return false
	}
	if t.Buf.ByteLen() <= InlineCleanFileLimit {
		return false
	}
	t.Buf.Set("")
	t.diskHash = nil
	t.deferredLoad = true
	return true
}

func (t *Tab) updateBaseline(doc Document) {
	fp := FingerprintString(doc.Text)
	t.diskHash = &fp
	t.encoding = NormalizeEncoding(doc.Encoding)
	t.diskVersion = cloneVersion(doc.Version)
	t.SyncDirty()
}

func (t *Tab) applyDoc(doc Document) bool {
	t.deferredLoad = false
	fp := FingerprintString(doc.Text)
	changed := t.Buf.ByteLen() != fp.ByteLen || t.Buf.String() != doc.Text
	if changed {
		var caret int
		hasEditor := t.editor != nil
		if hasEditor {
			_, caret = t.editor.TextSelection()
		}
		t.Buf.Set(doc.Text)
		if hasEditor {
			maxLen := t.Buf.Len()
			if caret < 0 {
				caret = 0
			}
			if caret > maxLen {
				caret = maxLen
			}
			t.editor.SetTextSelection(caret, caret)
		}
		if ts := versionUnixSeconds(doc.Version); ts != 0 {
			t.LastEdited.Set(ts)
		}
	}
	t.diskHash = &fp
	t.encoding = NormalizeEncoding(doc.Encoding)
	t.diskVersion = cloneVersion(doc.Version)
	t.SyncDirty()
	return changed
}

func (t *Tab) applyDeferredDoc(doc Document) {
	t.Buf.Set(doc.Text)
	if t.editor != nil {
		t.editor.SetTextSelection(0, 0)
	}
	t.deferredLoad = false
	if t.LastEdited.Peek() == 0 {
		if ts := versionUnixSeconds(doc.Version); ts != 0 {
			t.LastEdited.Set(ts)
		}
	}
	fp := FingerprintString(doc.Text)
	t.diskHash = &fp
	t.encoding = NormalizeEncoding(doc.Encoding)
	t.diskVersion = cloneVersion(doc.Version)
	t.Dirty.Set(false)
}

func (t *Tab) markFileMissing() {
	t.diskHash = nil
	t.deferredLoad = false
	t.SyncDirty()
}

func (t *Tab) markSavedTo(cleanPath string, writtenFP ContentFingerprint, version *FileVersion, savedAt int64) {
	if base := filepath.Base(cleanPath); base != "" && base != "." && base != string(filepath.Separator) {
		t.Title.Set(SanitizeTabTitle(base))
	}
	fp := writtenFP
	t.diskHash = &fp
	t.deferredLoad = false
	t.diskVersion = cloneVersion(version)
	t.FilePath.Set(cleanPath)
	t.SyncDirty()
	if savedAt != 0 {
		t.LastEdited.Set(savedAt)
	}
}

func cloneVersion(v *FileVersion) *FileVersion {
	if v == nil {
		return nil
	}
	cp := *v
	return &cp
}

func versionUnixSeconds(v *FileVersion) int64 {
	if v == nil {
		return 0
	}
	return time.Unix(0, v.ModTimeUnixNano).Unix()
}

type tabSaveSnapshot struct {
	id           int
	title        string
	filePath     string
	dirty        bool
	deferredLoad bool
	lastEdited   int64
	encoding     TextEncoding
	diskVersion  *FileVersion
	text         ui.TextSnapshot
}

type saveJob struct {
	activeTabID    int
	settings       Settings
	tabs           []tabSaveSnapshot
	recentlyClosed []ClosedTab
}

// AppState holds all live signals, tabs, settings, find state, and persistence
// coordination for a Letters window.
type AppState struct {
	Tabs         *ui.Signal[[]*Tab]
	ActiveIndex  *ui.Signal[int]
	nextTabID    int
	lastActiveID int
	closed       []ClosedTab

	// Settings signals.
	Theme      *ui.Signal[ThemeMode]
	FontSize   *ui.Signal[int]
	FontFamily *ui.Signal[FontPreset]
	CustomFont *ui.Signal[string]

	// Inline Find state.
	FindOpen    *ui.Signal[bool]
	FindQuery   *ui.Signal[string]
	FindMatches *ui.Signal[[]FindMatch]
	FindIndex   *ui.Signal[int]
	findInput   *ui.TextInputElement
	findMu      sync.Mutex
	findGen     uint64
	findTimer   *time.Timer

	// Settings popover, status bar, drop hover.
	SettingsOpen      *ui.Signal[bool]
	Notice            *ui.Signal[StatusNotice]
	CopyFeedbackTabID *ui.Signal[int]
	DropHover         *ui.Signal[bool]
	cancelNoticeTimer func()
	cancelCopyTimer   func()

	// Session & background disk I/O.
	sessionPath     string
	readOnlySession bool
	sessionProblem  [2]string // [title, detail]
	disk            *DiskQueue
	saveDebounce    time.Duration
	saveMu          sync.Mutex
	saveTimer       *time.Timer
	pendingSave     *saveJob

	// Platform & UI hooks (nil-safe for headless tests).
	postUI           func(func())
	scheduleAfter    func(time.Duration, func()) func()
	writeClipboard   func(text string, done func(error))
	nowFunc          func() time.Time
	applyOSTheme     func(ThemeMode)
	openFileDialog   func(startDir string)
	saveFileDialog   func(tab *Tab, startDir string, thenClose bool)
	confirmDialog    func(title, detail string, buttons []string, defaultIdx, cancelIdx int, destructive []int, cb func(btn int))
	warnDialog       func(title, detail string)
	revealInFolder   func(path string)
	syncWindowMeta   func(title, filePath string, edited bool)
	toggleFullScreen func()
}

// NewAppState initializes reactive app state from a loaded Session without a background DiskQueue.
func NewAppState(sess Session, sessionPath string) *AppState {
	return NewAppStateFromLoad(SessionLoad{Session: sess}, sessionPath, false)
}

// NewAppStateFromLoad initializes reactive app state from a resilient SessionLoad.
func NewAppStateFromLoad(load SessionLoad, sessionPath string, enableDiskQueue bool) *AppState {
	sess := load.Session
	sess.Normalize()

	tabs := make([]*Tab, 0, len(sess.Tabs))
	maxID := 0
	activeIdx := 0
	for i, st := range sess.Tabs {
		if st.ID > maxID {
			maxID = st.ID
		}
		if st.ID == sess.ActiveTabID {
			activeIdx = i
		}

		enc := NormalizeEncoding(st.Encoding)
		ver := cloneVersion(st.DiskVersion)

		if st.DeferredLoad && st.FilePath != "" {
			lastEdited := st.LastEdited
			if lastEdited == 0 {
				lastEdited = versionUnixSeconds(ver)
			}
			tabs = append(tabs, &Tab{
				ID:           st.ID,
				Title:        ui.NewSignal(st.Title),
				FilePath:     ui.NewSignal(st.FilePath),
				Dirty:        ui.NewSignal(false),
				LastEdited:   ui.NewSignal(lastEdited),
				Buf:          ui.NewTextBuffer(""),
				diskHash:     nil,
				deferredLoad: true,
				encoding:     enc,
				diskVersion:  ver,
				renaming:     ui.NewSignal(false),
			})
			continue
		}

		var diskHash *ContentFingerprint
		if st.FilePath != "" && !st.Dirty {
			fp := FingerprintString(st.Content)
			diskHash = &fp
		}
		dirty := st.FilePath != "" && st.Dirty
		tabs = append(tabs, &Tab{
			ID:           st.ID,
			Title:        ui.NewSignal(st.Title),
			FilePath:     ui.NewSignal(st.FilePath),
			Dirty:        ui.NewSignal(dirty),
			LastEdited:   ui.NewSignal(st.LastEdited),
			Buf:          ui.NewTextBuffer(st.Content),
			diskHash:     diskHash,
			deferredLoad: false,
			encoding:     enc,
			diskVersion:  ver,
			renaming:     ui.NewSignal(false),
		})
	}

	var closed []ClosedTab
	if len(sess.RecentlyClosed) > 0 {
		closed = make([]ClosedTab, len(sess.RecentlyClosed))
		for i, c := range sess.RecentlyClosed {
			c.Tab.DiskVersion = cloneVersion(c.Tab.DiskVersion)
			closed[i] = c
		}
	}

	lastActiveID := 0
	if len(tabs) > 0 {
		lastActiveID = tabs[activeIdx].ID
	}

	a := &AppState{
		Tabs:              ui.NewSignalFunc(tabs, slices.Equal),
		ActiveIndex:       ui.NewSignal(activeIdx),
		nextTabID:         maxID,
		lastActiveID:      lastActiveID,
		closed:            closed,
		Theme:             ui.NewSignal(sess.Settings.Theme),
		FontSize:          ui.NewSignal(sess.Settings.FontSize),
		FontFamily:        ui.NewSignal(sess.Settings.FontFamily),
		CustomFont:        ui.NewSignal(sess.Settings.CustomFont),
		FindOpen:          ui.NewSignal(false),
		FindQuery:         ui.NewSignal(""),
		FindMatches:       ui.NewSignalFunc[[]FindMatch](nil, slices.Equal),
		FindIndex:         ui.NewSignal(0),
		SettingsOpen:      ui.NewSignal(false),
		Notice:            ui.NewSignal(StatusNotice{}),
		CopyFeedbackTabID: ui.NewSignal(0),
		DropHover:         ui.NewSignal(false),
		sessionPath:       sessionPath,
		readOnlySession:   load.ReadOnly,
		sessionProblem:    [2]string{load.ProblemTitle, load.ProblemDetail},
		saveDebounce:      defaultSaveDebounce,
	}

	if enableDiskQueue {
		a.disk = NewDiskQueue()
		if len(load.BackupBytes) > 0 && sessionPath != "" && !load.ReadOnly {
			backupCopy := append([]byte(nil), load.BackupBytes...)
			backupPath := BackupPath(sessionPath)
			a.disk.Enqueue(func() {
				_ = WriteFileAtomic(backupPath, backupCopy)
			})
		}
	}

	return a
}

// post marshals fn onto the UI thread when postUI is wired, or runs it inline in headless tests.
func (a *AppState) post(fn func()) {
	if fn == nil {
		return
	}
	if a.postUI != nil {
		a.postUI(fn)
	} else {
		fn()
	}
}

// runIO runs work on the background DiskQueue and posts done back to the UI thread.
// When a.disk is nil (tests), both run inline synchronously.
func runIO[T any](a *AppState, work func() T, done func(T)) bool {
	if a.disk == nil {
		res := work()
		if done != nil {
			done(res)
		}
		return true
	}
	queued := a.disk.Enqueue(func() {
		res := work()
		if done != nil {
			a.post(func() {
				done(res)
			})
		}
	})
	if !queued {
		a.SetNotice("Disk access stopped", true)
	}
	return queued
}

func clampTabIndex(idx, n int) int {
	if n <= 0 {
		return -1
	}
	if idx < 0 {
		return 0
	}
	if idx >= n {
		return n - 1
	}
	return idx
}

// ActiveTab returns the currently active tab, reading signals reactively.
func (a *AppState) ActiveTab() *Tab {
	tabs := a.Tabs.Get()
	idx := clampTabIndex(a.ActiveIndex.Get(), len(tabs))
	if idx < 0 {
		return nil
	}
	return tabs[idx]
}

// ActiveTabPeek returns the currently active tab without subscribing to signals.
func (a *AppState) ActiveTabPeek() *Tab {
	tabs := a.Tabs.Peek()
	idx := clampTabIndex(a.ActiveIndex.Peek(), len(tabs))
	if idx < 0 {
		return nil
	}
	return tabs[idx]
}

// ActiveTabID returns the active tab's ID reactively, or 0 if no tabs exist.
func (a *AppState) ActiveTabID() int {
	if tab := a.ActiveTab(); tab != nil {
		return tab.ID
	}
	return 0
}

// ActiveTabIDPeek returns the active tab's ID without subscribing to signals.
func (a *AppState) ActiveTabIDPeek() int {
	if tab := a.ActiveTabPeek(); tab != nil {
		return tab.ID
	}
	return 0
}

// TabByID returns the tab with the given ID (untracked).
func (a *AppState) TabByID(id int) *Tab {
	for _, t := range a.Tabs.Peek() {
		if t.ID == id {
			return t
		}
	}
	return nil
}

// TabIndexByID returns the 0-based index of the tab with id, or -1 if not found (untracked).
func (a *AppState) TabIndexByID(id int) int {
	for i, t := range a.Tabs.Peek() {
		if t.ID == id {
			return i
		}
	}
	return -1
}

// EffectiveFont resolves the live font family for the editor (tracks signals).
func (a *AppState) EffectiveFont() string {
	return EffectiveFontFamily(a.FontFamily.Get(), a.CustomFont.Get())
}

// FocusActiveEditor flushes pending visibility/mount changes and moves keyboard
// focus to the active tab's TextArea.
func (a *AppState) FocusActiveEditor() {
	ui.Flush()
	if tab := a.ActiveTabPeek(); tab != nil && tab.editor != nil {
		tab.editor.Focus()
	}
}

// ScrollActiveTabIntoView scrolls the active tab pill into view within the tab strip.
func (a *AppState) ScrollActiveTabIntoView() {
	if tab := a.ActiveTabPeek(); tab != nil && tab.pill.Valid() {
		tab.pill.ScrollIntoView(ui.ScrollIntoViewOptions{
			Align:            s.Center,
			NearestContainer: true,
		})
	}
}

// Now returns the current time using nowFunc if set, otherwise time.Now().
func (a *AppState) Now() time.Time {
	if a.nowFunc != nil {
		return a.nowFunc()
	}
	return time.Now()
}

// SetNotice displays a transient status-bar notice, auto-clearing after 3.5 seconds when scheduleAfter is wired.
func (a *AppState) SetNotice(text string, isError bool) {
	if a.cancelNoticeTimer != nil {
		a.cancelNoticeTimer()
		a.cancelNoticeTimer = nil
	}
	a.Notice.Set(StatusNotice{Text: text, IsError: isError})
	if text == "" || a.scheduleAfter == nil {
		return
	}
	a.cancelNoticeTimer = a.scheduleAfter(noticeDuration, func() {
		a.cancelNoticeTimer = nil
		a.Notice.Set(StatusNotice{})
	})
}

func (a *AppState) clearCopyFeedback() {
	if a.cancelCopyTimer != nil {
		a.cancelCopyTimer()
		a.cancelCopyTimer = nil
	}
	if a.CopyFeedbackTabID.Peek() != 0 {
		a.CopyFeedbackTabID.Set(0)
	}
}

// CopyActiveContent copies the active tab's content to the clipboard and shows brief confirmation feedback.
func (a *AppState) CopyActiveContent() {
	tab := a.ActiveTabPeek()
	if tab == nil || tab.Buf.Len() == 0 || a.writeClipboard == nil {
		return
	}
	tabID := tab.ID
	text := tab.Buf.String()
	a.writeClipboard(text, func(err error) {
		a.post(func() {
			if err != nil {
				a.SetNotice("Copy failed: "+err.Error(), true)
				return
			}
			if a.cancelCopyTimer != nil {
				a.cancelCopyTimer()
				a.cancelCopyTimer = nil
			}
			a.CopyFeedbackTabID.Set(tabID)
			if a.scheduleAfter != nil {
				a.cancelCopyTimer = a.scheduleAfter(copyFeedbackDur, func() {
					a.cancelCopyTimer = nil
					if a.CopyFeedbackTabID.Peek() == tabID {
						a.CopyFeedbackTabID.Set(0)
					}
				})
			}
		})
	})
}

// SetTheme updates the theme preference and saves session.
func (a *AppState) SetTheme(mode ThemeMode) {
	mode = NormalizeThemeMode(mode)
	if a.Theme.Peek() != mode {
		a.Theme.Set(mode)
		a.ScheduleSave()
	}
}

// SetFontSize updates the clamped font size and saves session.
func (a *AppState) SetFontSize(size int) {
	clamped := ClampFontSize(size)
	if a.FontSize.Peek() != clamped {
		a.FontSize.Set(clamped)
		a.ScheduleSave()
	}
}

// ZoomIn increases font size by 1 pt (up to MaxFontSize).
func (a *AppState) ZoomIn() {
	a.SetFontSize(a.FontSize.Peek() + 1)
}

// ZoomOut decreases font size by 1 pt (down to MinFontSize).
func (a *AppState) ZoomOut() {
	a.SetFontSize(a.FontSize.Peek() - 1)
}

// ZoomReset restores the default font size.
func (a *AppState) ZoomReset() {
	a.SetFontSize(DefaultFontSize)
}

// SelectFontPreset switches to a built-in preset and clears any custom font override
// so the chosen preset takes immediate visual effect.
func (a *AppState) SelectFontPreset(preset FontPreset) {
	preset = NormalizeFontPreset(preset)
	changed := false
	if a.FontFamily.Peek() != preset {
		a.FontFamily.Set(preset)
		changed = true
	}
	if a.CustomFont.Peek() != "" {
		a.CustomFont.Set("")
		changed = true
	}
	if changed {
		a.ScheduleSave()
	}
}

// SetCustomFont applies a custom font name live and persists settings.
func (a *AppState) SetCustomFont(name string) {
	if a.CustomFont.Peek() != name {
		a.CustomFont.Set(name)
		a.ScheduleSave()
	}
}

// OpenSettings opens the settings popover.
func (a *AppState) OpenSettings() {
	a.SettingsOpen.Set(true)
}

// CloseSettings closes the settings popover.
func (a *AppState) CloseSettings() {
	a.SettingsOpen.Set(false)
}

// ToggleSettings toggles the settings popover.
func (a *AppState) ToggleSettings() {
	a.SettingsOpen.Set(!a.SettingsOpen.Peek())
}

// ToggleFullScreen toggles native window full screen if wired.
func (a *AppState) ToggleFullScreen() {
	if a.toggleFullScreen != nil {
		a.toggleFullScreen()
	}
}

// OnLaunched reports any deferred session recovery warning once and refreshes restored disk-backed tabs.
func (a *AppState) OnLaunched() {
	if a.sessionProblem[0] != "" {
		title, detail := a.sessionProblem[0], a.sessionProblem[1]
		a.sessionProblem = [2]string{}
		if a.warnDialog != nil {
			a.warnDialog(title, detail)
		}
	}
	a.RefreshRestoredTabs()
}

// captureSaveJob snapshots lightweight metadata + O(1) persistent TextSnapshots on the main thread.
func (a *AppState) captureSaveJob() saveJob {
	tabs := a.Tabs.Peek()
	snaps := make([]tabSaveSnapshot, len(tabs))
	for i, t := range tabs {
		snaps[i] = tabSaveSnapshot{
			id:           t.ID,
			title:        t.Title.Peek(),
			filePath:     t.FilePath.Peek(),
			dirty:        t.Dirty.Peek(),
			deferredLoad: t.deferredLoad,
			lastEdited:   t.LastEdited.Peek(),
			encoding:     NormalizeEncoding(t.encoding),
			diskVersion:  cloneVersion(t.diskVersion),
			text:         t.Buf.Snapshot(),
		}
	}

	var closed []ClosedTab
	if len(a.closed) > 0 {
		closed = make([]ClosedTab, len(a.closed))
		for i, c := range a.closed {
			c.Tab.DiskVersion = cloneVersion(c.Tab.DiskVersion)
			closed[i] = c
		}
	}

	return saveJob{
		activeTabID: a.ActiveTabIDPeek(),
		settings: Settings{
			Theme:      a.Theme.Peek(),
			FontSize:   a.FontSize.Peek(),
			FontFamily: a.FontFamily.Peek(),
			CustomFont: a.CustomFont.Peek(),
		}.Normalize(),
		tabs:           snaps,
		recentlyClosed: closed,
	}
}

func materializeSession(job saveJob) Session {
	stabs := make([]SessionTab, len(job.tabs))
	for i, t := range job.tabs {
		deferContent := !t.dirty && t.filePath != "" && (t.deferredLoad || t.text.ByteLen() > InlineCleanFileLimit)
		content := ""
		if !deferContent {
			content = t.text.String()
		}
		stabs[i] = SessionTab{
			ID:           t.id,
			Title:        t.title,
			Content:      content,
			FilePath:     t.filePath,
			Dirty:        t.dirty,
			DeferredLoad: deferContent,
			LastEdited:   t.lastEdited,
			Encoding:     NormalizeEncoding(t.encoding),
			DiskVersion:  cloneVersion(t.diskVersion),
		}
	}
	sess := Session{
		Version:        sessionVersion,
		ActiveTabID:    job.activeTabID,
		Tabs:           stabs,
		Settings:       job.settings,
		RecentlyClosed: job.recentlyClosed,
	}
	sess.Normalize()
	return sess
}

// SnapshotSession builds a full Session struct from current live state (main thread).
func (a *AppState) SnapshotSession() Session {
	return materializeSession(a.captureSaveJob())
}

// ScheduleSave debounces persisting the full session to sessionPath.
// Never writes to any disk-backed document filePath.
func (a *AppState) ScheduleSave() {
	if a.readOnlySession || a.sessionPath == "" {
		return
	}
	job := a.captureSaveJob()
	a.saveMu.Lock()
	a.pendingSave = &job
	if a.saveTimer != nil {
		a.saveTimer.Reset(a.saveDebounce)
	} else {
		a.saveTimer = time.AfterFunc(a.saveDebounce, a.flushPendingSave)
	}
	a.saveMu.Unlock()
}

func (a *AppState) flushPendingSave() {
	a.saveMu.Lock()
	job := a.pendingSave
	a.pendingSave = nil
	a.saveTimer = nil
	path := a.sessionPath
	readOnly := a.readOnlySession
	disk := a.disk
	if job != nil && path != "" && !readOnly && disk != nil {
		disk.Enqueue(func() {
			if err := SaveSession(path, materializeSession(*job)); err != nil {
				a.post(func() {
					a.SetNotice("Autosave failed: "+err.Error(), true)
				})
			}
		})
		a.saveMu.Unlock()
		return
	}
	a.saveMu.Unlock()

	if job == nil || path == "" || readOnly {
		return
	}
	_ = SaveSession(path, materializeSession(*job))
}

// SaveNow cancels any pending debounce timer and writes the current session synchronously
// (serialized on DiskQueue when active).
func (a *AppState) SaveNow() error {
	if a.readOnlySession || a.sessionPath == "" {
		return nil
	}
	job := a.captureSaveJob()
	a.saveMu.Lock()
	if a.saveTimer != nil {
		a.saveTimer.Stop()
		a.saveTimer = nil
	}
	a.pendingSave = nil
	path := a.sessionPath
	disk := a.disk
	var errCh chan error
	if disk != nil {
		ch := make(chan error, 1)
		if disk.Enqueue(func() {
			ch <- SaveSession(path, materializeSession(job))
		}) {
			errCh = ch
		}
	}
	a.saveMu.Unlock()

	if errCh != nil {
		return <-errCh
	}
	return SaveSession(path, materializeSession(job))
}

// Shutdown stops pending timers, flushes the latest session snapshot, and drains/closes DiskQueue.
func (a *AppState) Shutdown() {
	a.cancelFind()
	if a.cancelNoticeTimer != nil {
		a.cancelNoticeTimer()
		a.cancelNoticeTimer = nil
	}
	if a.cancelCopyTimer != nil {
		a.cancelCopyTimer()
		a.cancelCopyTimer = nil
	}

	var job *saveJob
	if !a.readOnlySession && a.sessionPath != "" {
		j := a.captureSaveJob()
		job = &j
	}

	a.saveMu.Lock()
	if a.saveTimer != nil {
		a.saveTimer.Stop()
		a.saveTimer = nil
	}
	a.pendingSave = nil
	path := a.sessionPath
	readOnly := a.readOnlySession
	disk := a.disk
	if job != nil && !readOnly && path != "" && disk != nil {
		snapJob := *job
		if disk.Enqueue(func() {
			_ = SaveSession(path, materializeSession(snapJob))
		}) {
			job = nil
		}
	}
	a.saveMu.Unlock()

	if job != nil && !readOnly && path != "" {
		_ = SaveSession(path, materializeSession(*job))
	}

	if disk != nil {
		disk.Drain(quitDiskTimeout)
		disk.Close()
	}
}
