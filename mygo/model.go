package main

import (
	"fmt"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/egoist/mygo/ui"
)

const (
	DefaultTitle         = "Untitled"
	DefaultFontSize      = 15
	MinFontSize          = 12
	MaxFontSize          = 28
	InlineCleanFileLimit = 64 * 1024
	MaxFindHighlights    = 200
)

// ThemeMode selects the window color appearance.
type ThemeMode string

const (
	ThemeAuto  ThemeMode = "auto"
	ThemeDark  ThemeMode = "dark"
	ThemeLight ThemeMode = "light"
)

// NormalizeThemeMode clamps invalid/empty values to ThemeAuto.
func NormalizeThemeMode(m ThemeMode) ThemeMode {
	switch m {
	case ThemeDark, ThemeLight, ThemeAuto:
		return m
	default:
		return ThemeAuto
	}
}

// ThemeModeIndex returns the segmented-control index for a ThemeMode.
func ThemeModeIndex(m ThemeMode) int {
	switch NormalizeThemeMode(m) {
	case ThemeDark:
		return 1
	case ThemeLight:
		return 2
	default:
		return 0
	}
}

// ThemeModeFromIndex maps a segmented-control index back to a ThemeMode.
func ThemeModeFromIndex(i int) ThemeMode {
	switch i {
	case 1:
		return ThemeDark
	case 2:
		return ThemeLight
	default:
		return ThemeAuto
	}
}

// FontPreset selects one of the built-in font families when no custom font is set.
type FontPreset string

const (
	FontSans  FontPreset = "sans"
	FontMono  FontPreset = "mono"
	FontSerif FontPreset = "serif"
)

// NormalizeFontPreset clamps invalid/empty values to FontSans.
func NormalizeFontPreset(p FontPreset) FontPreset {
	switch p {
	case FontSans, FontMono, FontSerif:
		return p
	default:
		return FontSans
	}
}

// FontPresetIndex returns the segmented-control index for a FontPreset.
func FontPresetIndex(p FontPreset) int {
	switch NormalizeFontPreset(p) {
	case FontMono:
		return 1
	case FontSerif:
		return 2
	default:
		return 0
	}
}

// FontPresetFromIndex maps a segmented-control index back to a FontPreset.
func FontPresetFromIndex(i int) FontPreset {
	switch i {
	case 1:
		return FontMono
	case 2:
		return FontSerif
	default:
		return FontSans
	}
}

// Settings holds persisted user preferences.
type Settings struct {
	Theme      ThemeMode  `json:"theme"`
	FontSize   int        `json:"fontSize"`
	FontFamily FontPreset `json:"fontFamily"`
	CustomFont string     `json:"customFont,omitempty"`
}

// DefaultSettings returns the initial v0.1 defaults.
func DefaultSettings() Settings {
	return Settings{
		Theme:      ThemeAuto,
		FontSize:   DefaultFontSize,
		FontFamily: FontSans,
		CustomFont: "",
	}
}

// ClampFontSize constrains size to [MinFontSize, MaxFontSize], defaulting to DefaultFontSize if <= 0.
func ClampFontSize(size int) int {
	if size <= 0 {
		return DefaultFontSize
	}
	if size < MinFontSize {
		return MinFontSize
	}
	if size > MaxFontSize {
		return MaxFontSize
	}
	return size
}

// Normalize sanitizes loaded settings values into valid ranges.
func (st Settings) Normalize() Settings {
	st.Theme = NormalizeThemeMode(st.Theme)
	st.FontSize = ClampFontSize(st.FontSize)
	st.FontFamily = NormalizeFontPreset(st.FontFamily)
	st.CustomFont = strings.TrimSpace(st.CustomFont)
	return st
}

// EffectiveFontFamily resolves the font family stack passed to style.Font.
// A non-empty custom font takes precedence and falls back to the preset family.
func EffectiveFontFamily(preset FontPreset, custom string) string {
	var fallback string
	switch NormalizeFontPreset(preset) {
	case FontMono:
		fallback = "monospace"
	case FontSerif:
		fallback = "serif"
	default:
		fallback = "sans-serif"
	}
	if c := strings.TrimSpace(custom); c != "" {
		return c + ", " + fallback
	}
	return fallback
}

// ContentFingerprint identifies document content by 64-bit hash and byte length.
type ContentFingerprint struct {
	Hash    uint64
	ByteLen int
}

const (
	fnv64Offset uint64 = 0xcbf29ce484222325
	fnv64Prime  uint64 = 0x00000100000001b3
)

type fingerprintWriter struct {
	h uint64
	n int
}

func newFingerprintWriter() fingerprintWriter {
	return fingerprintWriter{h: fnv64Offset}
}

func (w *fingerprintWriter) Write(p []byte) (int, error) {
	h := w.h
	for _, b := range p {
		h ^= uint64(b)
		h *= fnv64Prime
	}
	w.h = h
	w.n += len(p)
	return len(p), nil
}

