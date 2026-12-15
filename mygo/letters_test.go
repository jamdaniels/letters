package main

import (
	"errors"
	"image/png"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/egoist/mygo/ui"
)

func assertReactiveClean(t *testing.T, tt *ui.Tester) {
	t.Helper()
	if u := tt.Untracked(); len(u) > 0 {
		t.Errorf("untracked signal reads: %v", u)
	}
	if w := tt.OwnedWrites(); len(w) > 0 {
		t.Errorf("owned signal writes: %v", w)
	}
	if se := tt.StaticEffects(); len(se) > 0 {
		t.Errorf("static effects: %v", se)
	}
	if dm := tt.DisposedMemos(); len(dm) > 0 {
		t.Errorf("disposed memos: %v", dm)
	}
}

func mustWriteUTF8(t *testing.T, path, content string) {
	t.Helper()
	if _, _, err := WriteDocument(path, content, EncodingUTF8, nil, true); err != nil {
		t.Fatalf("WriteDocument(%s): %v", path, err)
	}
}

func mustReadUTF8(t *testing.T, path string) string {
	t.Helper()
	doc, err := ReadDocument(path)
	if err != nil {
		t.Fatalf("ReadDocument(%s): %v", path, err)
	}
	return doc.Text
}

func TestFindMatchesAndWrapNavigation(t *testing.T) {
	text := "Hello world. HELLO again, hello! Café café"
	matches := FindMatches(text, "hello")
	if len(matches) != 3 {
		t.Fatalf("got %d matches, want 3: %+v", len(matches), matches)
	}
	want := []FindMatch{{0, 5}, {13, 18}, {26, 31}}
	for i := range want {
		if matches[i] != want[i] {
			t.Errorf("match[%d] = %+v, want %+v", i, matches[i], want[i])
		}
	}

	cafeMatches := FindMatches(text, "CAFÉ")
	if len(cafeMatches) != 2 {
		t.Fatalf("got %d café matches, want 2: %+v", len(cafeMatches), cafeMatches)
	}
	runes := []rune(text)
	for _, m := range cafeMatches {
		got := string(runes[m.Start:m.End])
		if got != "Café" && got != "café" {
			t.Errorf("rune slice [%d:%d] = %q, want Café/café", m.Start, m.End, got)
		}
	}

	if got := StepMatch(0, 3, 1); got != 1 {
		t.Errorf("StepMatch(0, 3, +1) = %d, want 1", got)
	}
	if got := StepMatch(2, 3, 1); got != 0 {
		t.Errorf("StepMatch(2, 3, +1) = %d, want 0 (wrap forward)", got)
	}
	if got := StepMatch(0, 3, -1); got != 2 {
		t.Errorf("StepMatch(0, 3, -1) = %d, want 2 (wrap backward)", got)
	}
	if got := StepMatch(0, 0, 1); got != 0 {
		t.Errorf("StepMatch(0, 0, +1) = %d, want 0", got)
	}
}

