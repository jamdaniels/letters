package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestDecodeAndEncodeTextEncodings(t *testing.T) {
	sample := "Hello, café ✨\nSecond line — 日本語"

	encodings := []TextEncoding{
		EncodingUTF8,
		EncodingUTF8BOM,
		EncodingUTF16LE,
		EncodingUTF16BE,
	}
	for _, enc := range encodings {
		t.Run(string(enc), func(t *testing.T) {
			encoded := EncodeText(sample, enc)
			gotText, gotEnc, err := DecodeText(encoded)
			if err != nil {
				t.Fatalf("DecodeText(%s): %v", enc, err)
			}
			if gotEnc != enc {
				t.Errorf("encoding = %q, want %q", gotEnc, enc)
			}
			if gotText != sample {
				t.Errorf("text = %q, want %q", gotText, sample)
			}
			if reEncoded := EncodeText(gotText, gotEnc); !bytes.Equal(reEncoded, encoded) {
				t.Errorf("round-trip bytes mismatch for %s", enc)
			}
		})
	}

	// Binary NUL byte rejection (raw bytes).
	if _, _, err := DecodeText([]byte("hello\x00world")); err == nil || !strings.Contains(err.Error(), "not a plain-text file") {
		t.Errorf("raw NUL error = %v, want 'not a plain-text file'", err)
	}

	// Binary NUL rune rejection inside UTF-16 LE and BE.
	utf16LENul := []byte{0xFF, 0xFE, 'A', 0x00, 0x00, 0x00}
	if _, _, err := DecodeText(utf16LENul); err == nil || !strings.Contains(err.Error(), "not a plain-text file") {
		t.Errorf("UTF-16 LE NUL error = %v, want 'not a plain-text file'", err)
	}
	utf16BENul := []byte{0xFE, 0xFF, 0x00, 'A', 0x00, 0x00}
	if _, _, err := DecodeText(utf16BENul); err == nil || !strings.Contains(err.Error(), "not a plain-text file") {
		t.Errorf("UTF-16 BE NUL error = %v, want 'not a plain-text file'", err)
	}

	// Invalid UTF-8 (with and without BOM).
	if _, _, err := DecodeText([]byte{0x80, 0xFF, 0xFE}); err == nil || !strings.Contains(err.Error(), "only UTF-8 and UTF-16 files are supported") {
		t.Errorf("invalid UTF-8 error = %v", err)
	}
	if _, _, err := DecodeText([]byte{0xEF, 0xBB, 0xBF, 0xC3, 0x28}); err == nil || !strings.Contains(err.Error(), "only UTF-8 and UTF-16 files are supported") {
		t.Errorf("invalid UTF-8 BOM error = %v", err)
	}

	// Odd-length UTF-16 and unpaired surrogates.
	if _, _, err := DecodeText([]byte{0xFF, 0xFE, 'A'}); err == nil || !strings.Contains(err.Error(), "only UTF-8 and UTF-16 files are supported") {
		t.Errorf("odd UTF-16 error = %v", err)
	}
	// Unpaired high surrogate (0xD800) in UTF-16 LE.
	if _, _, err := DecodeText([]byte{0xFF, 0xFE, 0x00, 0xD8, 'A', 0x00}); err == nil || !strings.Contains(err.Error(), "only UTF-8 and UTF-16 files are supported") {
		t.Errorf("unpaired high surrogate error = %v", err)
	}
	// Unpaired low surrogate (0xDC00) in UTF-16 BE.
	if _, _, err := DecodeText([]byte{0xFE, 0xFF, 0xDC, 0x00}); err == nil || !strings.Contains(err.Error(), "only UTF-8 and UTF-16 files are supported") {
		t.Errorf("unpaired low surrogate error = %v", err)
	}
}