func (w *fingerprintWriter) WriteString(s string) (int, error) {
	h := w.h
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= fnv64Prime
	}
	w.h = h
	w.n += len(s)
	return len(s), nil
}

func (w *fingerprintWriter) sum() ContentFingerprint {
	h := w.h
	h ^= h >> 30
	h *= 0xbf58476d1ce4e5b9
	h ^= h >> 27
	h *= 0x94d049bb133111eb
	h ^= h >> 31
	return ContentFingerprint{
		Hash:    h,
		ByteLen: w.n,
	}
}

// FingerprintString hashes s using FNV-1a 64-bit with a SplitMix64 finalizer.
func FingerprintString(s string) ContentFingerprint {
	w := newFingerprintWriter()
	_, _ = w.WriteString(s)
	return w.sum()
}

// FingerprintSnapshot hashes a TextSnapshot by streaming its chunks without
// allocating a full string.
func FingerprintSnapshot(snap ui.TextSnapshot) ContentFingerprint {
	w := newFingerprintWriter()
	_, _ = snap.WriteTo(&w)
	return w.sum()
}

// CountWords counts whitespace-delimited words in text without allocating.
func CountWords(text string) int {
	words := 0
	inWord := false
	for i := 0; i < len(text); {
		b := text[i]
		if b < utf8.RuneSelf {
			if isASCIISpace(b) {
				inWord = false
			} else if !inWord {
				words++
				inWord = true
			}
			i++
			continue
		}
		r, size := utf8.DecodeRuneInString(text[i:])
		if unicode.IsSpace(r) {
			inWord = false
		} else if !inWord {
			words++
			inWord = true
		}
		i += size
	}
	return words
}

func isASCIISpace(b byte) bool {
	return b == ' ' || b == '\t' || b == '\n' || b == '\v' || b == '\f' || b == '\r'
}

type wordCountWriter struct {
	words      int
	inWord     bool
	pending    [utf8.UTFMax]byte
	pendingLen int
}

func (w *wordCountWriter) feedASCII(b byte) {
	if isASCIISpace(b) {
		w.inWord = false
	} else if !w.inWord {
		w.words++
		w.inWord = true
	}
}

func (w *wordCountWriter) feedRune(r rune) {
	if unicode.IsSpace(r) {
		w.inWord = false
	} else if !w.inWord {
		w.words++
		w.inWord = true
	}
}

func (w *wordCountWriter) Write(p []byte) (int, error) {
	total := len(p)
	if total == 0 {
		return 0, nil
	}

	for w.pendingLen > 0 {
		need := utf8.UTFMax - w.pendingLen
		if need > len(p) {
			need = len(p)
		}
		avail := w.pendingLen + need
		copy(w.pending[w.pendingLen:avail], p[:need])
		if !utf8.FullRune(w.pending[:avail]) {
			w.pendingLen = avail
			return total, nil
		}
		r, size := utf8.DecodeRune(w.pending[:avail])
		w.feedRune(r)
		if size >= w.pendingLen {
			p = p[size-w.pendingLen:]
			w.pendingLen = 0
		} else {
			copy(w.pending[:], w.pending[size:w.pendingLen])
			w.pendingLen -= size
		}
	}

	for len(p) > 0 {
		b := p[0]
		if b < utf8.RuneSelf {
			w.feedASCII(b)
			p = p[1:]
			continue
		}
		if !utf8.FullRune(p) {
			w.pendingLen = copy(w.pending[:], p)
			break
		}
		r, size := utf8.DecodeRune(p)
		w.feedRune(r)
		p = p[size:]
	}

	return total, nil
}

func (w *wordCountWriter) finish() int {
	for i := 0; i < w.pendingLen; {
		r, size := utf8.DecodeRune(w.pending[i:w.pendingLen])
		w.feedRune(r)
		i += size
	}
	w.pendingLen = 0
	return w.words
}

// CountWordsSnapshot counts words in a TextSnapshot by streaming its chunks
// without allocating a full string.
func CountWordsSnapshot(snap ui.TextSnapshot) int {
	var w wordCountWriter
	_, _ = snap.WriteTo(&w)
	return w.finish()
}

// FormatWordCount formats a word count label ("1 word" vs "N words").
func FormatWordCount(words int) string {
	if words == 1 {
		return "1 word"
	}
	return fmt.Sprintf("%d words", words)
}

// FindMatch represents a matched substring as a half-open rune interval [Start, End).
type FindMatch struct {
	Start int
	End   int
}

func isASCII(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] >= utf8.RuneSelf {
			return false
		}
	}
	return true
}

func asciiLower(b byte) byte {
	if b >= 'A' && b <= 'Z' {
		return b + ('a' - 'A')
	}
	return b
}