func TestDiskFileSafetyConflictAndLaunchRefresh(t *testing.T) {
	dir := t.TempDir()
	sessPath := filepath.Join(dir, "config", "mygo-session.json")
	docPath := filepath.Join(dir, "docs", "draft.txt")
	mustWriteUTF8(t, docPath, "Original on disk")

	app := NewAppState(DefaultSession(), sessPath)
	app.saveDebounce = 15 * time.Millisecond

	// Opening a file when only a single blank Untitled tab exists reuses it.
	if err := app.OpenFileFromPath(docPath); err != nil {
		t.Fatalf("OpenFileFromPath: %v", err)
	}
	if len(app.Tabs.Peek()) != 1 {
		t.Fatalf("expected blank Untitled tab to be reused, got %d tabs", len(app.Tabs.Peek()))
	}
	tab := app.ActiveTabPeek()
	if tab.Title.Peek() != "draft.txt" || tab.FilePath.Peek() != docPath || tab.Dirty.Peek() {
		t.Fatalf("unexpected opened tab state: title=%q path=%q dirty=%v", tab.Title.Peek(), tab.FilePath.Peek(), tab.Dirty.Peek())
	}

	// Simulate user edit: sets Dirty=true, backs up to session, NEVER writes to disk file.
	tab.Buf.Replace(tab.Buf.Len(), tab.Buf.Len(), " + unsaved edit")
	app.MarkTabEdited(tab)
	if !tab.Dirty.Peek() {
		t.Fatalf("expected disk-backed tab to become dirty on edit")
	}

	// Undoing/reverting back to original content clears Dirty automatically via content hash.
	tab.Buf.Set("Original on disk")
	app.MarkTabEdited(tab)
	if tab.Dirty.Peek() {
		t.Fatalf("expected content-hash dirty tracking to clear Dirty when reverted")
	}

	// Edit again and verify debounced session save does not touch disk file.
	tab.Buf.Set("Original on disk + unsaved edit")
	app.MarkTabEdited(tab)
	time.Sleep(60 * time.Millisecond)

	diskNow := mustReadUTF8(t, docPath)
	if diskNow != "Original on disk" {
		t.Fatalf("SAFETY VIOLATION: disk file was auto-overwritten to %q", diskNow)
	}
	restored, err := LoadSession(sessPath)
	if err != nil {
		t.Fatalf("LoadSession: %v", err)
	}
	if len(restored.Tabs) != 1 || restored.Tabs[0].Content != "Original on disk + unsaved edit" || !restored.Tabs[0].Dirty {
		t.Fatalf("session did not back up unsaved edit: %+v", restored.Tabs)
	}

	// Simulate external modification on disk before Save: conflict dialog must trigger instead of clobbering.
	mustWriteUTF8(t, docPath, "Changed by another app!")
	future := time.Now().Add(2 * time.Second)
	_ = os.Chtimes(docPath, future, future)

	conflictPrompted := false
	app.confirmDialog = func(title, detail string, buttons []string, defaultIdx, cancelIdx int, destructive []int, cb func(btn int)) {
		conflictPrompted = true
		// Choose Cancel (index 3) so disk file remains untouched.
		cb(cancelIdx)
	}
	app.SaveTabToPathAsync(tab, docPath, false, false)
	if !conflictPrompted {
		t.Fatalf("expected Save conflict dialog when disk file changed externally")
	}
	if got := mustReadUTF8(t, docPath); got != "Changed by another app!" {
		t.Fatalf("conflict cancel should not overwrite disk file, got %q", got)
	}

	// Choose Overwrite (index 2) to explicitly write through the conflict.
	app.confirmDialog = func(title, detail string, buttons []string, defaultIdx, cancelIdx int, destructive []int, cb func(btn int)) {
		cb(2)
	}
	app.SaveTabToPathAsync(tab, docPath, false, false)
	if tab.Dirty.Peek() {
		t.Errorf("expected Dirty=false after explicit overwrite Save")
	}
	if got := mustReadUTF8(t, docPath); got != "Original on disk + unsaved edit" {
		t.Errorf("disk file after overwrite Save = %q", got)
	}

	// Launch refresh: externally modify clean file on disk, verify RefreshRestoredTabs reloads it.
	mustWriteUTF8(t, docPath, "Reloaded at launch")
	future2 := future.Add(2 * time.Second)
	_ = os.Chtimes(docPath, future2, future2)
	app.RefreshRestoredTabs()
	if got := tab.Buf.String(); got != "Reloaded at launch" {
		t.Errorf("RefreshRestoredTabs did not reload externally changed clean file: got %q", got)
	}

	// Delete file on disk, verify RefreshRestoredTabs marks tab dirty so user doesn't lose text.
	_ = os.Remove(docPath)
	app.RefreshRestoredTabs()
	if !tab.Dirty.Peek() {
		t.Errorf("expected RefreshRestoredTabs to mark tab dirty when backing file is deleted")
	}

	_ = app.SaveNow()
}

