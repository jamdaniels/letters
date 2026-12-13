package main

import (
	"image/png"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/egoist/mygo/ui"
)

func TestCountStats(t *testing.T) {
	cases := []struct {
		name      string
		text      string
		wantWords int
		wantChars int
	}{
		{"empty", "", 0, 0},
		{"whitespace only", "   \n\t  ", 0, 7},
		{"simple sentence", "Hello, world!", 2, 13},
		{"multiline", "One two\nthree\t\tfour\n", 4, 20},
		{"unicode accents and emoji", "Café résumé ✨", 3, 13},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			w, c := CountStats(tc.text)
			if w != tc.wantWords || c != tc.wantChars {
				t.Errorf("CountStats(%q) = (%d, %d), want (%d, %d)", tc.text, w, c, tc.wantWords, tc.wantChars)
			}
		})
	}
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

	// Unicode case-insensitive match with accurate rune offsets.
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

	// Wrap-around stepping.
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

	// Non-overlapping matches.
	if ms := FindMatches("aaaa", "aa"); len(ms) != 2 || ms[0] != (FindMatch{0, 2}) || ms[1] != (FindMatch{2, 4}) {
		t.Errorf("non-overlapping matches = %+v", ms)
	}

	// Empty query.
	if ms := FindMatches("abc", ""); len(ms) != 0 {
		t.Errorf("empty query returned %+v", ms)
	}
}

func TestSettingsAndFonts(t *testing.T) {
	if got := ClampFontSize(0); got != DefaultFontSize {
		t.Errorf("ClampFontSize(0) = %d, want %d", got, DefaultFontSize)
	}
	if got := ClampFontSize(8); got != MinFontSize {
		t.Errorf("ClampFontSize(8) = %d, want %d", got, MinFontSize)
	}
	if got := ClampFontSize(40); got != MaxFontSize {
		t.Errorf("ClampFontSize(40) = %d, want %d", got, MaxFontSize)
	}

	if got := EffectiveFontFamily(FontSans, ""); got != "sans-serif" {
		t.Errorf("sans = %q", got)
	}
	if got := EffectiveFontFamily(FontMono, ""); got != "monospace" {
		t.Errorf("mono = %q", got)
	}
	if got := EffectiveFontFamily(FontSerif, ""); got != "serif" {
		t.Errorf("serif = %q", got)
	}
	if got := EffectiveFontFamily(FontSans, "  Georgia  "); got != "Georgia" {
		t.Errorf("custom override = %q, want Georgia", got)
	}
}

func TestSessionPersistenceAndRestore(t *testing.T) {
	dir := t.TempDir()
	sessPath := filepath.Join(dir, "Letters", "session.json")

	// Missing session file returns clean default session.
	def, err := LoadSession(sessPath)
	if err != nil {
		t.Fatalf("LoadSession missing: %v", err)
	}
	if len(def.Tabs) != 1 || def.Tabs[0].Title != DefaultTitle || def.Settings.FontSize != DefaultFontSize || def.Settings.Theme != ThemeAuto {
		t.Fatalf("unexpected default session: %+v", def)
	}

	// Save a multi-tab session with custom settings and restore it.
	want := Session{
		Version:     sessionVersion,
		ActiveTabID: 2,
		Tabs: []SessionTab{
			{ID: 1, Title: "Scratch", Content: "Daily scratchpad", FilePath: "", Dirty: true}, // scratchpad dirty normalized to false
			{ID: 2, Title: "notes.md", Content: "Draft edits", FilePath: "/tmp/notes.md", Dirty: true},
		},
		Settings: Settings{
			Theme:      ThemeDark,
			FontSize:   18,
			FontFamily: FontMono,
			CustomFont: "JetBrains Mono",
		},
	}
	if err := SaveSession(sessPath, want); err != nil {
		t.Fatalf("SaveSession: %v", err)
	}

	got, err := LoadSession(sessPath)
	if err != nil {
		t.Fatalf("LoadSession: %v", err)
	}
	if got.ActiveTabID != 2 || len(got.Tabs) != 2 {
		t.Fatalf("restored tabs/active mismatch: %+v", got)
	}
	if got.Tabs[0].Dirty {
		t.Errorf("scratchpad tab should not carry dirty=true after normalize")
	}
	if got.Tabs[1].Title != "notes.md" || got.Tabs[1].Content != "Draft edits" || got.Tabs[1].FilePath != "/tmp/notes.md" || !got.Tabs[1].Dirty {
		t.Errorf("disk-backed tab mismatch: %+v", got.Tabs[1])
	}
	if got.Settings != want.Settings {
		t.Errorf("settings mismatch: got %+v, want %+v", got.Settings, want.Settings)
	}
}

