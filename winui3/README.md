# Letters — WinUI 3 / C# baseline

Letters (minimal tabbed plain-text scratchpad) as a **C# + WinUI 3 (Windows App SDK 2.7.2)** app,
built to answer: *how small and lean can a modern, polished WinUI 3 C# app get?*
Unpackaged, self-contained Windows App SDK, **Native AOT**, zero NuGet dependencies beyond the
WinUI slice of the Windows App SDK.

## Build & run

```powershell
.\build.ps1            # Native AOT, self-contained, this machine's arch -> dist\Letters.exe
.\build.ps1 -Arch x64
.\build.ps1 -Plain     # comparison build: JIT, framework-dependent, full WinAppSDK metapackage -> dist-plain\
winapp run Letters --detach   # fast dev build (~10 s); tweak it live with `winapp devtools`
```

Requirements: .NET 10 SDK, VS 2022 Build Tools with the C++ workload for the target arch (ILC linker).
`build.ps1` puts the VS Installer folder on `PATH` because the AOT link step needs `vswhere.exe`.
Release builds use `TreatWarningsAsErrors` (0 warnings).

## Features (v1)

- Mica window, **tabs in the title bar** (`+` / `×`), folder-tab look: the selected tab and the
  content area share one surface (`TabViewItemHeaderBackgroundSelected`), no seam.
- **Menu button** at the top left (no logo, no menu bar): New tab, Open, Save, Save as, Close tab, Edit and View
  submenus, Settings, About. Built on first open, so it costs nothing at startup.
- Text files: `Ctrl+O`, `Ctrl+S`, `Ctrl+Shift+S`. A disk file is only written by an explicit save; `•` marks unsaved
  edits, closing such a tab asks first, and saving warns when another program changed the file. Encoding and line
  endings are kept. Limit 16 MB.
- Settings (`Ctrl+,`) → full-window Settings page
  (back, `Esc`, `Alt+Left`): Theme Auto/Light/Dark (live), font size 12–28 (`Ctrl+=`/`Ctrl+-`/`Ctrl+0`),
  spell check, status bar on/off.
- Tabs: `Ctrl+T` / `Ctrl+N`, `Ctrl+W` (last tab → fresh `Untitled`), `Ctrl+Tab`/`Ctrl+Shift+Tab`, `Ctrl+1..9`,
  drag-reorder, overflow scroll arrows that never run under the window buttons.
- Titles: a note without a file is called like its first line with text (else `Untitled`), which is also the name suggested
  when saving; a file tab has the file name and follows a rename in Explorer. Hovering shows the full path.
- **Window buttons inset from the edge** as one rounded group, matching the menu button; Snap layouts still appear on
  hover over maximize.
- Editor: plain multiline `TextBox`, soft wrap, placeholder `Start writing...`, spell check,
  per-tab caret + scroll restore.
- Line selection from the strip left of the text (mirrored arrow cursor): click, drag, `Shift`+click, double-click for a paragraph.
- Find (`Ctrl+F`): case-insensitive, `n / m`, `Enter` / `Shift+Enter`, `Esc`.
- Status bar: `X words` (optional).
- Session: `%APPDATA%\Letters\winui-session.json` (tabs, active tab, settings, window frame incl.
  maximized, file links and unsaved edits), debounced 450 ms + flush on close, atomic temp + rename, tolerant load (damaged file
  copied aside, BOM accepted, unknown fields ignored). `LETTERS_SESSION_DIR` points a test instance elsewhere.
- Window: default 900×640 DIP, minimum **580×300 DIP** (derived: menu button 42 + 2 arrows 88 + 2 tabs × 100
  + `+` 34 + drag 40 + window buttons 136 = 540), saved frames clamped on restore.

## Size & memory

Windows 11 ARM64 VM, 200 % scale, `win-arm64`, source of 2026-12-16 (before the menu and file commands). Method and raw runs:
[docs/measurements.md](docs/measurements.md). Memory = median of 3 runs, MB, from `Get-Process`
(Private Bytes = `PrivateMemorySize64`, WS = `WorkingSet64`, Peak = `PeakWorkingSet64`) and
`WorkingSetPrivate` (Private WS).

**Disk**

