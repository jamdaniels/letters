package main

import (
	"fmt"
	"runtime"
	"strings"
	"time"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

// Crisp minimal Lucide-style SVGs rendered via ui.Icon (inherit TextColor).
var (
	iconPlus   = ui.MustParseSVG([]byte(`<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12h14"/><path d="M12 5v14"/></svg>`))
	iconX      = ui.MustParseSVG([]byte(`<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M18 6 6 18"/><path d="m6 6 12 12"/></svg>`))
	iconGear   = ui.MustParseSVG([]byte(`<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z"/><circle cx="12" cy="12" r="3"/></svg>`))
	iconUp     = ui.MustParseSVG([]byte(`<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m18 15-6-6-6 6"/></svg>`))
	iconDown   = ui.MustParseSVG([]byte(`<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m6 9 6 6 6-6"/></svg>`))
	iconSearch = ui.MustParseSVG([]byte(`<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/></svg>`))
	iconCopy   = ui.MustParseSVG([]byte(`<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><rect width="14" height="14" x="8" y="8" rx="2" ry="2"/><path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2"/></svg>`))
	iconCheck  = ui.MustParseSVG([]byte(`<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M20 6 9 17l-5-5"/></svg>`))
)

var (
	styleRoot = s.Of(
		s.Width(s.Fill),
		s.Height(s.Fill),
		s.Background(colorCanvas),
	)

	styleRootDropHover = s.Of(
		s.BorderWidth(2),
		s.BorderColor(colorDropBorder),
	)

	styleTabBar = s.Of(
		s.Direction(s.Horizontal),
		s.Width(s.Fill),
		s.Align(s.Center),
		s.NoShrink(true),
	)

	styleTabScroll = s.Of(
		s.Direction(s.Horizontal),
		s.Align(s.Center),
		s.Height(s.Fill),
		s.Shrink(1),
		s.MinWidth(0),
		s.Overflow(s.ScrollX),
	)

	styleTabList = s.Of(
		s.Direction(s.Horizontal),
		s.Align(s.Center),
		s.Gap(4),
		s.NoShrink(true),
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
		s.Margin(0, 0, 0, 4),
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

	styleFindSearchBox = s.Of(
		s.Direction(s.Horizontal),
		s.Align(s.Center),
		s.Gap(6),
		s.Grow(1),
		s.MinWidth(140),
		s.MaxWidth(320),
		s.MinHeight(28),
		s.Padding(0, 10),
		s.Radius(7),
		s.Background(colorFindInputBg),
		s.BorderWidth(1),
		s.BorderColor(colorChromeHair),
		s.TextColor(colorIconMuted),
		s.FocusWithin(s.BorderColor(s.Palette.Focus)),
	)

	styleFindInput = s.Of(
		s.Grow(1),
		s.MinWidth(0),
		s.FontSize(13),
		s.Padding(4, 0),
		s.MinHeight(0),
		s.Background(s.Transparent),
		s.BorderWidth(0),
		s.Focused(s.BorderColor(s.Transparent)),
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
		s.Gap(12),
		s.Padding(10, 22, 14, 22),
		s.NoShrink(true),
	)

	styleStatusLeft = s.Of(
		s.Direction(s.Horizontal),
		s.Align(s.Center),
		s.Gap(10),
		s.Shrink(1),
		s.MinWidth(0),
	)

	styleStatusRight = s.Of(
		s.Direction(s.Horizontal),
		s.Align(s.Center),
		s.Gap(4),
		s.NoShrink(true),
	)

	styleStatusText = s.Of(
		s.Font("monospace"),
		s.FontSize(12),
		s.TextColor(colorStatusText),
		s.NoWrap(true),
	)

	styleStatusEditedPill = s.Of(
		s.Padding(2, 6),
		s.Radius(5),
		s.NoShrink(true),
		s.Hover(s.Background(colorTabHoverBg)),
	)

	styleStatusNotice = s.Of(
		s.FontSize(12),
		s.TextColor(colorStatusText),
		s.SingleLine(true),
		s.Shrink(1),
		s.MinWidth(0),
	)

	styleStatusIconBtn = s.Of(
		s.Width(28),
		s.Height(28),
		s.Align(s.Center),
		s.Justify(s.Center),
		s.Radius(7),
		s.NoShrink(true),
		s.TextColor(colorIconMuted),
		s.Hover(s.Background(colorTabHoverBg), s.TextColor(colorTabText)),
		s.Disabled(s.Opacity(0.35)),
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

func revealMenuLabel() string {
	switch runtime.GOOS {
	case "darwin":
		return "Show in Finder"
	case "windows":
		return "Show in Explorer"
	default:
		return "Show in Folder"
	}
}

// View constructs the retained MyGo Native UI view tree once for the window.
func (a *AppState) View() {
	c := ui.Current()
	if a.scheduleAfter == nil {
		a.scheduleAfter = c.After
	}
	if a.writeClipboard == nil {
		a.writeClipboard = c.WriteClipboardThen
	}

	activeTabID := ui.NewMemo(a.ActiveTabID)
	isSelected := ui.NewSelector(activeTabID)

	// Apply calibrated Light/Dark/Auto theme and track live changes.
	ui.Watch(a.Theme.Get, func(mode, _ ThemeMode) {
		applyWindowTheme(c, mode)
		if a.applyOSTheme != nil {
			a.applyOSTheme(mode)
		}
	})

	// Keep OS window title, represented file, and macOS document-edited dot synchronized with the active tab.
	type windowMeta struct {
		title    string
		filePath string
		dirty    bool
	}
	ui.Watch(func() windowMeta {
		tab := a.ActiveTab()
		if tab == nil {
			return windowMeta{title: "Letters"}
		}
		return windowMeta{
			title:    tab.Title.Get(),
			filePath: tab.FilePath.Get(),
			dirty:    tab.Dirty.Get(),
		}
	}, func(m, _ windowMeta) {
		if a.syncWindowMeta != nil {
			a.syncWindowMeta(m.title, m.filePath, m.dirty)
		}
	})

	// Register window shortcuts (work in headless tests and whenever OS menu doesn't consume them).
	a.registerShortcuts()

	// Root window column.
	ui.Column().
		Style(styleRoot, s.When(a.DropHover, styleRootDropHover)).
		OnFileDragOver(a.DropHover.Set).
		OnFileDrop(func(files []string) {
			a.DropHover.Set(false)
			a.OpenPaths(files)
		}).
		Children(func() {
			a.tabBar(isSelected)
			a.findBar()
			a.editorArea(isSelected)
			a.statusBar(c)
		})

	// Focus the active editor right away on mount.
	a.FocusActiveEditor()
}

func (a *AppState) registerShortcuts() {
	ui.Shortcut(ui.Cmd, ui.KeyT, func() {
		a.NewTab()
		a.FocusActiveEditor()
	})
	ui.Shortcut(ui.Cmd|ui.Shift, ui.KeyT, func() {
		a.ReopenClosedTab()
	})
	ui.Shortcut(ui.Cmd, ui.KeyW, func() {
		a.CloseActiveTab()
	})
	ui.Shortcut(ui.Cmd, ui.KeyF, func() {
		a.ToggleFind()
	})
	ui.Shortcut(ui.Cmd, ui.KeyG, func() {
		a.StepFind(1)
	})
	ui.Shortcut(ui.Cmd|ui.Shift, ui.KeyG, func() {
		a.StepFind(-1)
	})
	ui.Shortcut(ui.Cmd, ui.KeyO, func() {
		a.RequestOpenFile()
	})
	ui.Shortcut(ui.Cmd, ui.KeyS, func() {
		if err := a.SaveActiveTab(); err != nil && a.Notice.Peek().Text == "" {
			a.SetNotice(err.Error(), true)
		}
	})
	ui.Shortcut(ui.Cmd|ui.Shift, ui.KeyS, func() {
		a.SaveAsActiveTab()
	})
	ui.Shortcut(ui.Cmd|ui.Shift, ui.KeyC, func() {
		a.CopyActiveContent()
	})
	ui.Shortcut(ui.Cmd, ui.KeyComma, func() {
		a.OpenSettings()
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
			right := float32(36)
			if b.Right > 0 && b.Right+14 > right {
				right = b.Right + 14
			}
			h := max(b.Height, 44)
			return s.Of(s.Height(h), s.Padding(0, right, 0, left))
		})).
		Children(func() {
			// Shrinking horizontal scroll box containing the reorderable tab list.
			ui.Row().DragWindow().Style(styleTabScroll).Children(func() {
				tabs := ui.TabsBase(a.ActiveIndex)
				tabs.Reorder(func(from, to int) { a.ReorderTab(from, to) })
				tabs.List.
					Label("Tabs").
					Style(styleTabList).
					OnChange(func() {
						a.OnTabsSelectedFromUI()
					}).
					Children(func() {
						ui.For(a.Tabs, func(t *Tab) int { return t.ID }, func(tab *Tab) {
							active := func() bool { return isSelected.Is(tab.ID) }
							dragging := ui.NewSignal(false)

							pill := tabs.Tab()
							pill.Ref(&tab.pill)
							ui.OnCleanup(func() {
								if tab.pill == pill {
									tab.pill = ui.Element{}
								}
							})

							pendingRename := false
							pill.
								Group().
								Label(tab.Title).
								Tooltip(func() string { return tab.FilePath.Get() }).
								Style(
									styleTabPill,
									s.Checked(styleTabPillActive),
									s.When(dragging, s.Opacity(0.5)),
								).
								OnDragging(dragging.Set).
								OnPointer(func(ev ui.PointerEvent) {
									switch ev.Kind {
									case ui.PointerPress:
										if ev.Button == 0 && ev.Clicks == 2 && !tab.renaming.Peek() {
											pendingRename = true
											return
										}
										if ev.Button == 2 {
											a.CloseTab(tab.ID)
										}
									case ui.PointerRelease:
										if pendingRename {
											pendingRename = false
											a.StartRename(tab.ID)
										}
									case ui.PointerCancel:
										pendingRename = false
									}
								}).
								ContextMenu(func(m *ui.Menu) {
									m.Item("Rename").OnClick(func() { a.StartRename(tab.ID) })
									m.Item("Save").
										Disabled(!tab.Dirty.Peek() && tab.FilePath.Peek() != "").
										OnClick(func() { a.SaveTabByID(tab.ID) })
									if tab.FilePath.Peek() != "" {
										m.Item(revealMenuLabel()).OnClick(func() { a.RevealTabByID(tab.ID) })
									}
									m.Separator()
									m.Item("Close Tab").OnClick(func() { a.CloseTab(tab.ID) })
									m.Item("Close Other Tabs").
										Disabled(len(a.Tabs.Peek()) <= 1).
										OnClick(func() { a.CloseOtherTabs(tab.ID) })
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
												a.CommitRename(tab.ID, draft.Peek())
											} else {
												a.CancelRename(tab.ID)
											}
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
										ui.Text(tab.Title).Style(styleTabTitle)
									})

									// Close button (×).
									ui.Box().
										Role(ui.RoleButton).
										Label(func() string { return "Close " + tab.Title.Get() }).
										Style(styleTabCloseBtn, s.When(active, styleTabCloseBtnVisible)).
										OnClick(func() {
											a.CloseTab(tab.ID)
										}).
										Children(func() {
											ui.Icon(iconX).Style(s.Width(10.5), s.Height(10.5))
										})
								})
						})
					})
			})

			// New tab (+) button pinned immediately after the tab scroll box.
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

			// Flexible drag spacer filling remaining title-bar width.
			ui.Box().DragWindow().Style(s.Grow(1), s.MinWidth(0), s.Height(s.Fill))
		})
}

