package main

import (
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

// Adaptive palette colors calibrated for Letters' calm minimalist light & dark aesthetic.
var (
	colorCanvas        = s.LightDark(s.Hex("#faf9f7"), s.Hex("#1e1f22"))
	colorChromeHair    = s.LightDark(s.RGBA(0, 0, 0, 0.06), s.RGBA(255, 255, 255, 0.06))
	colorTabActiveBg   = s.LightDark(s.Hex("#eceae5"), s.Hex("#2c2e33"))
	colorTabHoverBg    = s.LightDark(s.RGBA(0, 0, 0, 0.045), s.RGBA(255, 255, 255, 0.06))
	colorTabText       = s.LightDark(s.Hex("#1c1d20"), s.Hex("#eceef2"))
	colorTabMuted      = s.LightDark(s.Hex("#767980"), s.Hex("#8e929b"))
	colorTabCloseHover = s.LightDark(s.RGBA(0, 0, 0, 0.08), s.RGBA(255, 255, 255, 0.11))
	colorDirtyDot      = s.LightDark(s.Hex("#2563eb"), s.Hex("#60a5fa"))
	colorFindBarBg     = s.LightDark(s.Hex("#faf9f7"), s.Hex("#1e1f22"))
	colorFindInputBg   = s.LightDark(s.Hex("#f2f1ed"), s.Hex("#26282c"))
	colorFindMatchBg   = s.LightDark(s.RGBA(245, 158, 11, 0.25), s.RGBA(251, 191, 36, 0.24))
	colorFindCurrentBg = s.LightDark(s.RGBA(245, 158, 11, 0.55), s.RGBA(245, 158, 11, 0.52))
	colorFindCurrentFg = s.LightDark(s.Hex("#1c1d20"), s.Hex("#ffffff"))
	colorPopoverBg     = s.LightDark(s.Hex("#ffffff"), s.Hex("#25272b"))
	colorPopoverBorder = s.LightDark(s.RGBA(0, 0, 0, 0.09), s.RGBA(255, 255, 255, 0.09))
	colorStatusText    = s.LightDark(s.Hex("#868990"), s.Hex("#7b7f88"))
	colorIconMuted     = s.LightDark(s.Hex("#787b82"), s.Hex("#8a8e96"))
	colorDangerText    = s.LightDark(s.Hex("#dc2626"), s.Hex("#f87171"))
	colorDropBorder    = s.LightDark(s.RGBA(37, 99, 235, 0.70), s.RGBA(76, 141, 255, 0.75))
)

// lettersLightTheme returns the calibrated light paper theme for Letters.
func lettersLightTheme() *ui.Theme {
	t := *ui.LightTheme()
	t.Dark = false
	t.Background = s.Hex("#faf9f7")
	t.Surface = s.Hex("#f1f0ec")
	t.SurfaceHover = s.Hex("#e7e5df")
	t.SurfacePressed = s.Hex("#dcdad3")
	t.Border = s.Hex("#e2e0da")
	t.Text = s.Hex("#1c1d20")
	t.TextMuted = s.Hex("#7b7f88")
	t.Accent = s.Hex("#2563eb")
	t.AccentHover = s.Hex("#1d4ed8")
	t.AccentPressed = s.Hex("#1e40af")
	t.Selection = s.RGBA(37, 99, 235, 0.22)
	t.Focus = s.RGBA(37, 99, 235, 0.45)
	t.Scrollbar = s.RGBA(0, 0, 0, 0.22)
	t.Radius = 7
	return &t
}

// lettersDarkTheme returns the calibrated matte charcoal theme for Letters.
func lettersDarkTheme() *ui.Theme {
	t := *ui.DarkTheme()
	t.Dark = true
	t.Background = s.Hex("#1e1f22")
	t.Surface = s.Hex("#2a2c30")
	t.SurfaceHover = s.Hex("#33353a")
	t.SurfacePressed = s.Hex("#3d4046")
	t.Border = s.Hex("#393c42")
	t.Text = s.Hex("#eceef2")
	t.TextMuted = s.Hex("#7b7f88")
	t.Accent = s.Hex("#3b82f6")
	t.AccentHover = s.Hex("#60a5fa")
	t.AccentPressed = s.Hex("#2563eb")
	t.Selection = s.RGBA(59, 130, 246, 0.36)
	t.Focus = s.RGBA(96, 165, 250, 0.50)
	t.Scrollbar = s.RGBA(255, 255, 255, 0.24)
	t.Radius = 7
	return &t
}

// applyWindowTheme configures the ui.Context theme for the chosen ThemeMode.
// Auto follows the OS appearance live using our calibrated light/dark pair.
func applyWindowTheme(c *ui.Context, mode ThemeMode) {
	light := lettersLightTheme()
	dark := lettersDarkTheme()
	c.SetThemes(light, dark)
	switch NormalizeThemeMode(mode) {
	case ThemeDark:
		c.SetTheme(dark)
	case ThemeLight:
		c.SetTheme(light)
	default:
		c.SetTheme(nil)
	}
}