| Build | Letters.exe | Folder | Zipped | Files |
|---|---:|---:|---:|---:|
| **Native AOT** (`dist\`) | **5.70 MB** | **63.7 MB** | **21.0 MB** | **34** |
| Plain: JIT, framework-dependent, full WinAppSDK metapackage (`dist-plain\`) | 0.28 MB (+ .NET runtime installed separately) | 165.6 MB | 55.7 MB | 327 |

Largest AOT files: `Microsoft.ui.xaml.dll` 16.9 MB, `Microsoft.UI.Xaml.Controls.dll` 10.1 MB,
`Letters.exe` 6.0 MB. The rest is the WinUI runtime itself (composition, input, WinUIEdit, resources).
The plain build also ships `Microsoft.Windows.SDK.NET.dll` 26.3 MB, `onnxruntime.dll` 23.9 MB and
`DirectML.dll` 18.6 MB, none of which the app uses.

**Memory (MB)**

| Scenario | Build | Private Bytes | Private WS | WS | Peak WS |
|---|---|---:|---:|---:|---:|
| Idle after launch (1 empty tab) | **AOT** | **49.3** | **17.4** | **120.5** | 129.9 |
| | Plain | 56.5 | 23.4 | 157.7 | 169.0 |
| 3 tabs of text, all visited | **AOT** | **79.5** | **20.0** | **156.0** | 164.9 |
| | AOT, per-tab TextBox (`LETTERS_EDITOR=pertab`) | 79.8 | 21.6 | 156.6 | 166.0 |
| | Plain | 86.3 | 26.3 | 193.8 | 202.8 |
| After ~10 s typing + scrolling + resizing | **AOT** | **86.7** | **22.0** | 166.0 | **194.3** |
| | Plain | 92.7 | 27.2 | 203.4 | 232.5 |

**Cold start to first window** (`Start-Process` → `MainWindowHandle`, median of 5): AOT **138 ms**, plain 206 ms.

**What the optimizations bought** (AOT vs plain): −62 % disk, −62 % zipped, −90 % files,
idle Private WS −26 %, WS −24 %, peak WS −16 %, start −33 %.
Removing the earlier NavigationView sidebar (change request 1) saved a further 2.8 MB Private Bytes,
2.9 MB Private WS and 7.8 MB WS at idle.
Per-tab TextBoxes (keeps undo per tab) cost only ~+1.6 MB Private WS with 3 tabs. The default stays
one shared TextBox, which is the leaner option, but switching to per-tab is cheap if undo per tab matters.

## Design notes / trade-offs

- **Only `Microsoft.WindowsAppSDK.WinUI`** is referenced. The 2.x `Microsoft.WindowsAppSDK`
  metapackage also pulls AI/ML (onnxruntime, DirectML), DWriteCore, Widgets, Search: ~64 MB more.
- A publish-time target (`TrimWasdkPublish` in the csproj) drops payload an unpackaged WinUI-only
  app never loads: `.winmd`, non-English `.mui`, WebView2, bootstrapper, background-task/push proxies,
  `RestartAgent.exe`.
- `EnableMsixTooling` must stay `true` even though the app is unpackaged: it is what publishes
  `Letters.pri` (compiled XAML); without it the app dies at startup (0xC000027B).
- Native AOT gotchas hit and fixed: `AppWindow.Presenter is OverlappedPresenter` and
  `GetTemplateChild(...) is ScrollViewer/ListView` are false under AOT (objects come back as the
  base projection type) → use `.As<T>()` from CsWinRT.
- **One shared TextBox** (default) vs one per tab (`LETTERS_EDITOR=pertab`): shared is lighter but
  loses undo history when switching tabs; per-tab keeps undo per tab at the memory cost shown above.
- GC knobs (`GCConserveMemory`, gen0 size, heap hard limit) made no measurable difference: the
  managed heap is tiny; memory is native XAML / composition / DirectWrite.

## Layout

```
winui3/
  build.ps1                 one-command optimized publish (-Plain for the comparison build)
  Letters/
    Letters.csproj          lean AOT config (LettersPlain=true switches every optimization off)
    App.xaml(.cs)           resources, creates the window
    TabStyle.xaml           standard tab template; contents level with the title bar buttons
    MainWindow.xaml(.cs)    title bar (menu button + tabs + window button reserve), window placement, theme, save debounce
    MainWindow.Caption.cs   minimize / maximize / close buttons, Snap layouts region
    MainWindow.Tabs.cs      tab model <-> TabView, editor swap, caret/scroll restore, stats
    MainWindow.Find.cs      inline find bar host and search state
    FindBarView.xaml(.cs)   inline find bar (created on first open)
    MainWindow.LineSelection.cs  whole-line selection (SelectionMargin.cs supplies the cursor)
    MainWindow.Keys.cs      keyboard shortcuts
    MainWindow.Menu.cs      app menu and About
    MainWindow.Files.cs     open / save, unsaved and changed-on-disk prompts
    MainWindow.Watch.cs     follows open files that are renamed in Explorer
    MainWindow.Settings.cs  settings page show/hide, apply theme/font/spell check/status bar
    SettingsView.xaml(.cs)  full-window settings page (cards)
    Model/                  NoteTab, AppSettings, SessionData, source-generated JSON context
    Services/               SessionStore (tolerant load, atomic save), TextFile, FindEngine, TextStats
  docs/measurements.md      raw numbers and method
```
