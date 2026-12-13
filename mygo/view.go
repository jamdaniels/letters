package main

import (
	"fmt"
	"slices"
	"strings"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

// Crisp minimal Lucide-style SVGs rendered via ui.Icon (inherit TextColor).
var (
	iconPlus = ui.MustParseSVG([]byte(`<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12h14"/><path d="M12 5v14"/></svg>`))
	iconX    = ui.MustParseSVG([]byte(`<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M18 6 6 18"/><path d="m6 6 12 12"/></svg>`))
	iconGear = ui.MustParseSVG([]byte(`<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z"/><circle cx="12" cy="12" r="3"/></svg>`))
	iconUp   = ui.MustParseSVG([]byte(`<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m18 15-6-6-6 6"/></svg>`))
	iconDown = ui.MustParseSVG([]byte(`<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m6 9 6 6 6-6"/></svg>`))
)

var (
	styleRoot = s.Of(
		s.Width(s.Fill),
		s.Height(s.Fill),
		s.Background(colorCanvas),
	)

	styleTabBar = s.Of(
		s.Direction(s.Horizontal),
		s.Width(s.Fill),
		s.Align(s.Center),
		s.Gap(4),
		s.NoShrink(true),
	)

	styleTabScroll = s.Of(
		s.Direction(s.Horizontal),
		s.Align(s.Center),
		s.Height(s.Fill),
		s.Gap(4),
		s.Grow(1),
		s.MinWidth(0),
		s.Overflow(s.ScrollX),
	)

	styleTabPill = s.Of(
		s.Direction(s.Horizontal),
		s.Align(s.Center),
		s.Height(28),
		s.Gap(6),
		s.Padding(0, 6, 0, 12),
		s.Radius(7),
		s.NoShrink(true),
		s.Background(s.Transparent),
		s.TextColor(colorTabMuted),
		s.Hover(s.Background(colorTabHoverBg), s.TextColor(colorTabText)),
	)

	styleTabPillActive = s.Of(
		s.Background(colorTabActiveBg),
		s.TextColor(colorTabText),
		s.Hover(s.Background(colorTabActiveBg), s.TextColor(colorTabText)),
	)

	styleTabTitle = s.Of(
		s.FontSize(13),
		s.FontWeight(s.Medium),
		s.SingleLine(true),
		s.MaxWidth(180),
	)

	styleTabRenameInput = s.Of(
		s.FontSize(13),
		s.FontWeight(s.Medium),
		s.Width(120),
		s.MinWidth(60),
		s.Padding(1, 5),
		s.Radius(4),
		s.Background(colorCanvas),
		s.TextColor(colorTabText),
		s.BorderWidth(1),
		s.BorderColor(s.Palette.Accent),
		s.Overflow(s.Clip),
	)

	styleDirtyDot = s.Of(
		s.Width(5.5),
		s.Height(5.5),
		s.Radius(3),
		s.Background(colorDirtyDot),
		s.NoShrink(true),
	)

	styleTabCloseBtn = s.Of(
		s.Width(18),
		s.Height(18),
		s.Align(s.Center),
		s.Justify(s.Center),
		s.Radius(4),
		s.NoShrink(true),
		s.TextColor(colorTabMuted),
		s.Opacity(0),
		s.GroupHover(s.Opacity(1)),
		s.Hover(s.Background(colorTabCloseHover), s.TextColor(colorTabText)),
	)

	styleTabCloseBtnVisible = s.Of(
		s.Opacity(0.75),
		s.Hover(s.Opacity(1), s.Background(colorTabCloseHover), s.TextColor(colorTabText)),
	)

	styleAddTabBtn = s.Of(
		s.Width(28),
		s.Height(28),
		s.Align(s.Center),
		s.Justify(s.Center),
		s.Radius(7),
		s.NoShrink(true),
		s.TextColor(colorTabMuted),
		s.Hover(s.Background(colorTabHoverBg), s.TextColor(colorTabText)),
	)

	styleFindBar = s.Of(
		s.Direction(s.Horizontal),
		s.Width(s.Fill),
		s.Align(s.Center),
		s.Gap(8),
		s.Padding(4, 24, 10, 24),
		s.Background(colorFindBarBg),
		s.NoShrink(true),
	)

	styleFindInput = s.Of(
		s.Grow(1),
		s.MinWidth(140),
		s.MaxWidth(320),
		s.FontSize(13),
		s.Padding(5, 10),
		s.MinHeight(28),
		s.Radius(7),
		s.Background(colorFindInputBg),
		s.BorderWidth(1),
		s.BorderColor(colorChromeHair),
	)

	styleFindCount = s.Of(
		s.Font("monospace"),
		s.FontSize(12),
		s.TextColor(colorStatusText),
		s.MinWidth(68),
		s.NoWrap(true),
	)

	styleFindIconBtn = s.Of(
		s.Width(26),
		s.Height(26),
		s.Align(s.Center),
		s.Justify(s.Center),
		s.Radius(6),
		s.NoShrink(true),
		s.TextColor(colorTabMuted),
		s.Hover(s.Background(colorTabHoverBg), s.TextColor(colorTabText)),
		s.Disabled(s.Opacity(0.35)),
	)

	styleEditorWrap = s.Of(
		s.Grow(1),
		s.Width(s.Fill),
		s.MinHeight(0),
	)

	styleEditorArea = s.Of(
		s.Width(s.Fill),
		s.Height(s.Fill),
		s.MinHeight(0),
		s.Padding(16, 28, 24, 28),
		s.LineHeight(1.62),
		s.Background(s.Transparent),
		s.TextColor(s.Palette.Text),
		s.Overflow(s.Clip),
	)

	styleStatusBar = s.Of(
		s.Direction(s.Horizontal),
		s.Width(s.Fill),
		s.Align(s.Center),
		s.Justify(s.SpaceBetween),
		s.Padding(10, 22, 14, 22),
		s.NoShrink(true),
	)

	styleStatusText = s.Of(
		s.Font("monospace"),
		s.FontSize(12),
		s.TextColor(colorStatusText),
		s.NoWrap(true),
	)

	styleGearBtn = s.Of(
		s.Width(28),
		s.Height(28),
		s.Align(s.Center),
		s.Justify(s.Center),
		s.Radius(7),
		s.NoShrink(true),
		s.TextColor(colorIconMuted),
		s.Hover(s.Background(colorTabHoverBg), s.TextColor(colorTabText)),
	)

	styleGearBtnOpen = s.Of(
		s.Background(colorTabActiveBg),
		s.TextColor(colorTabText),
	)

	stylePopoverPanel = s.Of(
		s.Width(272),
		s.Padding(14),
		s.Gap(14),
		s.Radius(11),
		s.Background(colorPopoverBg),
		s.BorderWidth(1),
		s.BorderColor(colorPopoverBorder),
		s.Shadow(
			s.BoxShadow{Y: 6, Blur: 22, Color: s.RGBA(0, 0, 0, 0.24)},
			s.BoxShadow{Y: 1, Blur: 3, Color: s.RGBA(0, 0, 0, 0.12)},
		),
	)

	styleSettingLabel = s.Of(
		s.FontSize(11),
		s.FontWeight(s.Semibold),
		s.TextColor(colorStatusText),
	)

	styleStepperBtn = s.Of(
		s.Width(30),
		s.Height(26),
		s.Align(s.Center),
		s.Justify(s.Center),
		s.Radius(6),
		s.Background(s.Palette.Surface),
		s.BorderWidth(1),
		s.BorderColor(s.Palette.Border),
		s.TextColor(s.Palette.Text),
		s.FontSize(14),
		s.Hover(s.Background(s.Palette.SurfaceHover)),
		s.Pressed(s.Background(s.Palette.SurfacePressed)),
		s.Disabled(s.Opacity(0.4)),
	)

	styleSizeReadout = s.Of(
		s.Font("monospace"),
		s.FontSize(13),
		s.TextColor(s.Palette.Text),
		s.Padding(3, 8),
		s.Radius(5),
		s.Hover(s.Background(colorTabHoverBg)),
	)
)

// View constructs the retained MyGo Native UI view tree once for the window.
func (a *AppState) View() {
	c := ui.Current()
	isSelected := ui.NewSelector(a.ActiveTabID)

	// Apply calibrated Light/Dark/Auto theme and track live changes.
	ui.Watch(a.Theme.Get, func(mode, _ ThemeMode) {
		applyWindowTheme(c, mode)
		if a.applyOSTheme != nil {
			a.applyOSTheme(mode)
		}
	})

	// Keep OS window title & macOS document-edited dot synchronized with the active tab.
	ui.Watch(func() [2]string {
		tab := a.ActiveTab()
		if tab == nil {
			return [2]string{"Letters", ""}
		}
		dirty := ""
		if tab.Dirty.Get() {
			dirty = "1"
		}
		return [2]string{tab.Title.Get(), dirty}
	}, func(v, _ [2]string) {
		if a.syncWindowTitle != nil {
			a.syncWindowTitle(v[0], v[1] == "1")
		}
	})

	// Reactive list of find matches for the active tab.
	activeMatches := ui.NewMemoFunc(func() []FindMatch {
		if !a.FindOpen.Get() {
			return nil
		}
		q := a.FindQuery.Get()
		if q == "" {
			return nil
		}
		tab := a.ActiveTab()
		if tab == nil {
			return nil
		}
		tab.Buf.Edits()
		return FindMatches(tab.Buf.String(), q)
	}, slices.Equal)

	// Keep FindIndex in range and reveal the current match as query/matches/index change.
	ui.Watch(func() [3]int {
		if !a.FindOpen.Get() {
			return [3]int{0, 0, -1}
		}
		ms := activeMatches.Get()
		idx := a.FindIndex.Get()
		tabID := a.ActiveTabID.Get()
		return [3]int{len(ms), idx, tabID}
	}, func(st, _ [3]int) {
		n, idx := st[0], st[1]
		if st[2] < 0 || n == 0 {
			if idx != 0 {
				a.FindIndex.Set(0)
			}
			return
		}
		clamped := ClampMatchIndex(idx, n)
		if clamped != idx {
			a.FindIndex.Set(clamped)
		}
		ms := activeMatches.Peek()
		if clamped < len(ms) {
			a.RevealMatch(ms[clamped])
		}
	})

	// Register window shortcuts (work in headless tests and whenever OS menu doesn't consume them).
	a.registerShortcuts()

	// Root window column.
	ui.Column().Style(styleRoot).OnFileDrop(func(files []string) {
		for _, f := range files {
			_ = a.OpenFileFromPath(f)
		}
	}).Children(func() {
		a.tabBar(isSelected)
		a.findBar(activeMatches)
		a.editorArea(isSelected, activeMatches)
		a.statusBar()
	})

	// Focus the active editor right away on mount.
	a.FocusActiveEditor()
}

func (a *AppState) registerShortcuts() {
	ui.Shortcut(ui.Cmd, ui.KeyT, func() {
		a.NewTab()
		a.FocusActiveEditor()
	})
	ui.Shortcut(ui.Cmd, ui.KeyW, func() {
		a.CloseActiveTab()
		a.FocusActiveEditor()
	})
	ui.Shortcut(ui.Cmd, ui.KeyF, func() {
		a.ToggleFind()
	})
	ui.Shortcut(ui.Cmd, ui.KeyO, func() {
		a.RequestOpenFile()
	})
	ui.Shortcut(ui.Cmd, ui.KeyS, func() {
		if err := a.SaveActiveTab(); err != nil && a.showError != nil {
			a.showError("Could not save file", err.Error())
		}
	})
	ui.Shortcut(ui.Cmd|ui.Shift, ui.KeyS, func() {
		a.SaveAsActiveTab()
	})

	// Font zoom shortcuts: Cmd/Ctrl + (= or Shift+=), -, 0.
	ui.Shortcut(ui.Cmd, ui.KeyEqual, a.ZoomIn)
	ui.Shortcut(ui.Cmd|ui.Shift, ui.KeyEqual, a.ZoomIn)
	ui.Shortcut(ui.Cmd, ui.KeyMinus, a.ZoomOut)
	ui.Shortcut(ui.Cmd, ui.Key0, a.ZoomReset)

	// Tab switching: Cmd/Ctrl+1..9 and Ctrl+Tab / Ctrl+Shift+Tab.
	numKeys := []ui.Key{
		ui.Key1, ui.Key2, ui.Key3, ui.Key4, ui.Key5,
		ui.Key6, ui.Key7, ui.Key8, ui.Key9,
	}
	for i, key := range numKeys {
		idx := i
		ui.Shortcut(ui.Cmd, key, func() {
			a.SwitchTabIndex(idx, true)
			a.FocusActiveEditor()
		})
	}
	ui.Shortcut(ui.Ctrl, ui.KeyTab, func() {
		a.CycleTab(1)
		a.FocusActiveEditor()
	})
	ui.Shortcut(ui.Ctrl|ui.Shift, ui.KeyTab, func() {
		a.CycleTab(-1)
		a.FocusActiveEditor()
	})
}

func (a *AppState) tabBar(isSelected *ui.Selector[int]) {
	bar := ui.Current().TitleBar()
	ui.Row().
		DragWindow().
		Style(styleTabBar, s.Dynamic(func() s.Attr {
			b := bar.Get()
			left := float32(20)
			if b.Left > 0 {
				left = b.Left + 14
			}
			right := float32(20)
			if b.Right > 0 {
				right = b.Right + 14
			}
			h := max(b.Height, 44)
			return s.Of(s.Height(h), s.Padding(0, right, 0, left))
		})).
		Role(ui.RoleTabList).
		Label("Tabs").
		Children(func() {
			ui.Row().DragWindow().Style(styleTabScroll).Children(func() {
			ui.For(a.Tabs, func(t *Tab) int { return t.ID }, func(tab *Tab) {
				active := func() bool { return isSelected.Is(tab.ID) }

				ui.Row().
					Group().
					Role(ui.RoleTab).
					Checked(active).
					Style(styleTabPill, s.When(active, styleTabPillActive)).
					OnClick(func() {
						if !tab.renaming.Peek() {
							a.SwitchTab(tab.ID)
							a.FocusActiveEditor()
						}
					}).
					Children(func() {
						// Subtle dirty indicator for disk-backed tabs with unsaved edits.
						ui.Show(func() bool {
							return tab.FilePath.Get() != "" && tab.Dirty.Get()
						}, func() {
							ui.Box().Label("Unsaved changes").Style(styleDirtyDot)
						})

						// Tab title or inline rename field.
						ui.Show(tab.renaming, func() {
							draft := ui.NewSignal(tab.Title.Peek())
							committed := false
							finish := func(save bool) {
								if committed || !tab.renaming.Peek() {
									return
								}
								committed = true
								if save {
									a.RenameTab(tab.ID, draft.Peek())
								}
								tab.renaming.Set(false)
								a.FocusActiveEditor()
							}
							in := ui.TextInputBase(draft).
								OnSubmit(func() { finish(true) }).
								OnTextKey(func(k ui.TextKey) bool {
									if k.Key == ui.KeyEscape && k.Mods == 0 {
										finish(false)
										return true
									}
									return false
								})
							in.Label("Rename tab").
								Style(styleTabRenameInput).
								OnFocus(func(focused bool) {
									if !focused {
										finish(true)
									}
								})
							in.SetTextSelection(0, len([]rune(draft.Peek())))
							in.Focus()
						}, func() {
							ui.Box().
								OnPointer(func(ev ui.PointerEvent) {
									if ev.Kind == ui.PointerPress && ev.Button == 0 && ev.Clicks == 2 {
										a.SwitchTab(tab.ID)
										tab.renaming.Set(true)
									}
								}).
								Children(func() {
									ui.Text(tab.Title).Style(styleTabTitle)
								})
						})

						// Close button (×).
						ui.Box().
							Role(ui.RoleButton).
							Label(func() string { return "Close " + tab.Title.Get() }).
							Style(styleTabCloseBtn, s.When(active, styleTabCloseBtnVisible)).
							OnClick(func() {
								a.CloseTab(tab.ID)
								a.FocusActiveEditor()
							}).
							Children(func() {
								ui.Icon(iconX).Style(s.Width(10.5), s.Height(10.5))
							})
					})
			})

			// New tab (+) button right beside the tab pills.
			ui.Box().
				Role(ui.RoleButton).
				Label("New Tab").
				Tooltip("New Tab").
				Focusable().
				Style(styleAddTabBtn).
				OnClick(func() {
					a.NewTab()
					a.FocusActiveEditor()
				}).
				Children(func() {
					ui.Icon(iconPlus).Style(s.Width(14), s.Height(14))
				})
		})
	})
}

func (a *AppState) findBar(activeMatches *ui.Memo[[]FindMatch]) {
	ui.Show(a.FindOpen, func() {
		ui.Row().
			Style(styleFindBar).
			Role(ui.RoleToolbar).
			Label("Find").
			OnKey(func(ev ui.KeyEvent) bool {
				if ev.Key == ui.KeyEscape && ev.Mods == 0 {
					a.CloseFind()
					return true
				}
				return false
			}).
			Children(func() {
				in := ui.TextInput(a.FindQuery).
					Placeholder("Find in note...").
					OnChange(func() {
						a.FindIndex.Set(0)
					}).
					OnSubmit(func() {
						if ui.Current().Modifiers()&ui.Shift != 0 {
							a.StepFind(-1)
						} else {
							a.StepFind(1)
						}
					}).
					OnTextKey(func(k ui.TextKey) bool {
						if k.Key == ui.KeyEscape && k.Mods == 0 {
							a.CloseFind()
							return true
						}
						if k.Key == ui.KeyEnter && k.Mods&ui.Shift != 0 {
							a.StepFind(-1)
							return true
						}
						return false
					})
				in.Label("Find query").Style(styleFindInput)
				a.findInput = in
				ui.OnCleanup(func() {
					if a.findInput == in {
						a.findInput = nil
					}
				})

				// Select existing query and focus on open.
				in.SetTextSelection(0, len([]rune(a.FindQuery.Peek())))
				in.Focus()

				// Live match count: "2 / 5" or "0 matches".
				ui.Text(func() string {
					if a.FindQuery.Get() == "" {
						return ""
					}
					n := len(activeMatches.Get())
					if n == 0 {
						return "0 matches"
					}
					idx := ClampMatchIndex(a.FindIndex.Get(), n)
					return fmt.Sprintf("%d / %d", idx+1, n)
				}).Style(styleFindCount).Role(ui.RoleStatus)

				hasMatches := func() bool { return len(activeMatches.Get()) == 0 }

				// Previous match button.
				ui.Box().
					Role(ui.RoleButton).
					Label("Previous match").
					Tooltip("Previous (Shift+Enter)").
					Focusable().
					Disabled(hasMatches).
					Style(styleFindIconBtn).
					OnClick(func() { a.StepFind(-1) }).
					Children(func() {
						ui.Icon(iconUp).Style(s.Width(14), s.Height(14))
					})

				// Next match button.
				ui.Box().
					Role(ui.RoleButton).
					Label("Next match").
					Tooltip("Next (Enter)").
					Focusable().
					Disabled(hasMatches).
					Style(styleFindIconBtn).
					OnClick(func() { a.StepFind(1) }).
					Children(func() {
						ui.Icon(iconDown).Style(s.Width(14), s.Height(14))
					})

				ui.Box().Style(s.Grow(1))

				// Close find bar button.
				ui.Box().
					Role(ui.RoleButton).
					Label("Close Find").
					Tooltip("Close (Esc)").
					Focusable().
					Style(styleFindIconBtn).
					OnClick(func() { a.CloseFind() }).
					Children(func() {
						ui.Icon(iconX).Style(s.Width(13), s.Height(13))
					})
			})
	})
}

func (a *AppState) editorArea(isSelected *ui.Selector[int], activeMatches *ui.Memo[[]FindMatch]) {
	ui.Box().Style(styleEditorWrap).Children(func() {
		ui.For(a.Tabs, func(t *Tab) int { return t.ID }, func(tab *Tab) {
			area := ui.TextAreaBufferBase(tab.Buf).
				Placeholder("Start writing...").
				OnChange(func() {
					a.MarkTabEdited(tab)
				}).
				TextRanges(func() []ui.TextRange {
					if !a.FindOpen.Get() || !isSelected.Is(tab.ID) {
						return nil
					}
					ms := activeMatches.Get()
					if len(ms) == 0 {
						return nil
					}
					curIdx := ClampMatchIndex(a.FindIndex.Get(), len(ms))
					ranges := make([]ui.TextRange, len(ms))
					for i, m := range ms {
						bg := colorFindMatchBg
						var fg s.Color
						if i == curIdx {
							bg = colorFindCurrentBg
							fg = colorFindCurrentFg
						}
						ranges[i] = ui.TextRange{
							Start:      m.Start,
							End:        m.End,
							Background: bg,
							Color:      fg,
							Radius:     3,
						}
					}
					return ranges
				})

			area.Label(func() string { return tab.Title.Get() }).
				FocusRing(false).
				Hidden(func() bool { return !isSelected.Is(tab.ID) }).
				Style(
					styleEditorArea,
					s.Font(a.EffectiveFont),
					s.FontSize(func() float32 { return float32(a.FontSize.Get()) }),
				)

			tab.editor = area
			ui.OnCleanup(func() {
				if tab.editor == area {
					tab.editor = nil
				}
			})
		})
	})
}

func (a *AppState) statusBar() {
	ui.Row().Style(styleStatusBar).Children(func() {
		// Bottom-left monospace stats readout.
		ui.Text(func() string {
			tab := a.ActiveTab()
			size := a.FontSize.Get()
			if tab == nil {
				return fmt.Sprintf("0 words · 0 characters · %d pt", size)
			}
			tab.Buf.Edits()
			words, chars := CountStats(tab.Buf.String())
			return fmt.Sprintf("%d words · %d characters · %d pt", words, chars, size)
		}).Style(styleStatusText)

		// Bottom-right Settings (⚙) button + popover.
		gearBtn := ui.Box().
			Role(ui.RoleButton).
			Label("Settings").
			Tooltip("Settings").
			Focusable().
			Style(styleGearBtn, s.When(a.SettingsOpen, styleGearBtnOpen)).
			OnClick(func() {
				a.SettingsOpen.Set(!a.SettingsOpen.Peek())
			})
		gearBtn.Children(func() {
			ui.Icon(iconGear).Style(s.Width(16), s.Height(16))
		})

		ui.Popover(gearBtn, a.SettingsOpen, func(panel ui.Element) {
			panel.Style(stylePopoverPanel)
			a.settingsPanel()
		}, ui.Placement{Side: ui.SideTop, Align: s.End, Offset: 8})
	})
}

func (a *AppState) settingsPanel() {
	// Theme section: Auto / Dark / Light.
	ui.Column().Style(s.Gap(6)).Children(func() {
		ui.Text("Theme").Style(styleSettingLabel)
		themeIdx := ui.NewSignal(ThemeModeIndex(a.Theme.Peek()))
		ui.Watch(a.Theme.Get, func(m, _ ThemeMode) {
			idx := ThemeModeIndex(m)
			if themeIdx.Peek() != idx {
				themeIdx.Set(idx)
			}
		})
		ui.Segmented(themeIdx, "Auto", "Dark", "Light").
			FillEqually().
			Label("Theme").
			OnChange(func() {
				a.SetTheme(ThemeModeFromIndex(themeIdx.Peek()))
			})
	})

	// Font Size section: 12-28 pt stepper + click readout to reset to 15 pt.
	ui.Column().Style(s.Gap(6)).Children(func() {
		ui.Row().Style(s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
			ui.Text("Font size").Style(styleSettingLabel)
			ui.Row().Style(s.Align(s.Center), s.Gap(6)).Children(func() {
				ui.Box().
					Role(ui.RoleButton).
					Label("Decrease font size").
					Focusable().
					Disabled(func() bool { return a.FontSize.Get() <= MinFontSize }).
					Style(styleStepperBtn).
					OnClick(a.ZoomOut).
					Children(func() { ui.Text("−") })

				ui.Box().
					Role(ui.RoleButton).
					Label("Reset font size").
					Tooltip("Click to reset to 15 pt").
					Style(styleSizeReadout).
					OnClick(a.ZoomReset).
					Children(func() {
						ui.Text(func() string {
							return fmt.Sprintf("%d pt", a.FontSize.Get())
						})
					})

				ui.Box().
					Role(ui.RoleButton).
					Label("Increase font size").
					Focusable().
					Disabled(func() bool { return a.FontSize.Get() >= MaxFontSize }).
					Style(styleStepperBtn).
					OnClick(a.ZoomIn).
					Children(func() { ui.Text("+") })
			})
		})
	})

	// Font Family presets: Sans / Mono / Serif.
	ui.Column().Style(s.Gap(6)).Children(func() {
		ui.Text("Font family").Style(styleSettingLabel)
		fontIdx := ui.NewSignal(FontPresetIndex(a.FontFamily.Peek()))
		ui.Watch(a.FontFamily.Get, func(p, _ FontPreset) {
			idx := FontPresetIndex(p)
			if fontIdx.Peek() != idx {
				fontIdx.Set(idx)
			}
		})
		ui.Segmented(fontIdx, "Sans", "Mono", "Serif").
			FillEqually().
			Label("Font family").
			OnChange(func() {
				a.SelectFontPreset(FontPresetFromIndex(fontIdx.Peek()))
			})
	})

	// Custom Font Family live input.
	ui.Column().Style(s.Gap(6)).Children(func() {
		ui.Row().Style(s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
			ui.Text("Custom font").Style(styleSettingLabel)
			ui.Show(func() bool { return strings.TrimSpace(a.CustomFont.Get()) != "" }, func() {
				ui.Box().
					Role(ui.RoleButton).
					Label("Clear custom font").
					Style(s.Padding(1, 4), s.Radius(4), s.Hover(s.Background(colorTabHoverBg))).
					OnClick(func() { a.SetCustomFont("") }).
					Children(func() {
						ui.Text("Clear").Style(s.FontSize(11), s.TextColor(s.Palette.Accent))
					})
			})
		})
		ui.TextInput(a.CustomFont).
			Placeholder("e.g. Georgia, JetBrains Mono").
			Label("Custom font family").
			Style(s.Width(s.Fill), s.FontSize(13)).
			OnChange(func() {
				a.ScheduleSave()
			})
	})
}
