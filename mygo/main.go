package main

import (
	"log"
	"path/filepath"
	"strings"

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

func main() {
	sessionPath, err := DefaultSessionPath()
	if err != nil {
		log.Printf("letters: config dir unavailable, running without session persistence: %v", err)
	}
	sess, err := LoadSession(sessionPath)
	if err != nil {
		log.Printf("letters: could not load saved session (%v), starting fresh", err)
		sess = DefaultSession()
	}

	app := NewAppState(sess, sessionPath)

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

	app.syncWindowTitle = func(title string, edited bool) {
		if mainWin == nil {
			return
		}
		if title == "" || title == DefaultTitle {
			mainWin.SetTitle("Letters")
		} else {
			mainWin.SetTitle(title + " — Letters")
		}
		mainWin.SetDocumentEdited(edited)
	}

	app.showError = func(title, detail string) {
		go mygo.Dialog.Error(title, detail)
	}

	app.openFileDialog = func() {
		win := mainWin
		go func() {
			paths, err := mygo.Dialog.Open(mygo.OpenDialogOptions{
				Parent:   win,
				Title:    "Open File",
				Multiple: true,
				Filters: []mygo.FileFilter{
					{Name: "Plain Text", Extensions: []string{"txt", "md", "markdown", "log", "json", "yaml", "yml", "toml", "csv"}},
					{Name: "All Files", Extensions: []string{"*"}},
				},
			})
			if err != nil || len(paths) == 0 {
				return
			}
			runInWindow(func() {
				for _, p := range paths {
					if err := app.OpenFileFromPath(p); err != nil {
						app.showError("Could not open file", err.Error())
					}
				}
				app.FocusActiveEditor()
			})
		}()
	}

	app.saveFileDialog = func(tab *Tab) {
		if tab == nil {
			return
		}
		win := mainWin
		defaultPath := tab.FilePath.Peek()
		if defaultPath == "" {
			name := SanitizeTabTitle(tab.Title.Peek())
			if !strings.Contains(name, ".") {
				name += ".txt"
			}
			defaultPath = name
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
				if err := app.SaveTabToPath(tab, filepath.Clean(path)); err != nil {
					app.showError("Could not save file", err.Error())
				}
				app.FocusActiveEditor()
			})
		}()
	}

	mygo.App.WhenReady(func() {
		mygo.App.SetMenu(mygo.NewMenu([]*mygo.MenuItem{
			{Role: mygo.RoleAppMenu},
			{Label: "File", Submenu: []*mygo.MenuItem{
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
						app.RequestOpenFile()
					},
				},
				mygo.Separator(),
				{
					Label:       "Save",
					Accelerator: "CmdOrCtrl+S",
					Click: func(*mygo.MenuItem, *mygo.Window) {
						runInWindow(func() {
							if err := app.SaveActiveTab(); err != nil {
								app.showError("Could not save file", err.Error())
							}
						})
					},
				},
				{
					Label:       "Save As…",
					Accelerator: "CmdOrCtrl+Shift+S",
					Click: func(*mygo.MenuItem, *mygo.Window) {
						runInWindow(func() {
							app.SaveAsActiveTab()
						})
					},
				},
				mygo.Separator(),
				{
					Label:       "Close Tab",
					Accelerator: "CmdOrCtrl+W",
					Click: func(*mygo.MenuItem, *mygo.Window) {
						runInWindow(func() {
							app.CloseActiveTab()
							app.FocusActiveEditor()
						})
					},
				},
			}},
			{Role: mygo.RoleEditMenu, Submenu: []*mygo.MenuItem{
				{Role: mygo.RoleUndo},
				{Role: mygo.RoleRedo},
				mygo.Separator(),
				{Role: mygo.RoleCut},
				{Role: mygo.RoleCopy},
				{Role: mygo.RolePaste},
				{Role: mygo.RoleSelectAll},
				mygo.Separator(),
				{
					Label:       "Find…",
					Accelerator: "CmdOrCtrl+F",
					Click: func(*mygo.MenuItem, *mygo.Window) {
						runInWindow(func() {
							app.ToggleFind()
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
			}},
			{Role: mygo.RoleWindowMenu},
		}))

		mainWin = mygo.NewWindow(mygo.WindowOptions{
			Title:                "Letters",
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
			_ = app.SaveNow()
		})
	})

	mygo.App.OnBeforeQuit(func(*mygo.QuitEvent) {
		_ = app.SaveNow()
	})

	if err := mygo.App.Run(); err != nil {
		log.Fatal(err)
	}
}