func TestDirtyClosePromptReopenAndDeferredEviction(t *testing.T) {
	dir := t.TempDir()
	sessPath := filepath.Join(dir, "mygo-session.json")
	docPath := filepath.Join(dir, "notes.txt")
	largePath := filepath.Join(dir, "large.txt")
	largeBody := strings.Repeat("word ", (InlineCleanFileLimit/5)+200)
	mustWriteUTF8(t, docPath, "Initial")
	mustWriteUTF8(t, largePath, largeBody)

	app := NewAppStateFromLoad(SessionLoad{Session: DefaultSession()}, sessPath, true)
	t.Cleanup(app.Shutdown)

	if err := app.OpenFileFromPath(docPath); err != nil {
		t.Fatal(err)
	}
	tab1 := app.ActiveTabPeek()
	tab1.Buf.Set("Edited unsaved")
	app.MarkTabEdited(tab1)

	// Without confirmDialog, closing dirty tab cancels safely.
	app.CloseTab(tab1.ID)
	if len(app.Tabs.Peek()) != 1 || app.Tabs.Peek()[0].ID != tab1.ID {
		t.Fatalf("dirty tab should not close when confirmDialog is nil")
	}

	// With confirmDialog returning Cancel (1), tab remains open.
	app.confirmDialog = func(title, detail string, buttons []string, defaultIdx, cancelIdx int, destructive []int, cb func(btn int)) {
		cb(1)
	}
	app.CloseTab(tab1.ID)
	if len(app.Tabs.Peek()) != 1 || app.Tabs.Peek()[0].ID != tab1.ID {
		t.Fatalf("dirty tab should stay open on Cancel")
	}

	// With confirmDialog returning Don't Save (2), tab closes and fresh Untitled replaces last tab.
	app.confirmDialog = func(title, detail string, buttons []string, defaultIdx, cancelIdx int, destructive []int, cb func(btn int)) {
		cb(2)
	}
	app.CloseTab(tab1.ID)
	if len(app.Tabs.Peek()) != 1 || app.Tabs.Peek()[0].FilePath.Peek() != "" {
		t.Fatalf("expected fresh Untitled tab after closing dirty last tab")
	}

	// ReopenClosedTab reloads the closed disk file from disk.
	app.ReopenClosedTab()
	if app.disk != nil {
		app.disk.Drain(2 * time.Second)
	}
	if got := app.ActiveTabPeek().FilePath.Peek(); got != docPath {
		t.Fatalf("ReopenClosedTab did not reopen %q, got %q", docPath, got)
	}
	if got := app.ActiveTabPeek().Buf.String(); got != "Initial" {
		t.Errorf("ReopenClosedTab content = %q, want Initial", got)
	}

	// Non-empty scratchpad closes and reopens at its original index with its text.
	countBeforeScratch := len(app.Tabs.Peek())
	scratch := app.NewTab()
	scratch.Title.Set("Scratch")
	scratch.Buf.Set("Keep this thought")
	app.CloseTab(scratch.ID)
	if len(app.Tabs.Peek()) != countBeforeScratch {
		t.Fatalf("expected %d tabs after closing scratchpad, got %d", countBeforeScratch, len(app.Tabs.Peek()))
	}
	app.ReopenClosedTab()
	if len(app.Tabs.Peek()) != countBeforeScratch+1 || app.ActiveTabPeek().Title.Peek() != "Scratch" || app.ActiveTabPeek().Buf.String() != "Keep this thought" {
		t.Fatalf("ReopenClosedTab failed for scratchpad: title=%q text=%q", app.ActiveTabPeek().Title.Peek(), app.ActiveTabPeek().Buf.String())
	}

	// Deferred eviction & session omission for clean disk tab > 64 KB.
	if err := app.OpenFileFromPath(largePath); err != nil {
		t.Fatal(err)
	}
	largeTab := app.ActiveTabPeek()
	snap := app.SnapshotSession()
	var foundLarge *SessionTab
	for i := range snap.Tabs {
		if snap.Tabs[i].FilePath == largePath {
			foundLarge = &snap.Tabs[i]
		}
	}
	if foundLarge == nil || !foundLarge.DeferredLoad || foundLarge.Content != "" {
		t.Fatalf("expected large clean tab to serialize as deferred with empty content: %+v", foundLarge)
	}

	// Switching away evicts the large clean tab's buffer from memory.
	app.SelectTabIndex(0)
	if !largeTab.deferredLoad || largeTab.Buf.Len() != 0 {
		t.Fatalf("expected switching away to evict clean large tab: deferred=%v len=%d", largeTab.deferredLoad, largeTab.Buf.Len())
	}
	// Switching back reloads it on demand.
	app.SwitchTab(largeTab.ID)
	app.disk.Drain(2 * time.Second)
	if largeTab.deferredLoad || largeTab.Buf.String() != largeBody {
		t.Fatalf("expected switching back to reload deferred tab: deferred=%v len=%d", largeTab.deferredLoad, largeTab.Buf.Len())
	}
}