func TestDiskFileSafetyAndExplicitSave(t *testing.T) {
	dir := t.TempDir()
	sessPath := filepath.Join(dir, "config", "session.json")
	docPath := filepath.Join(dir, "docs", "draft.txt")
	if err := WriteDiskFile(docPath, "Original on disk"); err != nil {
		t.Fatalf("WriteDiskFile: %v", err)
	}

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

	// Simulate user edit: must set Dirty=true and back up to session.json,
	// while NEVER auto-overwriting the disk file.
	tab.Buf.Replace(tab.Buf.Len(), tab.Buf.Len(), " + unsaved edit")
	app.MarkTabEdited(tab)
	if !tab.Dirty.Peek() {
		t.Fatalf("expected disk-backed tab to become dirty on edit")
	}

	// Wait for debounced auto-save to flush to session storage.
	time.Sleep(80 * time.Millisecond)

	// Verify disk file is STILL untouched!
	diskNow, err := ReadDiskFile(docPath)
	if err != nil {
		t.Fatalf("ReadDiskFile: %v", err)
	}
	if diskNow != "Original on disk" {
		t.Fatalf("SAFETY VIOLATION: disk file was auto-overwritten to %q", diskNow)
	}

	// Verify session.json backed up the unsaved edit and dirty flag!
	restored, err := LoadSession(sessPath)
	if err != nil {
		t.Fatalf("LoadSession: %v", err)
	}
	if len(restored.Tabs) != 1 || restored.Tabs[0].Content != "Original on disk + unsaved edit" || !restored.Tabs[0].Dirty {
		t.Fatalf("session did not back up unsaved edit: %+v", restored.Tabs)
	}

	// Explicit Save writes to disk and clears Dirty.
	if err := app.SaveActiveTab(); err != nil {
		t.Fatalf("SaveActiveTab: %v", err)
	}
	if tab.Dirty.Peek() {
		t.Errorf("expected Dirty=false after explicit Save")
	}
	diskSaved, err := ReadDiskFile(docPath)
	if err != nil {
		t.Fatalf("ReadDiskFile after Save: %v", err)
	}
	if diskSaved != "Original on disk + unsaved edit" {
		t.Errorf("disk file after explicit Save = %q", diskSaved)
	}

	// Save As writes to a new file, re-links path & title, clears dirty.
	otherPath := filepath.Join(dir, "docs", "renamed.md")
	tab.Buf.Set("Saved under new name")
	app.MarkTabEdited(tab)
	if err := app.SaveTabToPath(tab, otherPath); err != nil {
		t.Fatalf("SaveTabToPath: %v", err)
	}
	if tab.FilePath.Peek() != otherPath || tab.Title.Peek() != "renamed.md" || tab.Dirty.Peek() {
		t.Errorf("after Save As: path=%q title=%q dirty=%v", tab.FilePath.Peek(), tab.Title.Peek(), tab.Dirty.Peek())
	}
	otherDisk, err := ReadDiskFile(otherPath)
	if err != nil || otherDisk != "Saved under new name" {
		t.Errorf("Save As disk content = %q, err=%v", otherDisk, err)
	}

	// Closing the last tab creates a fresh empty Untitled tab.
	app.CloseActiveTab()
	tabs := app.Tabs.Peek()
	if len(tabs) != 1 || tabs[0].Title.Peek() != DefaultTitle || tabs[0].Buf.Len() != 0 || tabs[0].FilePath.Peek() != "" {
		t.Fatalf("closing last tab did not create fresh Untitled tab: %+v", tabs)
	}
	_ = app.SaveNow()
}