func TestReadAndWriteDocumentConflictSafety(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "note.txt")

	// Missing file returns (nil, nil) from ReadDocumentIfExists.
	if doc, err := ReadDocumentIfExists(path); err != nil || doc != nil {
		t.Fatalf("ReadDocumentIfExists missing = (%+v, %v), want (nil, nil)", doc, err)
	}

	// Write initial UTF-16 LE file.
	v1, outcome, err := WriteDocument(path, "First version", EncodingUTF16LE, nil, false)
	if err != nil || outcome != WriteOK || v1 == nil {
		t.Fatalf("initial WriteDocument = (%+v, %v, %v)", v1, outcome, err)
	}

	doc, err := ReadDocument(path)
	if err != nil {
		t.Fatalf("ReadDocument: %v", err)
	}
	if doc.Text != "First version" || doc.Encoding != EncodingUTF16LE || !FileVersionsEqual(doc.Version, v1) {
		t.Fatalf("ReadDocument mismatch: %+v vs v1=%+v", doc, v1)
	}

	// Simulate an external edit changing size (and mtime) on disk.
	externalBytes := EncodeText("Modified externally with longer content", EncodingUTF16LE)
	if err := os.WriteFile(path, externalBytes, 0o644); err != nil {
		t.Fatal(err)
	}

	// Save with stale version and overwrite=false must report WriteConflict and leave file untouched!
	vConflict, outcome, err := WriteDocument(path, "My stale edit", EncodingUTF16LE, doc.Version, false)
	if err != nil || outcome != WriteConflict || vConflict != nil {
		t.Fatalf("stale WriteDocument = (%+v, %v, %v), want (nil, WriteConflict, nil)", vConflict, outcome, err)
	}
	afterConflict, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(afterConflict, externalBytes) {
		t.Fatalf("WriteConflict modified file on disk")
	}

	// Explicit overwrite=true writes and preserves UTF-16 LE encoding.
	v2, outcome, err := WriteDocument(path, "Forced overwrite", EncodingUTF16LE, doc.Version, true)
	if err != nil || outcome != WriteOK || v2 == nil {
		t.Fatalf("overwrite WriteDocument = (%+v, %v, %v)", v2, outcome, err)
	}
	reloaded, err := ReadDocument(path)
	if err != nil {
		t.Fatal(err)
	}
	if reloaded.Text != "Forced overwrite" || reloaded.Encoding != EncodingUTF16LE {
		t.Errorf("reloaded after overwrite = %+v", reloaded)
	}

	// ReadFilesForOpen skips missing files and directories, returns regular files.
	subDir := filepath.Join(dir, "subdir")
	if err := os.Mkdir(subDir, 0o755); err != nil {
		t.Fatal(err)
	}
	binPath := filepath.Join(dir, "bin.dat")
	if err := os.WriteFile(binPath, []byte{0x00, 0x01, 0x02}, 0o644); err != nil {
		t.Fatal(err)
	}
	results := ReadFilesForOpen([]string{
		filepath.Join(dir, "missing.txt"),
		subDir,
		path,
		binPath,
	})
	if len(results) != 2 {
		t.Fatalf("ReadFilesForOpen returned %d results, want 2: %+v", len(results), results)
	}
	if results[0].Path != path || results[0].Err != nil || results[0].Doc.Text != "Forced overwrite" {
		t.Errorf("results[0] = %+v", results[0])
	}
	if results[1].Path != binPath || results[1].Err == nil || !strings.Contains(results[1].Err.Error(), "bin.dat") {
		t.Errorf("results[1] = %+v", results[1])
	}
}

func TestDiskQueueFIFOAndDrain(t *testing.T) {
	q := NewDiskQueue()

	var (
		mu    sync.Mutex
		order []int
	)
	const count = 25
	for i := 0; i < count; i++ {
		n := i
		ok := q.Enqueue(func() {
			if n == 0 {
				time.Sleep(15 * time.Millisecond)
			}
			mu.Lock()
			order = append(order, n)
			mu.Unlock()
		})
		if !ok {
			t.Fatalf("Enqueue(%d) returned false on open queue", n)
		}
	}

	q.Drain(2 * time.Second)

	mu.Lock()
	if len(order) != count {
		t.Fatalf("executed %d jobs after Drain, want %d", len(order), count)
	}
	for i, got := range order {
		if got != i {
			t.Fatalf("order[%d] = %d, want %d (FIFO broken)", i, got, i)
		}
	}
	mu.Unlock()

	q.Close()
	if q.Enqueue(func() {}) {
		t.Errorf("Enqueue returned true after Close")
	}
}