func TestHeadlessTabClickBugFixAndContextMenu(t *testing.T) {
	sess := Session{
		Version:     sessionVersion,
		ActiveTabID: 1,
		Tabs: []SessionTab{
			{ID: 1, Title: "First Note", Content: "Alpha content"},
			{ID: 2, Title: "Second Note", Content: "Beta content"},
			{ID: 3, Title: "Third Note", Content: "Gamma content", FilePath: "/tmp/third.txt"},
		},
		Settings: DefaultSettings(),
	}
	app := NewAppState(sess, "")
	tt := ui.NewTesterWith(app.View, 900, 640, ui.TesterOptions{Dark: true})
	t.Cleanup(tt.Close)

	// REGRESSION TEST: clicking directly on the center of an inactive tab's title text must switch to it!
	box, ok := tt.Find("Second Note")
	if !ok {
		t.Fatalf("could not find 'Second Note' tab title")
	}
	tt.ClickAt(ui.Point{X: box.X + box.W/2, Y: box.Y + box.H/2})
	if app.ActiveTabIDPeek() != 2 {
		t.Fatalf("clicking directly on 'Second Note' title did not switch active tab: activeID=%d", app.ActiveTabIDPeek())
	}

	// Clicking directly on "First Note" switches back.
	box1, ok := tt.Find("First Note")
	if !ok {
		t.Fatalf("could not find 'First Note' tab title")
	}
	tt.ClickAt(ui.Point{X: box1.X + box1.W/2, Y: box1.Y + box1.H/2})
	if app.ActiveTabIDPeek() != 1 {
		t.Fatalf("clicking directly on 'First Note' title did not switch back: activeID=%d", app.ActiveTabIDPeek())
	}

	// ReorderTab moves tab 0 after tab 2 -> order [2, 3, 1].
	app.ReorderTab(0, 3)
	tabs := app.Tabs.Peek()
	if tabs[0].ID != 2 || tabs[1].ID != 3 || tabs[2].ID != 1 {
		t.Fatalf("unexpected order after ReorderTab(0, 3): [%d, %d, %d]", tabs[0].ID, tabs[1].ID, tabs[2].ID)
	}
	if app.ActiveTabIDPeek() != 1 {
		t.Fatalf("active tab should stay ID 1 after reorder, got %d", app.ActiveTabIDPeek())
	}

	// Right-click context menu on disk-backed tab shows Rename, Save, Show in Finder/..., Close Tab, Close Other Tabs.
	box3, ok := tt.Find("Third Note")
	if !ok {
		t.Fatalf("could not find 'Third Note'")
	}
	tt.RightClickAt(ui.Point{X: box3.X + box3.W/2, Y: box3.Y + box3.H/2})
	menuLabels := tt.Menu()
	if len(menuLabels) == 0 {
		t.Fatalf("expected context menu items on right-click")
	}
	hasCloseOthers := false
	for _, l := range menuLabels {
		if l == "Close Other Tabs" {
			hasCloseOthers = true
		}
	}
	if !hasCloseOthers {
		t.Fatalf("context menu missing 'Close Other Tabs': %v", menuLabels)
	}
	if err := tt.ChooseMenuItem("Close Other Tabs"); err != nil {
		t.Fatalf("ChooseMenuItem Close Other Tabs: %v", err)
	}
	if len(app.Tabs.Peek()) != 1 || app.ActiveTabIDPeek() != 3 {
		t.Fatalf("Close Other Tabs left %d tabs (active=%d), want 1 (active=3)", len(app.Tabs.Peek()), app.ActiveTabIDPeek())
	}

	// Cmd+Shift+T reopens the closed scratchpad tab!
	tt.Key(ui.Cmd|ui.Shift, ui.KeyT)
	if len(app.Tabs.Peek()) != 2 {
		t.Fatalf("Cmd+Shift+T did not reopen closed tab, got %d tabs", len(app.Tabs.Peek()))
	}

	assertReactiveClean(t, tt)
}

