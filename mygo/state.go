package main

import (
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/egoist/mygo/ui"
)

const defaultSaveDebounce = 400 * time.Millisecond

// Tab holds the live reactive state for one open tab.
type Tab struct {
	ID       int
	Title    *ui.Signal[string]
	FilePath *ui.Signal[string]
	Dirty    *ui.Signal[bool]
	Buf      *ui.TextBuffer

	// UI state owned by the tab's mounted view elements.
	renaming *ui.Signal[bool]
	editor   *ui.TextAreaElement
}

// IsBlankUntitled reports whether this tab is an untouched empty scratchpad tab
// that can be reused when opening a file from disk.
func (t *Tab) IsBlankUntitled() bool {
	return t.FilePath.Peek() == "" &&
		!t.Dirty.Peek() &&
		t.Title.Peek() == DefaultTitle &&
		t.Buf.Len() == 0
}

type tabSaveSnapshot struct {
	id       int
	title    string
	filePath string
	dirty    bool
	text     ui.TextSnapshot
}

type saveJob struct {
	activeTabID int
	settings    Settings
	tabs        []tabSaveSnapshot
}

// AppState holds all live signals, tabs, settings, find state, and persistence
// coordination for a Letters window.
type AppState struct {
	Tabs        *ui.Signal[[]*Tab]
	ActiveTabID *ui.Signal[int]
	nextTabID   int

	// Settings signals.
	Theme      *ui.Signal[ThemeMode]
	FontSize   *ui.Signal[int]
	FontFamily *ui.Signal[FontPreset]
	CustomFont *ui.Signal[string]

	// Inline Find state.
	FindOpen  *ui.Signal[bool]
	FindQuery *ui.Signal[string]
	FindIndex *ui.Signal[int]
	findInput *ui.TextInputElement

	// Settings popover state.
	SettingsOpen *ui.Signal[bool]

	// Persistence.
	sessionPath  string
	saveDebounce time.Duration
	saveMu       sync.Mutex
	saveTimer    *time.Timer
	pendingSave  *saveJob

	// Optional platform hooks installed by main.go (left nil in headless tests).
	applyOSTheme    func(ThemeMode)
	openFileDialog  func()
	saveFileDialog  func(tab *Tab)
	syncWindowTitle func(title string, edited bool)
	showError       func(title, detail string)
}

// NewAppState initializes reactive app state from a loaded Session.
func NewAppState(sess Session, sessionPath string) *AppState {
	sess.Normalize()

	tabs := make([]*Tab, 0, len(sess.Tabs))
	maxID := 0
	for _, st := range sess.Tabs {
		if st.ID > maxID {
			maxID = st.ID
		}
		tabs = append(tabs, &Tab{
			ID:       st.ID,
			Title:    ui.NewSignal(st.Title),
			FilePath: ui.NewSignal(st.FilePath),
			Dirty:    ui.NewSignal(st.Dirty),
			Buf:      ui.NewTextBuffer(st.Content),
			renaming: ui.NewSignal(false),
		})
	}

	a := &AppState{
		Tabs:         ui.NewSignalFunc(tabs, slices.Equal),
		ActiveTabID:  ui.NewSignal(sess.ActiveTabID),
		nextTabID:    maxID,
		Theme:        ui.NewSignal(sess.Settings.Theme),
		FontSize:     ui.NewSignal(sess.Settings.FontSize),
		FontFamily:   ui.NewSignal(sess.Settings.FontFamily),
		CustomFont:   ui.NewSignal(sess.Settings.CustomFont),
		FindOpen:     ui.NewSignal(false),
		FindQuery:    ui.NewSignal(""),
		FindIndex:    ui.NewSignal(0),
		SettingsOpen: ui.NewSignal(false),
		sessionPath:  sessionPath,
		saveDebounce: defaultSaveDebounce,
	}
	return a
}

// ActiveTab returns the currently active tab, reading signals reactively.
func (a *AppState) ActiveTab() *Tab {
	id := a.ActiveTabID.Get()
	tabs := a.Tabs.Get()
	for _, t := range tabs {
		if t.ID == id {
			return t
		}
	}
	if len(tabs) > 0 {
		return tabs[0]
	}
	return nil
}