func TestLoadSessionSafeRecoveryAndReadOnlyGuard(t *testing.T) {
	dir := t.TempDir()
	sessPath := filepath.Join(dir, "mygo-session.json")
	backupPath := BackupPath(sessPath)
	if filepath.Base(backupPath) != "mygo-session.backup.json" {
		t.Fatalf("BackupPath = %q", backupPath)
	}

	// 1. Clean save & clean load returns BackupBytes.
	want := Session{
		Version:     sessionVersion,
		ActiveTabID: 2,
		Tabs: []SessionTab{
			{ID: 1, Title: "Scratch", Content: "hello"},
			{ID: 2, Title: "doc.txt", FilePath: "/tmp/doc.txt", Dirty: true, Encoding: EncodingUTF16LE},
		},
		Settings: Settings{Theme: ThemeDark, FontSize: 17, FontFamily: FontMono},
	}
	if err := SaveSession(sessPath, want); err != nil {
		t.Fatalf("SaveSession: %v", err)
	}
	clean := LoadSessionSafe(sessPath)
	if clean.ProblemTitle != "" || clean.ReadOnly || len(clean.BackupBytes) == 0 {
		t.Fatalf("unexpected clean load: title=%q readOnly=%v backupLen=%d", clean.ProblemTitle, clean.ReadOnly, len(clean.BackupBytes))
	}
	if err := WriteFileAtomic(backupPath, clean.BackupBytes); err != nil {
		t.Fatalf("write backup: %v", err)
	}

	// 2. Missing main file restores from backup.
	if err := os.Remove(sessPath); err != nil {
		t.Fatal(err)
	}
	fromMissing := LoadSessionSafe(sessPath)
	if fromMissing.ProblemTitle != "Session restored from backup" || fromMissing.ProblemDetail != "The session file was missing." {
		t.Errorf("missing->backup notice = (%q, %q)", fromMissing.ProblemTitle, fromMissing.ProblemDetail)
	}
	if fromMissing.ReadOnly || len(fromMissing.Session.Tabs) != 2 || fromMissing.Session.Tabs[1].Encoding != EncodingUTF16LE {
		t.Errorf("restored session mismatch: %+v", fromMissing.Session)
	}

	// 3. Corrupt main file with valid backup preserves damaged copy and restores backup.
	corruptData := []byte("{not valid json")
	if err := os.WriteFile(sessPath, corruptData, 0o644); err != nil {
		t.Fatal(err)
	}
	fromCorrupt := LoadSessionSafe(sessPath)
	if fromCorrupt.ProblemTitle != "Session restored from backup" || fromCorrupt.ProblemDetail != "The session file was damaged. A copy was kept." {
		t.Errorf("corrupt->backup notice = (%q, %q)", fromCorrupt.ProblemTitle, fromCorrupt.ProblemDetail)
	}
	if fromCorrupt.ReadOnly || len(fromCorrupt.Session.Tabs) != 2 {
		t.Errorf("corrupt->backup session mismatch: %+v", fromCorrupt)
	}
	damagedMatches, err := filepath.Glob(filepath.Join(dir, "mygo-session.damaged-*.json"))
	if err != nil || len(damagedMatches) != 1 {
		t.Fatalf("expected 1 damaged copy, got %v (err=%v)", damagedMatches, err)
	}
	gotDamaged, err := os.ReadFile(damagedMatches[0])
	if err != nil || !bytes.Equal(gotDamaged, corruptData) {
		t.Errorf("damaged copy contents mismatch: %q", string(gotDamaged))
	}

	// 4. Corrupt main file with no valid backup preserves damaged copy and starts fresh.
	if err := os.Remove(backupPath); err != nil {
		t.Fatal(err)
	}
	noBackup := LoadSessionSafe(sessPath)
	if noBackup.ProblemTitle != "Couldn't restore your session" || noBackup.ProblemDetail != "A copy of the damaged session was kept." {
		t.Errorf("corrupt no-backup notice = (%q, %q)", noBackup.ProblemTitle, noBackup.ProblemDetail)
	}
	if noBackup.ReadOnly || len(noBackup.Session.Tabs) != 1 || noBackup.Session.Tabs[0].Title != DefaultTitle {
		t.Errorf("expected fresh default session: %+v", noBackup)
	}

	// 5. PreserveDamaged collision suffixing (-2, -3).
	fixedTime := time.Date(2026, 4, 15, 12, 30, 45, 0, time.UTC)
	d1, err := PreserveDamaged(sessPath, fixedTime)
	if err != nil || !strings.HasSuffix(d1, "mygo-session.damaged-20260415T123045.json") {
		t.Fatalf("PreserveDamaged #1 = %q, err=%v", d1, err)
	}
	d2, err := PreserveDamaged(sessPath, fixedTime)
	if err != nil || !strings.HasSuffix(d2, "mygo-session.damaged-20260415T123045-2.json") {
		t.Fatalf("PreserveDamaged #2 = %q, err=%v", d2, err)
	}
	d3, err := PreserveDamaged(sessPath, fixedTime)
	if err != nil || !strings.HasSuffix(d3, "mygo-session.damaged-20260415T123045-3.json") {
		t.Fatalf("PreserveDamaged #3 = %q, err=%v", d3, err)
	}

	// 6. Read-only guard when damaged session cannot be copied aside.
	roDir := filepath.Join(dir, "readonly")
	if err := os.Mkdir(roDir, 0o755); err != nil {
		t.Fatal(err)
	}
	roSess := filepath.Join(roDir, "mygo-session.json")
	if err := os.WriteFile(roSess, []byte("{corrupt"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(roDir, 0o555); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = os.Chmod(roDir, 0o755)
	})

	roLoad := LoadSessionSafe(roSess)
	if !roLoad.ReadOnly {
		t.Fatalf("expected ReadOnly=true when PreserveDamaged fails")
	}
	if roLoad.ProblemTitle != "Couldn't restore your session" || roLoad.ProblemDetail != "Letters won't overwrite it, so changes made now won't be kept." {
		t.Errorf("read-only notice = (%q, %q)", roLoad.ProblemTitle, roLoad.ProblemDetail)
	}
}