func TestHeadlessStatusBarCopyTimestampsFindAndSettings(t *testing.T) {
	dir := t.TempDir()
	sessPath := filepath.Join(dir, "mygo-session.json")
	fixedNow := time.Date(2026, 12, 15, 14, 30, 0, 0, time.FixedZone("CET", 3600))
	app := NewAppState(DefaultSession(), sessPath)
	app.nowFunc = func() time.Time { return fixedNow }

	var copiedText string
	var copyErr error
	app.writeClipboard = func(text string, done func(error)) {
		if copyErr != nil {
			done(copyErr)
			return
		}
		copiedText = text
		done(nil)
	}

	tt := ui.NewTesterWith(app.View, 900, 640, ui.TesterOptions{Dark: true})
	t.Cleanup(func() {
		tt.Close()
		_ = app.SaveNow()
	})

	// Initial render: status bar shows "0 words" and no timestamp yet.
	if !tt.HasText("0 words") {
		t.Fatalf("missing initial '0 words' status; texts = %q", tt.Texts())
	}
	if tt.HasText("14:30") {
		t.Fatalf("untouched tab should not show edited timestamp yet")
	}

	// Render a frame to verify layout, text shaping, and SVG painting without panics.
	if img := tt.Image(); img == nil || img.Bounds().Dx() != 900 || img.Bounds().Dy() != 640 {
		t.Fatalf("unexpected rendered image: %v", img)
	}

	// Type one word -> singular "1 word" + timestamp "14:30".
	tt.Type("Hello")
	if !tt.HasText("1 word") || !tt.HasText("14:30") {
		t.Fatalf("expected '1 word' and '14:30'; texts = %q", tt.Texts())
	}

	// Type more text -> plural word count.
	tt.Type(" world, hello Letters, HELLO!")
	if !tt.HasText("5 words") {
		t.Fatalf("expected '5 words'; texts = %q", tt.Texts())
	}

	// Copy All via button -> copies entire note, shows "Copied" feedback, expires after 1.5s.
	if err := tt.Click("Copy all"); err != nil {
		t.Fatalf("Click Copy all: %v", err)
	}
	if copiedText != "Hello world, hello Letters, HELLO!" {
		t.Fatalf("copiedText = %q", copiedText)
	}
	if app.CopyFeedbackTabID.Peek() != app.ActiveTabIDPeek() {
		t.Fatalf("expected CopyFeedbackTabID set after copy")
	}
	tt.Advance(1600 * time.Millisecond)
	if app.CopyFeedbackTabID.Peek() != 0 {
		t.Fatalf("expected copy feedback to expire after 1.5s, got %d", app.CopyFeedbackTabID.Peek())
	}

	// Copy All shortcut Cmd+Shift+C, cleared immediately on typing.
	tt.Key(ui.Cmd|ui.Shift, ui.KeyC)
	if app.CopyFeedbackTabID.Peek() == 0 {
		t.Fatalf("Cmd+Shift+C did not trigger copy feedback")
	}
	tt.Type("!")
	if app.CopyFeedbackTabID.Peek() != 0 {
		t.Fatalf("editing should immediately clear copy feedback")
	}

	// Clipboard error shows inline notice in status bar.
	copyErr = errors.New("clipboard unavailable")
	tt.Key(ui.Cmd|ui.Shift, ui.KeyC)
	if !tt.HasText("Copy failed: clipboard unavailable") {
		t.Fatalf("expected inline error notice on clipboard failure; texts = %q", tt.Texts())
	}
	copyErr = nil
	tt.Advance(3600 * time.Millisecond)
	if app.Notice.Peek().Text != "" {
		t.Fatalf("expected notice to auto-clear after 3.5s, got %q", app.Notice.Peek().Text)
	}

	// Selection pre-fill on Cmd+F.
	app.ActiveTabPeek().editor.SetTextSelection(0, 5)
	tt.Key(ui.Cmd, ui.KeyF)
	if !app.FindOpen.Peek() || app.FindQuery.Peek() != "Hello" {
		t.Fatalf("Cmd+F did not pre-fill selection: open=%v query=%q", app.FindOpen.Peek(), app.FindQuery.Peek())
	}
	if !tt.HasText("1 / 3") {
		t.Fatalf("expected '1 / 3' match counter; texts = %q", tt.Texts())
	}

	// Cmd+G -> next match (2 / 3), Cmd+Shift+G -> previous match (1 / 3), wrap to (3 / 3).
	tt.Key(ui.Cmd, ui.KeyG)
	if !tt.HasText("2 / 3") {
		t.Fatalf("Cmd+G did not advance to '2 / 3'; texts = %q", tt.Texts())
	}
	tt.Key(ui.Cmd|ui.Shift, ui.KeyG)
	if !tt.HasText("1 / 3") {
		t.Fatalf("Cmd+Shift+G did not return to '1 / 3'; texts = %q", tt.Texts())
	}
	tt.Key(ui.Cmd|ui.Shift, ui.KeyG)
	if !tt.HasText("3 / 3") {
		t.Fatalf("Cmd+Shift+G did not wrap to '3 / 3'; texts = %q", tt.Texts())
	}

	// Escape closes Find bar.
	tt.Key(0, ui.KeyEscape)
	if app.FindOpen.Peek() {
		t.Fatalf("Escape did not close Find bar")
	}

	// Double-click tab title to rename inline, type "Ideas", Enter commits.
	box, ok := tt.Find("Untitled")
	if !ok {
		t.Fatalf("could not find 'Untitled' tab title")
	}
	center := ui.Point{X: box.X + box.W/2, Y: box.Y + box.H/2}
	tt.ClickCount(center, 1)
	tt.ClickCount(center, 2)
	if !app.ActiveTabPeek().renaming.Peek() {
		t.Fatalf("double-click did not enter inline rename mode")
	}
	tt.Type("Ideas")
	tt.Key(0, ui.KeyEnter)
	if got := app.ActiveTabPeek().Title.Peek(); got != "Ideas" {
		t.Fatalf("inline rename got %q, want 'Ideas'", got)
	}

	// Double-click again and press Escape to cancel rename.
	boxIdeas, ok := tt.Find("Ideas")
	if !ok {
		t.Fatalf("could not find 'Ideas' tab title")
	}
	ideasCenter := ui.Point{X: boxIdeas.X + boxIdeas.W/2, Y: boxIdeas.Y + boxIdeas.H/2}
	tt.ClickCount(ideasCenter, 1)
	tt.ClickCount(ideasCenter, 2)
	if !app.ActiveTabPeek().renaming.Peek() {
		t.Fatalf("second double-click did not enter inline rename mode")
	}
	tt.Type("CanceledName")
	tt.Key(0, ui.KeyEscape)
	if app.ActiveTabPeek().renaming.Peek() || app.ActiveTabPeek().Title.Peek() != "Ideas" {
		t.Fatalf("Escape should cancel rename: renaming=%v title=%q", app.ActiveTabPeek().renaming.Peek(), app.ActiveTabPeek().Title.Peek())
	}

	// Open Settings via Cmd+, and verify font/custom font fallback + Enter closes Settings.
	tt.Key(ui.Cmd, ui.KeyComma)
	if !app.SettingsOpen.Peek() {
		t.Fatalf("Cmd+, did not open Settings")
	}
	if err := tt.Click("Mono"); err != nil {
		t.Fatalf("Click Mono preset: %v", err)
	}
	if app.EffectiveFont() != "monospace" {
		t.Errorf("EffectiveFont = %q, want monospace", app.EffectiveFont())
	}
	if err := tt.Click("Custom font family"); err != nil {
		t.Fatalf("Focus custom font input: %v", err)
	}
	tt.Type("Georgia")
	if app.EffectiveFont() != "Georgia, monospace" {
		t.Errorf("EffectiveFont = %q, want 'Georgia, monospace'", app.EffectiveFont())
	}
	tt.Key(0, ui.KeyEnter)
	if app.SettingsOpen.Peek() {
		t.Errorf("Enter in custom font input did not close Settings")
	}

	assertReactiveClean(t, tt)
}