func (a *AppState) findBar() {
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
				// Search box row with leading search icon and query input.
				ui.Row().Style(styleFindSearchBox).Children(func() {
					ui.Icon(iconSearch).Style(s.Width(13), s.Height(13), s.NoShrink(true))

					in := ui.TextInput(a.FindQuery).
						Placeholder("Find in note...").
						OnChange(a.OnFindQueryChanged).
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
					in.Label("Find query").FocusRing(false).Style(styleFindInput)
					a.findInput = in
					ui.OnCleanup(func() {
						if a.findInput == in {
							a.findInput = nil
						}
					})

					// Select existing query and focus on open.
					in.SetTextSelection(0, len([]rune(a.FindQuery.Peek())))
					in.Focus()
				})

				isNoMatch := func() bool {
					return a.FindQuery.Get() != "" && len(a.FindMatches.Get()) == 0
				}

				// Live match count: "2 / 5" or "0 matches".
				ui.Text(func() string {
					if a.FindQuery.Get() == "" {
						return ""
					}
					n := len(a.FindMatches.Get())
					if n == 0 {
						return "0 matches"
					}
					idx := ClampMatchIndex(a.FindIndex.Get(), n)
					return fmt.Sprintf("%d / %d", idx+1, n)
				}).Style(styleFindCount, s.When(isNoMatch, s.TextColor(colorDangerText))).Role(ui.RoleStatus)

				noMatches := func() bool { return len(a.FindMatches.Get()) == 0 }

				// Previous match button.
				ui.Box().
					Role(ui.RoleButton).
					Label("Previous match").
					Tooltip("Previous (Shift+Enter)").
					KeepFocus().
					Disabled(noMatches).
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
					KeepFocus().
					Disabled(noMatches).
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

func (a *AppState) editorArea(isSelected *ui.Selector[int]) {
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
					ms := a.FindMatches.Get()
					if len(ms) == 0 {
						return nil
					}
					curIdx := ClampMatchIndex(a.FindIndex.Get(), len(ms))
					start, end := HighlightWindow(len(ms), curIdx, MaxFindHighlights)
					ranges := make([]ui.TextRange, 0, end-start)
					for i := start; i < end; i++ {
						m := ms[i]
						bg := colorFindMatchBg
						var fg s.Color
						if i == curIdx {
							bg = colorFindCurrentBg
							fg = colorFindCurrentFg
						}
						ranges = append(ranges, ui.TextRange{
							Start:      m.Start,
							End:        m.End,
							Background: bg,
							Color:      fg,
							Radius:     3,
						})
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

func (a *AppState) statusBar(c *ui.Context) {
	// Roll relative last-edited dates over cleanly at local midnight without polling.
	dayTick := ui.NewSignal(0)
	disposed := false
	var cancelMidnight func()
	var scheduleMidnight func()
	scheduleMidnight = func() {
		if disposed {
			return
		}
		cancelMidnight = c.After(NextLocalMidnight(a.Now()), func() {
			if disposed {
				return
			}
			dayTick.Set(dayTick.Peek() + 1)
			scheduleMidnight()
		})
	}
	scheduleMidnight()
	ui.OnCleanup(func() {
		disposed = true
		if cancelMidnight != nil {
			cancelMidnight()
			cancelMidnight = nil
		}
	})

	ui.Row().Style(styleStatusBar).Children(func() {
		// Left side: word count, last-edited timestamp, and inline status notice.
		ui.Row().Style(styleStatusLeft).Children(func() {
			ui.Text(func() string {
				tab := a.ActiveTab()
				if tab == nil {
					return FormatWordCount(0)
				}
				tab.Buf.Edits()
				return FormatWordCount(CountWordsSnapshot(tab.Buf.Snapshot()))
			}).Style(styleStatusText)

			ui.Show(func() bool {
				tab := a.ActiveTab()
				return tab != nil && tab.LastEdited.Get() > 0
			}, func() {
				ui.Text("·").Style(styleStatusText)
				ui.Box().
					Style(styleStatusEditedPill).
					Tooltip(func() string {
						tab := a.ActiveTab()
						if tab == nil {
							return ""
						}
						ts := tab.LastEdited.Get()
						if ts <= 0 {
							return ""
						}
						return FormatEditedFull(time.Unix(ts, 0).In(a.Now().Location()))
					}).
					Children(func() {
						ui.Text(func() string {
							dayTick.Get()
							tab := a.ActiveTab()
							if tab == nil {
								return ""
							}
							ts := tab.LastEdited.Get()
							if ts <= 0 {
								return ""
							}
							return FormatEditedShort(time.Unix(ts, 0), a.Now())
						}).Style(styleStatusText)
					})
			})

			ui.Show(func() bool { return a.Notice.Get().Text != "" }, func() {
				ui.Text(func() string {
					return a.Notice.Get().Text
				}).
					Role(ui.RoleStatus).
					Style(
						styleStatusNotice,
						s.When(func() bool { return a.Notice.Get().IsError }, s.TextColor(colorDangerText)),
					)
			})
		})

		// Right side: Copy All button and Settings (⚙) button + popover.
		ui.Row().Style(styleStatusRight).Children(func() {
			isEmpty := func() bool {
				tab := a.ActiveTab()
				if tab == nil {
					return true
				}
				tab.Buf.Edits()
				return tab.Buf.Len() == 0
			}
			isCopied := func() bool {
				id := a.ActiveTabID()
				return id > 0 && a.CopyFeedbackTabID.Get() == id
			}

			ui.Box().
				Role(ui.RoleButton).
				Label(func() string {
					if isCopied() {
						return "Copied"
					}
					return "Copy all"
				}).
				Tooltip(func() string {
					if isCopied() {
						return "Copied"
					}
					return "Copy all"
				}).
				KeepFocus().
				Disabled(isEmpty).
				Style(styleStatusIconBtn).
				OnClick(a.CopyActiveContent).
				Children(func() {
					ui.Show(isCopied, func() {
						ui.Icon(iconCheck).Style(s.Width(14), s.Height(14))
					}, func() {
						ui.Icon(iconCopy).Style(s.Width(14), s.Height(14))
					})
				})

			gearBtn := ui.Box().
				Role(ui.RoleButton).
				Label("Settings").
				Tooltip("Settings").
				Focusable().
				Style(styleStatusIconBtn, s.When(a.SettingsOpen, styleGearBtnOpen)).
				OnClick(a.ToggleSettings)
			gearBtn.Children(func() {
				ui.Icon(iconGear).Style(s.Width(16), s.Height(16))
			})

			ui.Popover(gearBtn, a.SettingsOpen, func(panel ui.Element) {
				panel.Style(stylePopoverPanel)
				a.settingsPanel()
			}, ui.Placement{Side: ui.SideTop, Align: s.End, Offset: 8})
		})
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
	// When a custom font override is active, no preset segment appears selected (-1).
	ui.Column().Style(s.Gap(6)).Children(func() {
		ui.Text("Font family").Style(styleSettingLabel)
		fontIdxFor := func(p FontPreset, custom string) int {
			if strings.TrimSpace(custom) != "" {
				return -1
			}
			return FontPresetIndex(p)
		}
		fontIdx := ui.NewSignal(fontIdxFor(a.FontFamily.Peek(), a.CustomFont.Peek()))
		ui.Watch(func() int {
			return fontIdxFor(a.FontFamily.Get(), a.CustomFont.Get())
		}, func(idx, _ int) {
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
		customIn := ui.TextInput(a.CustomFont).
			Placeholder("e.g. Georgia, JetBrains Mono").
			OnChange(func() {
				a.ScheduleSave()
			}).
			OnSubmit(func() {
				a.CloseSettings()
			})
		customIn.Label("Custom font family").
			Style(s.Width(s.Fill), s.FontSize(13))
	})
}
