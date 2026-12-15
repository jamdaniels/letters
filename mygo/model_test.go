package main

import (
	"strings"
	"testing"
	"time"

	"github.com/egoist/mygo/ui"
)

func TestEffectiveFontFamilyFallback(t *testing.T) {
	cases := []struct {
		preset FontPreset
		custom string
		want   string
	}{
		{FontSans, "", "sans-serif"},
		{FontMono, "", "monospace"},
		{FontSerif, "", "serif"},
		{FontPreset("invalid"), "", "sans-serif"},
		{FontSans, "  Georgia  ", "Georgia, sans-serif"},
		{FontMono, "JetBrains Mono", "JetBrains Mono, monospace"},
		{FontSerif, "Charter", "Charter, serif"},
		{FontMono, "   ", "monospace"},
	}
	for _, tc := range cases {
		if got := EffectiveFontFamily(tc.preset, tc.custom); got != tc.want {
			t.Errorf("EffectiveFontFamily(%q, %q) = %q, want %q", tc.preset, tc.custom, got, tc.want)
		}
	}
}

func TestFingerprintStringAndSnapshot(t *testing.T) {
	large := strings.Repeat("The quick brown fox jumps over the lazy dog — Café ✨\n", 4000)
	samples := []string{
		"",
		"a",
		"Hello, Letters!",
		"Café résumé STRAẞE İstanbul ✨😀",
		large,
	}

	seen := make(map[ContentFingerprint]string, len(samples))
	for _, s := range samples {
		fpStr := FingerprintString(s)
		snap := ui.NewTextBuffer(s).Snapshot()
		fpSnap := FingerprintSnapshot(snap)

		if fpStr != fpSnap {
			t.Errorf("len=%d: FingerprintString = %+v, FingerprintSnapshot = %+v", len(s), fpStr, fpSnap)
		}
		if fpStr.ByteLen != len(s) {
			t.Errorf("len=%d: ByteLen = %d, want %d", len(s), fpStr.ByteLen, len(s))
		}
		if prev, dup := seen[fpStr]; dup {
			t.Errorf("hash collision between len=%d and len=%d", len(prev), len(s))
		}
		seen[fpStr] = s
	}

	// Zero-value TextSnapshot must match empty string fingerprint.
	var zeroSnap ui.TextSnapshot
	if got, want := FingerprintSnapshot(zeroSnap), FingerprintString(""); got != want {
		t.Errorf("zero TextSnapshot fingerprint = %+v, want %+v", got, want)
	}
}

func TestWordCountAndStreaming(t *testing.T) {
	cases := []struct {
		name string
		text string
		want int
	}{
		{"empty", "", 0},
		{"spaces", " \t\n\r\v\f ", 0},
		{"single", "hello", 1},
		{"ascii", "Hello, world!\nSecond\tline.", 4},
		{"unicode spaces", "alpha\u00a0beta\u2003gamma\u3000delta", 4},
		{"emoji and accents", "Café résumé ✨ 😀日本語", 4},
		{"invalid utf8 bytes", "foo \xff\xfe bar \xe2\x28\xa1 baz", 5},
		{"trailing incomplete utf8", "one two \xf0\x9f", 3},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := CountWords(tc.text); got != tc.want {
				t.Errorf("CountWords(%q) = %d, want %d", tc.text, got, tc.want)
			}
			if got := len(strings.Fields(tc.text)); got != tc.want {
				t.Errorf("strings.Fields(%q) = %d, want %d", tc.text, got, tc.want)
			}

			snap := ui.NewTextBuffer(tc.text).Snapshot()
			if got := CountWordsSnapshot(snap); got != tc.want {
				t.Errorf("CountWordsSnapshot(%q) = %d, want %d", tc.text, got, tc.want)
			}

			// Feed bytes in tiny chunk sizes to force multi-byte UTF-8 splits across writes.
			raw := []byte(tc.text)
			for _, chunkSize := range []int{1, 2, 3, 5} {
				var w wordCountWriter
				for off := 0; off < len(raw); off += chunkSize {
					end := off + chunkSize
					if end > len(raw) {
						end = len(raw)
					}
					if n, err := w.Write(raw[off:end]); err != nil || n != end-off {
						t.Fatalf("chunkSize=%d Write failed: n=%d err=%v", chunkSize, n, err)
					}
				}
				if got := w.finish(); got != tc.want {
					t.Errorf("chunkSize=%d wordCountWriter(%q) = %d, want %d", chunkSize, tc.text, got, tc.want)
				}
			}
		})
	}

	// Large multi-chunk TextSnapshot word count.
	large := strings.Repeat("Café naïve\u2003world ✨\n", 5000)
	snap := ui.NewTextBuffer(large).Snapshot()
	if got, want := CountWordsSnapshot(snap), 20000; got != want {
		t.Errorf("large CountWordsSnapshot = %d, want %d", got, want)
	}

	// Singular / plural formatting.
	if got := FormatWordCount(0); got != "0 words" {
		t.Errorf("FormatWordCount(0) = %q", got)
	}
	if got := FormatWordCount(1); got != "1 word" {
		t.Errorf("FormatWordCount(1) = %q", got)
	}
	if got := FormatWordCount(42); got != "42 words" {
		t.Errorf("FormatWordCount(42) = %q", got)
	}
}