func TestHeadlessTabOverflowAddButtonStaysPinned(t *testing.T) {
	app := NewAppState(DefaultSession(), "")
	for range 15 {
		app.NewTab()
	}
	tt := ui.NewTesterWith(app.View, 900, 640, ui.TesterOptions{Dark: true})
	t.Cleanup(tt.Close)

	addBox, ok := tt.Find("New Tab")
	if !ok {
		t.Fatalf("could not find 'New Tab' button")
	}
	rightEdge := addBox.X + addBox.W
	if rightEdge > 900-34 || rightEdge < 800 {
		t.Fatalf("expected '+' button pinned inside window with right drag margin (~864), got box=%+v (right=%.1f)", addBox, rightEdge)
	}

	assertReactiveClean(t, tt)
}

func TestRenderVisualSnapshots(t *testing.T) {
	if os.Getenv("LETTERS_RENDER_PREVIEWS") == "" {
		return
	}
	sess := Session{
		Version:     sessionVersion,
		ActiveTabID: 1,
		Tabs: []SessionTab{
			{
				ID:         1,
				Title:      "Think different",
				FilePath:   "/tmp/think.txt",
				Dirty:      true,
				LastEdited: time.Now().Add(-12 * time.Minute).Unix(),
				Content: "Here's to the crazy ones. The misfits. The rebels. The troublemakers. The round pegs in the square holes. The ones who see things differently.\n\n" +
					"They're not fond of rules. And they have no respect for the status quo. You can quote them, disagree with them, glorify or vilify them. About the only thing you can't do is ignore them.\n\n" +
					"Because they change things. They push the human race forward. And while some may see them as the crazy ones, we see genius.",
			},
			{ID: 2, Title: "AI prompts", Content: "Draft prompts"},
			{ID: 3, Title: "Thoughts", Content: "Daily thoughts"},
		},
		Settings: DefaultSettings(),
	}
	app := NewAppState(sess, "")
	tt := ui.NewTesterWith(app.View, 900, 640, ui.TesterOptions{Dark: true})
	t.Cleanup(tt.Close)

	savePNG := func(name string) {
		f, err := os.Create(filepath.Join("/tmp", name))
		if err != nil {
			t.Fatal(err)
		}
		defer f.Close()
		if err := png.Encode(f, tt.Image()); err != nil {
			t.Fatal(err)
		}
	}

	savePNG("letters-preview-dark.png")
	tt.Key(ui.Cmd, ui.KeyF)
	tt.Type("crazy")
	savePNG("letters-preview-find.png")
	tt.Key(0, ui.KeyEscape)
	_ = tt.Click("Settings")
	savePNG("letters-preview-settings.png")
	_ = tt.Click("Light")
	savePNG("letters-preview-light.png")
}