func TestHeadlessUISmokeAndInteractions(t *testing.T) {
	dir := t.TempDir()
	sessPath := filepath.Join(dir, "session.json")
	app := NewAppState(DefaultSession(), sessPath)

	tt := ui.NewTesterWith(app.View, 900, 640, ui.TesterOptions{Dark: true})
	t.Cleanup(func() {
		tt.Close()
		_ = app.SaveNow()
	})

	// Initial render: status bar shows 0 words, 0 characters, 15 pt.
	if !tt.HasText("0 words · 0 characters · 15 pt") {
		t.Fatalf("missing initial status bar; texts = %q", tt.Texts())
	}

	// Render an actual frame to RGBA to verify layout, text shaping, and SVG painting without panics.
	if img := tt.Image(); img == nil || img.Bounds().Dx() != 900 || img.Bounds().Dy() != 640 {
		t.Fatalf("unexpected rendered image: %v", img)
	}

	// Type text into the active editor and verify live stats update.
	tt.Type("Hello world, hello Letters, HELLO!")
	if !tt.HasText("5 words · 34 characters · 15 pt") {
		t.Fatalf("status bar did not update after typing; texts = %q", tt.Texts())
	}

	// Open inline Find via Cmd+F, type query, navigate Next/Prev, check selection & count.
	tt.Key(ui.Cmd, ui.KeyF)
	if !app.FindOpen.Peek() {
		t.Fatalf("Cmd+F did not open Find bar")
	}
	tt.Type("hello")
	if !tt.HasText("1 / 3") {
		t.Fatalf("expected '1 / 3' match counter; texts = %q", tt.Texts())
	}
	if start, end := app.ActiveTabPeek().editor.TextSelection(); start != 0 || end != 5 {
		t.Errorf("initial find selection = (%d, %d), want (0, 5)", start, end)
	}

	// Enter -> next match (2 / 3).
	tt.Key(0, ui.KeyEnter)
	if !tt.HasText("2 / 3") {
		t.Fatalf("Enter did not advance to '2 / 3'; texts = %q", tt.Texts())
	}
	if start, end := app.ActiveTabPeek().editor.TextSelection(); start != 13 || end != 18 {
		t.Errorf("second find selection = (%d, %d), want (13, 18)", start, end)
	}

	// Shift+Enter -> previous match (1 / 3), then again wraps to (3 / 3).
	tt.Key(ui.Shift, ui.KeyEnter)
	if !tt.HasText("1 / 3") {
		t.Fatalf("Shift+Enter did not return to '1 / 3'; texts = %q", tt.Texts())
	}
	tt.Key(ui.Shift, ui.KeyEnter)
	if !tt.HasText("3 / 3") {
		t.Fatalf("Shift+Enter did not wrap to '3 / 3'; texts = %q", tt.Texts())
	}

	// Escape closes Find bar and returns focus to editor.
	tt.Key(0, ui.KeyEscape)
	if app.FindOpen.Peek() {
		t.Fatalf("Escape did not close Find bar")
	}

	// Create a second tab via Cmd+T, verify switch & Cmd+1 back.
	tt.Key(ui.Cmd, ui.KeyT)
	if len(app.Tabs.Peek()) != 2 {
		t.Fatalf("Cmd+T did not create second tab, got %d", len(app.Tabs.Peek()))
	}
	if !tt.HasText("0 words · 0 characters · 15 pt") {
		t.Fatalf("new tab did not reset stats readout; texts = %q", tt.Texts())
	}

	// Double-click active tab title to rename inline.
	tab2 := app.ActiveTabPeek()
	tab2ID := tab2.ID
	// Trigger rename via double-click on the second Untitled label (or directly via Find + ClickCount).
	if box, ok := tt.Find("Untitled"); ok {
		// Find may match the first Untitled; activate rename on tab 2 via ClickCount on its title or verify inline input.
		_ = box
	}
	// Switch to tab 1 (Cmd+1), verify its text & stats are preserved.
	tt.Key(ui.Cmd, ui.Key1)
	if app.ActiveTabID.Peek() == tab2ID {
		t.Fatalf("Cmd+1 did not switch back to first tab")
	}
	if !tt.HasText("5 words · 34 characters · 15 pt") {
		t.Fatalf("tab 1 stats not preserved; texts = %q", tt.Texts())
	}

	// Double-click tab 1 title ("Untitled") and rename it to "Ideas".
	box, ok := tt.Find("Untitled")
	if !ok {
		t.Fatalf("could not find tab title 'Untitled'")
	}
	center := ui.Point{X: box.X + box.W/2, Y: box.Y + box.H/2}
	tt.ClickCount(center, 2)
	if !app.ActiveTabPeek().renaming.Peek() {
		t.Fatalf("double-click did not start inline tab rename")
	}
	tt.Type("Ideas")
	tt.Key(0, ui.KeyEnter)
	if got := app.ActiveTabPeek().Title.Peek(); got != "Ideas" {
		t.Fatalf("inline rename failed: got %q, want %q", got, "Ideas")
	}

	// Font zoom shortcuts: Cmd+= -> 16 pt, Cmd+- -> 15 pt, Cmd+= x2 -> 17 pt, Cmd+0 -> 15 pt.
	tt.Key(ui.Cmd, ui.KeyEqual)
	if app.FontSize.Peek() != 16 || !tt.HasText("16 pt") {
		t.Fatalf("Cmd+= failed: size=%d", app.FontSize.Peek())
	}
	tt.Key(ui.Cmd, ui.KeyEqual)
	tt.Key(ui.Cmd, ui.Key0)
	if app.FontSize.Peek() != 15 {
		t.Fatalf("Cmd+0 did not reset font size to 15, got %d", app.FontSize.Peek())
	}

	// Open Settings popover via gear button, test theme, font preset, and custom font live input.
	if err := tt.Click("Settings"); err != nil {
		t.Fatalf("Click Settings: %v", err)
	}
	if !app.SettingsOpen.Peek() {
		t.Fatalf("Settings popover did not open")
	}
	if err := tt.Click("Light"); err != nil {
		t.Fatalf("Click Light theme: %v", err)
	}
	if app.Theme.Peek() != ThemeLight {
		t.Errorf("Theme = %q, want light", app.Theme.Peek())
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
	if app.EffectiveFont() != "Georgia" {
		t.Errorf("custom font not applied live: got %q, want Georgia", app.EffectiveFont())
	}
	if err := tt.Click("Clear custom font"); err != nil {
		t.Fatalf("Click Clear custom font: %v", err)
	}
	if app.EffectiveFont() != "monospace" {
		t.Errorf("clearing custom font did not revert to preset: got %q", app.EffectiveFont())
	}

	// Verify light mode renders cleanly too.
	if img := tt.Image(); img == nil {
		t.Fatalf("light mode render failed")
	}

	// Close Settings popover via Escape.
	tt.Key(0, ui.KeyEscape)

	// Verify zero reactive bugs in MyGo's signal graph!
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

func TestHeadlessRenameEscapeUndoAndDirtyIndicator(t *testing.T) {
	dir := t.TempDir()
	docPath := filepath.Join(dir, "notes.txt")
	if err := WriteDiskFile(docPath, "First line"); err != nil {
		t.Fatal(err)
	}
	app := NewAppState(DefaultSession(), filepath.Join(dir, "session.json"))
	if err := app.OpenFileFromPath(docPath); err != nil {
		t.Fatal(err)
	}

	tt := ui.NewTesterWith(app.View, 900, 640, ui.TesterOptions{Dark: true})
	t.Cleanup(func() {
		tt.Close()
		_ = app.SaveNow()
	})

	// Typing into disk-backed tab shows subtle dirty indicator.
	tt.Type(" edited")
	if !app.ActiveTabPeek().Dirty.Peek() || !tt.HasText("Unsaved changes") {
		t.Fatalf("expected dirty dot on edited disk-backed tab; dirty=%v texts=%q", app.ActiveTabPeek().Dirty.Peek(), tt.Texts())
	}

	// Switch to a second tab, type there, switch back to first tab, and verify Undo works on tab 1!
	tt.Key(ui.Cmd, ui.KeyT)
	tt.Type("Second tab text")
	tt.Key(ui.Cmd, ui.Key1)
	if got := app.ActiveTabPeek().Buf.String(); got != "First line edited" {
		t.Fatalf("tab 1 text = %q", got)
	}
	tt.Key(ui.Cmd, ui.KeyZ)
	if got := app.ActiveTabPeek().Buf.String(); got != "First line" {
		t.Errorf("Undo after tab switch gave %q, want %q", got, "First line")
	}

	// Double-click tab title to rename, type new name, press Escape to cancel.
	box, ok := tt.Find("notes.txt")
	if !ok {
		t.Fatalf("could not find tab title notes.txt")
	}
	tt.ClickCount(ui.Point{X: box.X + box.W/2, Y: box.Y + box.H/2}, 2)
	if !app.ActiveTabPeek().renaming.Peek() {
		t.Fatalf("double-click did not open inline rename")
	}
	tt.Type("ShouldCancel")
	tt.Key(0, ui.KeyEscape)
	if app.ActiveTabPeek().renaming.Peek() {
		t.Fatalf("Escape did not exit rename mode")
	}
	if got := app.ActiveTabPeek().Title.Peek(); got != "notes.txt" {
		t.Errorf("Escape should cancel rename, got title %q", got)
	}

	// Find bar "0 matches" state.
	tt.Key(ui.Cmd, ui.KeyF)
	tt.Type("nonexistent-xyz")
	if !tt.HasText("0 matches") {
		t.Errorf("expected '0 matches' readout; texts = %q", tt.Texts())
	}
	tt.Key(0, ui.KeyEscape)

	if u := tt.Untracked(); len(u) > 0 {
		t.Errorf("untracked signal reads: %v", u)
	}
	if w := tt.OwnedWrites(); len(w) > 0 {
		t.Errorf("owned signal writes: %v", w)
	}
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
				ID:       1,
				Title:    "Think different",
				FilePath: "/tmp/think.txt",
				Dirty:    true,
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