func TestFindMatchesUnicodeAndASCII(t *testing.T) {
	// Fast ASCII path.
	asciiText := "The quick brown fox jumps over the lazy dog near THE river."
	asciiHits := FindMatches(asciiText, "the")
	wantASCII := []FindMatch{{0, 3}, {31, 34}, {49, 52}}
	if len(asciiHits) != len(wantASCII) {
		t.Fatalf("ASCII matches = %+v, want %+v", asciiHits, wantASCII)
	}
	for i := range wantASCII {
		if asciiHits[i] != wantASCII[i] {
			t.Errorf("ASCII match[%d] = %+v, want %+v", i, asciiHits[i], wantASCII[i])
		}
	}
	if ms := FindMatches("aaaa", "aa"); len(ms) != 2 || ms[0] != (FindMatch{0, 2}) || ms[1] != (FindMatch{2, 4}) {
		t.Errorf("ASCII non-overlapping = %+v", ms)
	}
	if ms := FindMatches("hi", "longer"); len(ms) != 0 {
		t.Errorf("query longer than text = %+v", ms)
	}

	// Unicode path with multi-byte runes, emoji prefix, İ, ẞ, Café, Kelvin sign K, and multiline query.
	text := "✨ First — “Straße” and ‘STRAẞE’\n" +
		"😀 Second: İstanbul and istanbul and Café\n" +
		"Third: CAFÉ and 300\u212a\n"
	runes := []rune(text)

	sliceMatch := func(m FindMatch) string {
		if m.Start < 0 || m.End > len(runes) || m.Start >= m.End {
			t.Fatalf("invalid rune range %+v for rune len %d", m, len(runes))
		}
		return string(runes[m.Start:m.End])
	}

	sharpS := FindMatches(text, "straße")
	if len(sharpS) != 2 || sliceMatch(sharpS[0]) != "Straße" || sliceMatch(sharpS[1]) != "STRAẞE" {
		t.Errorf("straße matches = %+v", sharpS)
	}

	istanbul := FindMatches(text, "istanbul")
	if len(istanbul) != 2 || sliceMatch(istanbul[0]) != "İstanbul" || sliceMatch(istanbul[1]) != "istanbul" {
		t.Errorf("istanbul matches = %+v", istanbul)
	}

	istanbulUpper := FindMatches(text, "İSTANBUL")
	if len(istanbulUpper) != 2 || sliceMatch(istanbulUpper[0]) != "İstanbul" || sliceMatch(istanbulUpper[1]) != "istanbul" {
		t.Errorf("İSTANBUL matches = %+v", istanbulUpper)
	}

	cafe := FindMatches(text, "CAFÉ")
	if len(cafe) != 2 || sliceMatch(cafe[0]) != "Café" || sliceMatch(cafe[1]) != "CAFÉ" {
		t.Errorf("CAFÉ matches = %+v", cafe)
	}

	kelvin := FindMatches(text, "300k")
	if len(kelvin) != 1 || sliceMatch(kelvin[0]) != "300\u212a" {
		t.Errorf("kelvin matches = %+v", kelvin)
	}

	multiline := FindMatches(text, "café\nthird: café")
	if len(multiline) != 1 || sliceMatch(multiline[0]) != "Café\nThird: CAFÉ" {
		t.Errorf("multiline matches = %+v", multiline)
	}
}

func TestHighlightWindowAndAnchor(t *testing.T) {
	// AnchorMatchIndex
	matches := []FindMatch{{5, 8}, {15, 18}, {30, 33}}
	anchorCases := []struct {
		offset int
		want   int
	}{
		{0, 0},
		{5, 0},
		{6, 1},
		{15, 1},
		{16, 2},
		{30, 2},
		{31, 0}, // past last match wraps to 0
	}
	for _, tc := range anchorCases {
		if got := AnchorMatchIndex(matches, tc.offset); got != tc.want {
			t.Errorf("AnchorMatchIndex(offset=%d) = %d, want %d", tc.offset, got, tc.want)
		}
	}
	if got := AnchorMatchIndex(nil, 10); got != 0 {
		t.Errorf("AnchorMatchIndex(nil, 10) = %d, want 0", got)
	}

	// HighlightWindow
	winCases := []struct {
		total, active, limit int
		wantStart, wantEnd   int
	}{
		{0, 0, MaxFindHighlights, 0, 0},
		{50, 10, 0, 0, 0},
		{50, 10, MaxFindHighlights, 0, 50},
		{500, 0, MaxFindHighlights, 0, 200},
		{500, 50, MaxFindHighlights, 0, 200},
		{500, 250, MaxFindHighlights, 150, 350},
		{500, 499, MaxFindHighlights, 300, 500},
		{500, -10, MaxFindHighlights, 0, 200},
		{500, 999, MaxFindHighlights, 300, 500},
		{10, 5, 1, 5, 6},
	}
	for _, tc := range winCases {
		gotS, gotE := HighlightWindow(tc.total, tc.active, tc.limit)
		if gotS != tc.wantStart || gotE != tc.wantEnd {
			t.Errorf("HighlightWindow(%d, %d, %d) = (%d, %d), want (%d, %d)",
				tc.total, tc.active, tc.limit, gotS, gotE, tc.wantStart, tc.wantEnd)
		}
	}
}