// ActiveTabPeek returns the currently active tab without subscribing to signals.
func (a *AppState) ActiveTabPeek() *Tab {
	id := a.ActiveTabID.Peek()
	tabs := a.Tabs.Peek()
	for _, t := range tabs {
		if t.ID == id {
			return t
		}
	}
	if len(tabs) > 0 {
		return tabs[0]
	}
	return nil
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

// NewTab creates a fresh empty Untitled tab, activates it, and schedules a session save.
func (a *AppState) NewTab() *Tab {
	a.nextTabID++
	tab := &Tab{
		ID:       a.nextTabID,
		Title:    ui.NewSignal(DefaultTitle),
		FilePath: ui.NewSignal(""),
		Dirty:    ui.NewSignal(false),
		Buf:      ui.NewTextBuffer(""),
		renaming: ui.NewSignal(false),
	}
	prev := a.Tabs.Peek()
	next := make([]*Tab, len(prev)+1)
	copy(next, prev)
	next[len(prev)] = tab
	a.Tabs.Set(next)
	a.ActiveTabID.Set(tab.ID)
	a.FindIndex.Set(0)
	a.ScheduleSave()
	return tab
}

// CloseTab closes the tab with id. Closing the last tab replaces it with a fresh
// empty Untitled tab so the window always remains usable.
func (a *AppState) CloseTab(id int) {
	tabs := a.Tabs.Peek()
	idx := -1
	for i, t := range tabs {
		if t.ID == id {
			idx = i
			break
		}
	}
	if idx < 0 {
		return
	}

	if len(tabs) == 1 {
		a.nextTabID++
		fresh := &Tab{
			ID:       a.nextTabID,
			Title:    ui.NewSignal(DefaultTitle),
			FilePath: ui.NewSignal(""),
			Dirty:    ui.NewSignal(false),
			Buf:      ui.NewTextBuffer(""),
			renaming: ui.NewSignal(false),
		}
		a.Tabs.Set([]*Tab{fresh})
		a.ActiveTabID.Set(fresh.ID)
		a.FindIndex.Set(0)
		a.ScheduleSave()
		return
	}

	next := make([]*Tab, 0, len(tabs)-1)
	next = append(next, tabs[:idx]...)
	next = append(next, tabs[idx+1:]...)
	a.Tabs.Set(next)

	if a.ActiveTabID.Peek() == id {
		newIdx := idx
		if newIdx >= len(next) {
			newIdx = len(next) - 1
		}
		a.ActiveTabID.Set(next[newIdx].ID)
		a.FindIndex.Set(0)
	}
	a.ScheduleSave()
}

// CloseActiveTab closes the currently active tab.
func (a *AppState) CloseActiveTab() {
	if tab := a.ActiveTabPeek(); tab != nil {
		a.CloseTab(tab.ID)
	}
}

// SwitchTab activates the tab with id if it exists.
func (a *AppState) SwitchTab(id int) {
	if a.ActiveTabID.Peek() == id {
		return
	}
	if a.TabByID(id) == nil {
		return
	}
	a.ActiveTabID.Set(id)
	a.FindIndex.Set(0)
	a.ScheduleSave()
}

// SwitchTabIndex activates the 0-based tab index (clamped: 8 selects last if fewer than 9 tabs?
// Standard behavior: switches if idx < len(tabs), or for Cmd+9 jumps to last tab).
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
	a.SwitchTab(tabs[idx].ID)
}