func findMatchesASCII(text, query string) []FindMatch {
	qLen := len(query)
	tLen := len(text)
	if qLen == 0 || qLen > tLen {
		return nil
	}

	first := asciiLower(query[0])
	var matches []FindMatch
	for i := 0; i <= tLen-qLen; {
		if asciiLower(text[i]) != first {
			i++
			continue
		}
		ok := true
		for j := 1; j < qLen; j++ {
			if asciiLower(text[i+j]) != asciiLower(query[j]) {
				ok = false
				break
			}
		}
		if ok {
			matches = append(matches, FindMatch{Start: i, End: i + qLen})
			i += qLen
		} else {
			i++
		}
	}
	return matches
}

type runeSpan struct {
	start int
	end   int
}

func findMatchesUnicodeChunk(
	chunk string,
	runeBase int,
	needle string,
	lowered *strings.Builder,
	byteToOrig *[]runeSpan,
	matches *[]FindMatch,
) int {
	lowered.Reset()
	*byteToOrig = (*byteToOrig)[:0]

	origRuneIdx := runeBase
	for _, r := range chunk {
		span := runeSpan{start: origRuneIdx, end: origRuneIdx + 1}
		if r < utf8.RuneSelf {
			lowered.WriteByte(asciiLower(byte(r)))
			*byteToOrig = append(*byteToOrig, span)
		} else {
			ls := strings.ToLower(string(r))
			lowered.WriteString(ls)
			for i := 0; i < len(ls); i++ {
				*byteToOrig = append(*byteToOrig, span)
			}
		}
		origRuneIdx++
	}

	hay := lowered.String()
	nLen := len(needle)
	searchFrom := 0
	for searchFrom < len(hay) {
		rel := strings.Index(hay[searchFrom:], needle)
		if rel < 0 {
			break
		}
		lStart := searchFrom + rel
		lEnd := lStart + nLen
		origStart := (*byteToOrig)[lStart].start
		origEnd := (*byteToOrig)[lEnd-1].end
		if origStart < origEnd {
			*matches = append(*matches, FindMatch{Start: origStart, End: origEnd})
		}
		searchFrom = lEnd
		for searchFrom < len(hay) && (*byteToOrig)[searchFrom].start < origEnd {
			searchFrom++
		}
	}

	return origRuneIdx
}

// FindMatches finds all non-overlapping, case-insensitive occurrences of query in text.
// Offsets are rune indices matching ui.TextAreaElement.SetTextSelection and ui.TextRange.
func FindMatches(text, query string) []FindMatch {
	if query == "" || text == "" {
		return nil
	}
	if isASCII(text) && isASCII(query) {
		return findMatchesASCII(text, query)
	}

	needle := strings.ToLower(query)
	if needle == "" {
		return nil
	}

	var (
		matches    []FindMatch
		lowered    strings.Builder
		byteToOrig []runeSpan
	)
	if !strings.ContainsAny(query, "\n\r") {
		runeBase := 0
		for rem := text; len(rem) > 0; {
			nl := strings.IndexByte(rem, '\n')
			var line string
			if nl >= 0 {
				line = rem[:nl+1]
				rem = rem[nl+1:]
			} else {
				line = rem
				rem = ""
			}
			runeBase = findMatchesUnicodeChunk(line, runeBase, needle, &lowered, &byteToOrig, &matches)
		}
		return matches
	}

	lowered.Grow(len(text))
	byteToOrig = make([]runeSpan, 0, len(text))
	findMatchesUnicodeChunk(text, 0, needle, &lowered, &byteToOrig, &matches)
	return matches
}

// AnchorMatchIndex returns the index of the first match with Start >= preferRuneOffset,
// or 0 if no match starts at or after preferRuneOffset.
func AnchorMatchIndex(matches []FindMatch, preferRuneOffset int) int {
	for i, m := range matches {
		if m.Start >= preferRuneOffset {
			return i
		}
	}
	return 0
}

// StepMatch moves the current match index by delta (+1 or -1) with wrap-around.
// Returns 0 if total <= 0.
func StepMatch(current, total, delta int) int {
	if total <= 0 {
		return 0
	}
	next := (current + delta) % total
	if next < 0 {
		next += total
	}
	return next
}

// ClampMatchIndex keeps an index within [0, total-1] (or 0 if total <= 0).
func ClampMatchIndex(current, total int) int {
	if total <= 0 {
		return 0
	}
	if current < 0 {
		return 0
	}
	if current >= total {
		return total - 1
	}
	return current
}

// HighlightWindow returns a half-open slice window [start, end) of at most limit
// matches centered around active.
func HighlightWindow(total, active, limit int) (start, end int) {
	if total <= 0 || limit <= 0 {
		return 0, 0
	}
	if total <= limit {
		return 0, total
	}
	center := ClampMatchIndex(active, total)
	start = center - limit/2
	if start < 0 {
		start = 0
	}
	if maxStart := total - limit; start > maxStart {
		start = maxStart
	}
	return start, start + limit
}

// SanitizeTabTitle trims whitespace and falls back to DefaultTitle when empty.
func SanitizeTabTitle(title string) string {
	t := strings.TrimSpace(title)
	if t == "" {
		return DefaultTitle
	}
	return t
}