func TestPushClosedTabScratchpadRetentionAndCap(t *testing.T) {
	var closed []ClosedTab

	// Empty scratchpad is skipped.
	closed = PushClosedTab(closed, SessionTab{ID: 1, Title: DefaultTitle, Content: ""}, 0)
	if len(closed) != 0 {
		t.Fatalf("empty scratchpad should be skipped, got %+v", closed)
	}

	// Non-empty scratchpad at start is retained in full.
	closed = PushClosedTab(closed, SessionTab{ID: 2, Title: "Early Note", Content: "Keep me forever", LastEdited: 123}, 0)

	// Push 25 disk-backed tabs (more than ClosedFileLimit = 20) plus another scratchpad in the middle.
	for i := 1; i <= 25; i++ {
		if i == 10 {
			closed = PushClosedTab(closed, SessionTab{ID: 99, Title: "Mid Note", Content: "Also keep me"}, 2)
		}
		closed = PushClosedTab(closed, SessionTab{
			ID:           100 + i,
			Title:        "file.txt",
			Content:      "cached body that should be cleared",
			FilePath:     filepath.Join("/tmp", "file-"+string(rune('A'+i-1))+".txt"),
			Dirty:        true,
			DeferredLoad: true,
			DiskVersion:  &FileVersion{ModTimeUnixNano: 1000, Size: 42},
		}, i)
	}

	diskCount := 0
	var scratchTitles []string
	var diskPaths []string
	for _, entry := range closed {
		if entry.Tab.FilePath == "" {
			scratchTitles = append(scratchTitles, entry.Tab.Title)
		} else {
			diskCount++
			diskPaths = append(diskPaths, filepath.Base(entry.Tab.FilePath))
			if entry.Tab.Content != "" || entry.Tab.Dirty || entry.Tab.DeferredLoad || entry.Tab.DiskVersion != nil {
				t.Errorf("disk-backed closed tab retained transient state: %+v", entry.Tab)
			}
		}
	}

	if diskCount != ClosedFileLimit {
		t.Fatalf("diskCount = %d, want %d", diskCount, ClosedFileLimit)
	}
	if len(scratchTitles) != 2 || scratchTitles[0] != "Early Note" || scratchTitles[1] != "Mid Note" {
		t.Fatalf("scratchpads were dropped or reordered: %v", scratchTitles)
	}
	// Oldest 5 disk files (A..E) should have been evicted; first remaining disk file should be F (6th).
	if diskPaths[0] != "file-F.txt" || diskPaths[len(diskPaths)-1] != "file-Y.txt" {
		t.Errorf("unexpected remaining disk files: first=%q last=%q", diskPaths[0], diskPaths[len(diskPaths)-1])
	}
}

func TestDefaultSessionPathEnvOverride(t *testing.T) {
	t.Setenv("LETTERS_SESSION_PATH", "/custom/letters.json")
	got, err := DefaultSessionPath()
	if err != nil || got != "/custom/letters.json" {
		t.Fatalf("DefaultSessionPath with env = (%q, %v)", got, err)
	}

	t.Setenv("LETTERS_SESSION_PATH", "")
	gotDefault, err := DefaultSessionPath()
	if err != nil {
		t.Fatalf("DefaultSessionPath default err: %v", err)
	}
	if filepath.Base(gotDefault) != "mygo-session.json" || filepath.Base(filepath.Dir(gotDefault)) != "Letters" {
		t.Errorf("DefaultSessionPath default = %q, want .../Letters/mygo-session.json", gotDefault)
	}
}