// CycleTab switches forward (+1) or backward (-1) across tabs with wrap-around.
func (a *AppState) CycleTab(delta int) {
	tabs := a.Tabs.Peek()
	if len(tabs) <= 1 {
		return
	}
	cur := a.ActiveTabID.Peek()
	idx := 0
	for i, t := range tabs {
		if t.ID == cur {
			idx = i
			break
		}
	}
	next := (idx + delta) % len(tabs)
	if next < 0 {
		next += len(tabs)
	}
	a.SwitchTab(tabs[next].ID)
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

// MarkTabEdited records a user edit on tab.
// Safety rule: NEVER writes to tab.FilePath on disk; marks Dirty=true only for
// disk-backed tabs and schedules a debounced backup to session storage.
func (a *AppState) MarkTabEdited(tab *Tab) {
	if tab == nil {
		return
	}
	if tab.FilePath.Peek() != "" && !tab.Dirty.Peek() {
		tab.Dirty.Set(true)
	}
	a.ScheduleSave()
}

// OpenFileFromPath loads a UTF-8 plain-text file from disk into a tab.
// If the file is already open, it activates that tab.
// If the active tab is an untouched empty Untitled tab, it reuses it.
func (a *AppState) OpenFileFromPath(path string) error {
	cleanPath := filepath.Clean(path)

	// Reuse existing tab if this disk file is already open.
	for _, t := range a.Tabs.Peek() {
		if t.FilePath.Peek() != "" && filepath.Clean(t.FilePath.Peek()) == cleanPath {
			a.SwitchTab(t.ID)
			return nil
		}
	}

	content, err := ReadDiskFile(cleanPath)
	if err != nil {
		return err
	}

	title := SanitizeTabTitle(filepath.Base(cleanPath))

	if active := a.ActiveTabPeek(); active != nil && active.IsBlankUntitled() {
		active.Buf.Set(content)
		active.Title.Set(title)
		active.FilePath.Set(cleanPath)
		active.Dirty.Set(false)
		a.FindIndex.Set(0)
		a.ScheduleSave()
		return nil
	}

	a.nextTabID++
	tab := &Tab{
		ID:       a.nextTabID,
		Title:    ui.NewSignal(title),
		FilePath: ui.NewSignal(cleanPath),
		Dirty:    ui.NewSignal(false),
		Buf:      ui.NewTextBuffer(content),
		renaming: ui.NewSignal(false),
	}
	prev := a.Tabs.Peek()
	next := make([]*Tab, len(prev)+1)
	copy(next, prev)
	next[len(prev)] = tab
	a.Tabs.Set(next)
	a.ActiveTabID.Set(tab.ID)
	a.FindIndex.Set(0)
	a.ScheduleSave()
	return nil
}

// RequestOpenFile opens the native file open dialog if wired.
func (a *AppState) RequestOpenFile() {
	if a.openFileDialog != nil {
		a.openFileDialog()
	}
}

// SaveActiveTab explicitly writes the active tab to its linked disk file.
// If the tab has no disk file yet, it triggers Save As.
func (a *AppState) SaveActiveTab() error {
	tab := a.ActiveTabPeek()
	if tab == nil {
		return nil
	}
	path := tab.FilePath.Peek()
	if path == "" {
		a.SaveAsActiveTab()
		return nil
	}
	return a.SaveTabToPath(tab, path)
}

// SaveAsActiveTab opens the native Save As dialog for the active tab.
func (a *AppState) SaveAsActiveTab() {
	tab := a.ActiveTabPeek()
	if tab == nil {
		return
	}
	if a.saveFileDialog != nil {
		a.saveFileDialog(tab)
	}
}

// SaveTabToPath explicitly writes tab's current text to path, links the tab to path,
// updates its title to the file name, clears its dirty flag, and updates session storage.
func (a *AppState) SaveTabToPath(tab *Tab, path string) error {
	if tab == nil || strings.TrimSpace(path) == "" {
		return nil
	}
	cleanPath := filepath.Clean(path)
	if err := WriteDiskFile(cleanPath, tab.Buf.String()); err != nil {
		return err
	}
	tab.FilePath.Set(cleanPath)
	tab.Title.Set(SanitizeTabTitle(filepath.Base(cleanPath)))
	tab.Dirty.Set(false)
	a.ScheduleSave()
	return nil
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

// ZoomReset restores the default 15 pt font size.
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

// ToggleFind toggles the inline find bar.
func (a *AppState) ToggleFind() {
	if a.FindOpen.Peek() {
		a.CloseFind()
	} else {
		a.OpenFind()
	}
}

// OpenFind shows the inline find bar and focuses its search field.
func (a *AppState) OpenFind() {
	a.SettingsOpen.Set(false)
	if !a.FindOpen.Peek() {
		a.FindOpen.Set(true)
	} else if a.findInput != nil {
		qLen := len([]rune(a.FindQuery.Peek()))
		a.findInput.SetTextSelection(0, qLen)
		a.findInput.Focus()
	}
}

// CloseFind hides the inline find bar and restores focus to the active editor.
func (a *AppState) CloseFind() {
	if a.FindOpen.Peek() {
		a.FindOpen.Set(false)
	}
	a.FocusActiveEditor()
}

// ActiveMatchesPeek computes find matches for the active tab without tracking signals.
func (a *AppState) ActiveMatchesPeek() []FindMatch {
	tab := a.ActiveTabPeek()
	if tab == nil {
		return nil
	}
	return FindMatches(tab.Buf.String(), a.FindQuery.Peek())
}

// StepFind moves to the next (+1) or previous (-1) find match in the active tab
// and selects/reveals it in the editor.
func (a *AppState) StepFind(delta int) {
	matches := a.ActiveMatchesPeek()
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

// captureSaveJob snapshots lightweight metadata + O(1) persistent TextSnapshots on the main thread.
func (a *AppState) captureSaveJob() saveJob {
	tabs := a.Tabs.Peek()
	snaps := make([]tabSaveSnapshot, len(tabs))
	for i, t := range tabs {
		snaps[i] = tabSaveSnapshot{
			id:       t.ID,
			title:    t.Title.Peek(),
			filePath: t.FilePath.Peek(),
			dirty:    t.Dirty.Peek(),
			text:     t.Buf.Snapshot(),
		}
	}
	return saveJob{
		activeTabID: a.ActiveTabID.Peek(),
		settings: Settings{
			Theme:      a.Theme.Peek(),
			FontSize:   a.FontSize.Peek(),
			FontFamily: a.FontFamily.Peek(),
			CustomFont: a.CustomFont.Peek(),
		}.Normalize(),
		tabs: snaps,
	}
}

func materializeSession(job saveJob) Session {
	stabs := make([]SessionTab, len(job.tabs))
	for i, t := range job.tabs {
		stabs[i] = SessionTab{
			ID:       t.id,
			Title:    t.title,
			Content:  t.text.String(),
			FilePath: t.filePath,
			Dirty:    t.dirty,
		}
	}
	sess := Session{
		Version:     sessionVersion,
		ActiveTabID: job.activeTabID,
		Tabs:        stabs,
		Settings:    job.settings,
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
	if a.sessionPath == "" {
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
	a.saveMu.Unlock()

	if job == nil || path == "" {
		return
	}
	_ = SaveSession(path, materializeSession(*job))
}

// SaveNow cancels any pending debounce timer and writes the current session synchronously.
func (a *AppState) SaveNow() error {
	if a.sessionPath == "" {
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
	a.saveMu.Unlock()

	return SaveSession(path, materializeSession(job))
}
