package main

import (
	"strings"
	"unicode"
	"unicode/utf8"
)

const (
	DefaultTitle    = "Untitled"
	DefaultFontSize = 15
	MinFontSize     = 12
	MaxFontSize     = 28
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

// EffectiveFontFamily resolves the font family name passed to style.Font.
// A non-empty custom font takes precedence over the preset.
func EffectiveFontFamily(preset FontPreset, custom string) string {
	if c := strings.TrimSpace(custom); c != "" {
		return c
	}
	switch NormalizeFontPreset(preset) {
	case FontMono:
		return "monospace"
	case FontSerif:
		return "serif"
	default:
		return "sans-serif"
	}
}

// CountStats computes word and Unicode character (rune) counts for text.
func CountStats(text string) (words, chars int) {
	chars = utf8.RuneCountInString(text)
	words = len(strings.Fields(text))
	return words, chars
}

// FindMatch represents a matched substring as a half-open rune interval [Start, End).
type FindMatch struct {
	Start int
	End   int
}

// FindMatches finds all non-overlapping, case-insensitive occurrences of query in text.
// Offsets are rune indices matching ui.TextAreaElement.SetTextSelection and ui.TextRange.
func FindMatches(text, query string) []FindMatch {
	if query == "" || text == "" {
		return nil
	}
	qRunes := lowerRunes(query)
	qLen := len(qRunes)
	if qLen == 0 {
		return nil
	}
	tRunes := lowerRunes(text)
	tLen := len(tRunes)
	if qLen > tLen {
		return nil
	}

	var matches []FindMatch
	first := qRunes[0]
	for i := 0; i <= tLen-qLen; {
		if tRunes[i] != first {
			i++
			continue
		}
		ok := true
		for j := 1; j < qLen; j++ {
			if tRunes[i+j] != qRunes[j] {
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

// lowerRunes performs a 1-to-1 rune lowercasing so returned rune offsets
// always align 1:1 with the original text's rune indices.
func lowerRunes(s string) []rune {
	out := make([]rune, 0, utf8.RuneCountInString(s))
	for _, r := range s {
		out = append(out, unicode.ToLower(r))
	}
	return out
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

// SanitizeTabTitle trims whitespace and falls back to DefaultTitle when empty.
func SanitizeTabTitle(title string) string {
	t := strings.TrimSpace(title)
	if t == "" {
		return DefaultTitle
	}
	return t
}