func TestEditedTimeFormattingAndMidnight(t *testing.T) {
	cet := time.FixedZone("CET", 3600)
	local := func(y int, m time.Month, d, hh, mm int) time.Time {
		return time.Date(y, m, d, hh, mm, 0, 0, cet)
	}

	now := local(2026, time.December, 13, 15, 1)

	cases := []struct {
		name      string
		edited    time.Time
		wantShort string
		wantFull  string
	}{
		{
			name:      "today",
			edited:    local(2026, time.December, 13, 9, 5),
			wantShort: "09:05",
			wantFull:  "Edited Sunday, 13 December 2026, 09:05",
		},
		{
			name:      "today from UTC converted to now location",
			edited:    time.Date(2026, time.December, 13, 8, 5, 0, 0, time.UTC),
			wantShort: "09:05",
			wantFull:  "Edited Sunday, 13 December 2026, 08:05",
		},
		{
			name:      "yesterday",
			edited:    local(2026, time.December, 12, 21, 45),
			wantShort: "Yesterday, 21:45",
			wantFull:  "Edited Saturday, 12 December 2026, 21:45",
		},
		{
			name:      "2 days ago",
			edited:    local(2026, time.December, 11, 10, 0),
			wantShort: "Fri, 10:00",
			wantFull:  "Edited Friday, 11 December 2026, 10:00",
		},
		{
			name:      "5 days ago",
			edited:    local(2026, time.December, 8, 18, 15),
			wantShort: "Tue, 18:15",
			wantFull:  "Edited Tuesday, 8 December 2026, 18:15",
		},
		{
			name:      "6 days ago",
			edited:    local(2026, time.December, 7, 8, 30),
			wantShort: "Mon, 08:30",
			wantFull:  "Edited Monday, 7 December 2026, 08:30",
		},
		{
			name:      "7 days ago",
			edited:    local(2026, time.December, 6, 11, 20),
			wantShort: "6 Dec 2026",
			wantFull:  "Edited Sunday, 6 December 2026, 11:20",
		},
		{
			name:      "previous year",
			edited:    local(2025, time.March, 14, 16, 45),
			wantShort: "14 Mar 2025",
			wantFull:  "Edited Friday, 14 March 2025, 16:45",
		},
		{
			name:      "future clock skew",
			edited:    local(2026, time.December, 15, 7, 10),
			wantShort: "15 Dec 2026",
			wantFull:  "Edited Tuesday, 15 December 2026, 07:10",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := FormatEditedShort(tc.edited, now); got != tc.wantShort {
				t.Errorf("FormatEditedShort = %q, want %q", got, tc.wantShort)
			}
			if got := FormatEditedFull(tc.edited); got != tc.wantFull {
				t.Errorf("FormatEditedFull = %q, want %q", got, tc.wantFull)
			}
		})
	}

	// Yesterday across midnight boundary (only 10 minutes apart, different calendar days).
	justAfterMidnight := local(2026, time.December, 13, 0, 5)
	justBeforeMidnight := local(2026, time.December, 12, 23, 55)
	if got := FormatEditedShort(justBeforeMidnight, justAfterMidnight); got != "Yesterday, 23:55" {
		t.Errorf("midnight boundary FormatEditedShort = %q, want %q", got, "Yesterday, 23:55")
	}

	// NextLocalMidnight normal & sub-second clamp.
	if got, want := NextLocalMidnight(local(2026, time.December, 13, 23, 30)), 30*time.Minute; got != want {
		t.Errorf("NextLocalMidnight(23:30) = %v, want %v", got, want)
	}
	subSec := time.Date(2026, time.December, 13, 23, 59, 59, 600_000_000, cet)
	if got := NextLocalMidnight(subSec); got != time.Second {
		t.Errorf("NextLocalMidnight(sub-second) = %v, want 1s clamp", got)
	}

	// DST transitions in America/New_York if tzdata is present.
	if ny, err := time.LoadLocation("America/New_York"); err == nil {
		// 2026-03-08 springs forward at 02:00 EST -> 03:00 EDT (23-hour day).
		springBefore := time.Date(2026, time.March, 8, 1, 0, 0, 0, ny)
		if got, want := NextLocalMidnight(springBefore), 22*time.Hour; got != want {
			t.Errorf("DST spring-forward NextLocalMidnight = %v, want %v", got, want)
		}
		// 2026-11-01 falls back at 02:00 EDT -> 01:00 EST (25-hour day).
		fallBefore := time.Date(2026, time.November, 1, 0, 30, 0, 0, ny)
		if got, want := NextLocalMidnight(fallBefore), 24*time.Hour+30*time.Minute; got != want {
			t.Errorf("DST fall-back NextLocalMidnight = %v, want %v", got, want)
		}
	}
}
