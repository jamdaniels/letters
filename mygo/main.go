package main

import (
	"log"
	"path/filepath"
	"runtime"
	"strings"
	"sync"

	"github.com/egoist/mygo"
	"github.com/egoist/mygo/ui"
)

func toMyGoThemeSource(mode ThemeMode) mygo.ThemeSource {
	switch NormalizeThemeMode(mode) {
	case ThemeDark:
		return mygo.ThemeDark
	case ThemeLight:
		return mygo.ThemeLight
	default:
		return mygo.ThemeSystem
	}
}

func fullScreenAccelerator() string {
	if runtime.GOOS == "darwin" {
		return "Ctrl+Cmd+F"
	}
	return "F11"
}

func main() {
	sessionPath, err := DefaultSessionPath()
	if err != nil {
		log.Printf("letters: config dir unavailable, running without session persistence: %v", err)
	}
	load := LoadSessionSafe(sessionPath)
	app := NewAppStateFromLoad(load, sessionPath, true)

	// Set initial OS theme source before App.Run so the window opens in the right appearance.
	mygo.Theme.SetSource(toMyGoThemeSource(app.Theme.Peek()))
	app.applyOSTheme = func(mode ThemeMode) {
		mygo.Theme.SetSource(toMyGoThemeSource(mode))
	}

	var mainWin *mygo.Window

	runInWindow := func(fn func()) {
		if mainWin != nil {
			mainWin.Update(fn)
		}
	}
	app.postUI = runInWindow

	app.syncWindowMeta = func(title, filePath string, edited bool) {
		if mainWin == nil {
			return
		}
		var winTitle string
		switch {
		case title == "" || title == DefaultTitle:
			if edited {
				winTitle = DefaultTitle + " • — Letters"
			} else {
				winTitle = "Letters"
			}
		case edited:
			winTitle = title + " • — Letters"
		default:
			winTitle = title + " — Letters"
		}
		mainWin.SetTitle(winTitle)
		mainWin.SetDocumentEdited(edited)
		mainWin.SetRepresentedFile(filePath)
	}

	app.confirmDialog = func(title, detail string, buttons []string, defaultIdx, cancelIdx int, destructive []int, cb func(btn int)) {
		win := mainWin
		go func() {
			res, err := mygo.Dialog.Message(mygo.MessageOptions{
				Parent:             win,
				Type:               mygo.MessageWarning,
				Title:              title,
				Message:            title,
				Detail:             detail,
				Buttons:            buttons,
				DefaultButton:      defaultIdx,
				CancelButton:       cancelIdx,
				DestructiveButtons: destructive,
			})
			btn := res.Button
			if err != nil {
				btn = cancelIdx
			}
			if cb != nil {
				runInWindow(func() {
					cb(btn)
				})
			}
		}()
	}

	app.warnDialog = func(title, detail string) {
		win := mainWin
		go func() {
			_, _ = mygo.Dialog.Message(mygo.MessageOptions{
				Parent:  win,
				Type:    mygo.MessageWarning,
				Title:   title,
				Message: title,
				Detail:  detail,
				Buttons: []string{"OK"},
			})
		}()
	}

	app.revealInFolder = func(path string) {
		mygo.Shell.ShowItemInFolder(path)
	}

	app.toggleFullScreen = func() {
		if mainWin != nil {
			mainWin.ToggleFullScreen()
		}
	}

	app.openFileDialog = func(startDir string) {
		win := mainWin
		go func() {
			paths, err := mygo.Dialog.Open(mygo.OpenDialogOptions{
				Parent:      win,
				Title:       "Open File",
				DefaultPath: startDir,
				Multiple:    true,
				Filters: []mygo.FileFilter{
					{Name: "Plain Text", Extensions: []string{"txt", "md", "markdown", "log", "json", "yaml", "yml", "toml", "csv"}},
					{Name: "All Files", Extensions: []string{"*"}},
				},
			})
			if err != nil || len(paths) == 0 {
				return
			}
			runInWindow(func() {
				app.OpenPaths(paths)
				app.FocusActiveEditor()
			})
		}()
	}

	app.saveFileDialog = func(tab *Tab, startDir string, thenClose bool) {
		if tab == nil {
			return
		}
		win := mainWin
		defaultPath := tab.FilePath.Peek()
		if defaultPath == "" {
			name := tab.SuggestedFileName()
			if startDir != "" {
				defaultPath = filepath.Join(startDir, name)
			} else {
				defaultPath = name
			}
		}
		go func() {
			path, err := mygo.Dialog.Save(mygo.SaveDialogOptions{
				Parent:            win,
				Title:             "Save File",
				DefaultPath:       defaultPath,
				CreateDirectories: true,
				Filters: []mygo.FileFilter{
					{Name: "Plain Text", Extensions: []string{"txt", "md"}},
					{Name: "All Files", Extensions: []string{"*"}},
				},
			})
			if err != nil || path == "" {
				return
			}
			runInWindow(func() {
				app.SaveTabToPathAsync(tab, filepath.Clean(path), true, thenClose)
				app.FocusActiveEditor()
			})
		}()
	}

	var (
		openFilesMu      sync.Mutex
		windowReady      bool
		pendingOpenFiles []string
	)
	mygo.App.OnOpenFile(func(path string) {
		if strings.TrimSpace(path) == "" {
			return
		}
		openFilesMu.Lock()
		if !windowReady {
			pendingOpenFiles = append(pendingOpenFiles, path)
			openFilesMu.Unlock()
			return
		}
		openFilesMu.Unlock()
		runInWindow(func() {
			app.OpenPaths([]string{path})
			app.FocusActiveEditor()
		})
	})

	var shutdownOnce sync.Once
	shutdown := func() {
		shutdownOnce.Do(app.Shutdown)
	}

	mygo.App.WhenReady(func() {
		fileSubmenu := []*mygo.MenuItem{
			{
				Label:       "New Tab",
				Accelerator: "CmdOrCtrl+T",
				Click: func(*mygo.MenuItem, *mygo.Window) {
					runInWindow(func() {
						app.NewTab()
						app.FocusActiveEditor()
					})
				},
			},
			{
				Label:       "Open…",
				Accelerator: "CmdOrCtrl+O",
				Click: func(*mygo.MenuItem, *mygo.Window) {
					runInWindow(app.RequestOpenFile)
				},
			},
			{
				Label:       "Reopen Closed Tab",
				Accelerator: "CmdOrCtrl+Shift+T",
				Click: func(*mygo.MenuItem, *mygo.Window) {
					runInWindow(app.ReopenClosedTab)
				},
			},
			mygo.Separator(),
			{
				Label:       "Save",
				Accelerator: "CmdOrCtrl+S",
				Click: func(*mygo.MenuItem, *mygo.Window) {
					runInWindow(func() {
						if err := app.SaveActiveTab(); err != nil && app.Notice.Peek().Text == "" {
							app.SetNotice(err.Error(), true)
						}
					})
				},
			},
			{
				Label:       "Save As…",
				Accelerator: "CmdOrCtrl+Shift+S",
				Click: func(*mygo.MenuItem, *mygo.Window) {
					runInWindow(app.SaveAsActiveTab)
				},
			},
			mygo.Separator(),
			{
				Label: "Rename Tab…",
				Click: func(*mygo.MenuItem, *mygo.Window) {
					runInWindow(app.StartRenameActive)
				},
			},
			{
				Label: revealMenuLabel(),
				Click: func(*mygo.MenuItem, *mygo.Window) {
					runInWindow(app.RevealActiveFile)
				},
			},
			mygo.Separator(),
			{
				Label:       "Close Tab",
				Accelerator: "CmdOrCtrl+W",
				Click: func(*mygo.MenuItem, *mygo.Window) {
					runInWindow(app.CloseActiveTab)
				},
			},
		}
		if runtime.GOOS != "darwin" {
			fileSubmenu = append(fileSubmenu,
				mygo.Separator(),
				&mygo.MenuItem{
					Label:       "Settings…",
					Accelerator: "CmdOrCtrl+,",
					Click: func(*mygo.MenuItem, *mygo.Window) {
						runInWindow(app.OpenSettings)
					},
				},
			)
		}

		windowSubmenu := []*mygo.MenuItem{
			{Role: mygo.RoleMinimize},
		}
		if runtime.GOOS == "darwin" {
			windowSubmenu = append(windowSubmenu, &mygo.MenuItem{Role: mygo.RoleZoom})
		}
		windowSubmenu = append(windowSubmenu,
			mygo.Separator(),
			&mygo.MenuItem{
				Label:       "Show Next Tab",
				Accelerator: "Ctrl+Tab",
				Click: func(*mygo.MenuItem, *mygo.Window) {
					runInWindow(func() {
						app.CycleTab(1)
						app.FocusActiveEditor()
					})
				},
			},
			&mygo.MenuItem{
				Label:       "Show Previous Tab",
				Accelerator: "Ctrl+Shift+Tab",
				Click: func(*mygo.MenuItem, *mygo.Window) {
					runInWindow(func() {
						app.CycleTab(-1)
						app.FocusActiveEditor()
					})
				},
			},
		)
		if runtime.GOOS == "darwin" {
			windowSubmenu = append(windowSubmenu,
				mygo.Separator(),
				&mygo.MenuItem{Role: mygo.RoleFront},
			)
		}

		mygo.App.SetMenu(mygo.NewMenu([]*mygo.MenuItem{
			{Role: mygo.RoleAppMenu, Submenu: []*mygo.MenuItem{
				{Role: mygo.RoleAbout},
				mygo.Separator(),
				{
					Label:       "Settings…",
					Accelerator: "CmdOrCtrl+,",
					Click: func(*mygo.MenuItem, *mygo.Window) {
						runInWindow(app.OpenSettings)
					},
				},
				mygo.Separator(),
				{Role: mygo.RoleServices},
				mygo.Separator(),
				{Role: mygo.RoleHide},
				{Role: mygo.RoleHideOthers},
				{Role: mygo.RoleUnhide},
				mygo.Separator(),
				{Role: mygo.RoleQuit},
			}},
			{Label: "File", Submenu: fileSubmenu},
			{Role: mygo.RoleEditMenu, Submenu: []*mygo.MenuItem{
				{Role: mygo.RoleUndo},
				{Role: mygo.RoleRedo},
				mygo.Separator(),
				{Role: mygo.RoleCut},
				{Role: mygo.RoleCopy},
				{
					Label:       "Copy All",
					Accelerator: "CmdOrCtrl+Shift+C",
					Click: func(*mygo.MenuItem, *mygo.Window) {
						runInWindow(app.CopyActiveContent)
					},
				},
				{Role: mygo.RolePaste},
				{Role: mygo.RoleSelectAll},
				mygo.Separator(),
				{
					Label:       "Find…",
					Accelerator: "CmdOrCtrl+F",
					Click: func(*mygo.MenuItem, *mygo.Window) {
						runInWindow(app.ToggleFind)
					},
				},
				{
					Label:       "Find Next",
					Accelerator: "CmdOrCtrl+G",
					Click: func(*mygo.MenuItem, *mygo.Window) {
						runInWindow(func() {
							app.StepFind(1)
						})
					},
				},
				{
					Label:       "Find Previous",
					Accelerator: "CmdOrCtrl+Shift+G",
					Click: func(*mygo.MenuItem, *mygo.Window) {
						runInWindow(func() {
							app.StepFind(-1)
						})
					},
				},
			}},
			{Label: "View", Submenu: []*mygo.MenuItem{
				{
					Label:       "Increase Font Size",
					Accelerator: "CmdOrCtrl+Plus",
					Click: func(*mygo.MenuItem, *mygo.Window) {
						runInWindow(app.ZoomIn)
					},
				},
				{
					Label:       "Decrease Font Size",
					Accelerator: "CmdOrCtrl+-",
					Click: func(*mygo.MenuItem, *mygo.Window) {
						runInWindow(app.ZoomOut)
					},
				},
				{
					Label:       "Reset Font Size",
					Accelerator: "CmdOrCtrl+0",
					Click: func(*mygo.MenuItem, *mygo.Window) {
						runInWindow(app.ZoomReset)
					},
				},
				mygo.Separator(),
				{
					Label:       "Toggle Full Screen",
					Accelerator: fullScreenAccelerator(),
					Click: func(*mygo.MenuItem, *mygo.Window) {
						runInWindow(app.ToggleFullScreen)
					},
				},
			}},
			{Role: mygo.RoleWindowMenu, Submenu: windowSubmenu},
		}))

		mainWin = mygo.NewWindow(mygo.WindowOptions{
			Title:                "Letters",
			StateKey:             "main",
			Width:                900,
			Height:               640,
			MinWidth:             520,
			MinHeight:            380,
			TitleBarStyle:        mygo.TitleBarHidden,
			TrafficLightPosition: &mygo.Point{X: 16, Y: 15},
			TitleBarHeight:       44,
			Content:              ui.View(app.View),
		})

		mainWin.OnClose(func(*mygo.CloseEvent) {
			shutdown()
		})

		openFilesMu.Lock()
		windowReady = true
		queued := pendingOpenFiles
		pendingOpenFiles = nil
		openFilesMu.Unlock()

		runInWindow(func() {
			app.OnLaunched()
			if len(queued) > 0 {
				app.OpenPaths(queued)
				app.FocusActiveEditor()
			}
		})
	})

	mygo.App.OnBeforeQuit(func(*mygo.QuitEvent) {
		shutdown()
	})

	if err := mygo.App.Run(); err != nil {
		log.Fatal(err)
	}
}
