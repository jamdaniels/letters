# Letters — Rust Core + Native Shells Plan (`v0`)

## Goal

Build a minimal, ultra-fast, cross-platform plain-text scratchpad using a **shared Rust core** (`letters-core`) paired with **thin native OS UI shells** (AppKit on macOS, Win32 on Windows, GTK4 on Linux).

### Resource & UX targets
- **App size:** ≤ 20 MB (expected ~1–3 MB stripped).
- **Memory:** < 100 MB physical footprint, **no peaks above ~100 MB** during scrolling or window resizing (expected ~15–40 MB steady).
- **UI feel:** Instant, zero-animation state changes, crisp minimal chrome, native OS scrolling/typing/IME via each platform's built-in text widget.
- **Minimal dependencies:** Lean Rust core (`serde` + `serde_json` or zero-dep JSON; no GPU, no async runtime, no heavy crates).

---

## Decisions (Locked)

- **Subfolder:** `native/` (alongside `swift/`, `rune/`, `mygo/`).
- **macOS shell:** **Swift + AppKit** linked to `libletters_core.a` via a thin ~15-function C header (`letters_core.h`). Phase 2 Windows (`windows-rs`) and Linux (`gtk4-rs`) shells will import `letters-core` directly as a Rust crate (zero FFI).
- **Visual style:** Crisp, minimal corners (`0–2 pt` radius), flat borders, zero animations. (Polish like pill corners or subtle animations can be layered onto the shell views later without touching the core.)
- **Milestone 1 platform:** Build **Rust core + macOS shell first**, then verify binary size, memory/peaks, and feel before starting Windows/Linux.
- **Session file:** `core-session.json` inside `~/Library/Application Support/Letters/` so it stays isolated from `swift-session.json` and Rune's `session.json`.

---

## Scope

### In Scope — Phase 1 (`v0`, ship ASAP)
- **App launch & window:** Standard native window (`900×640`, min `520×380`), restores saved window frame, instant startup.
- **Tabs:** Create tab (`+` button / `Cmd+T`), switch tabs (click / `Cmd+1..9`), close tab (`×` button / `Cmd+W`; closing the last tab resets to one fresh `Untitled` tab).
- **Plain-text editing:** Native text widget, placeholder `"Start writing..."`, soft wrap, per-tab undo stack & scroll position, native copy/paste/IME/shortcuts.
- **Session persistence:** Auto-save open tabs (id, title, content, active tab) and settings debounced (~450 ms) + flush on quit, atomically written to disk and restored on launch.
- **Minimal settings (Settings popover or menu):**
  - **Theme:** `Auto` (follows OS light/dark live, default) / `Dark` / `Light`
  - **Font size:** `12–28 pt` (default `15 pt`, plus `Cmd+=` / `Cmd+-` / `Cmd+0`)
- **Minimal native menu bar:** App (Settings `Cmd+,`, Quit), File (New Tab, Close Tab), Edit (Undo, Redo, Cut, Copy, Paste, Select All).

### Explicitly Out of Scope — Phase 2 (later)
- Disk file Open / Save / Save As, dirty indicators, file conflict detection, UTF-16 encodings, drag-and-drop files
- Close confirmation dialogs & Reopen Closed Tab history
- In-note Find / search (`Cmd+F`)
- Custom font families, font presets, spellcheck toggle
- Inline tab rename & drag-to-reorder tabs
- Tooltips, status-bar word count / last-edited timestamps, copy-all button
- Animations / transitions
- Windows (`windows-rs` + Win32 RichEdit) and Linux (`gtk4-rs` + `GtkTextView`) shells
- Auto-updates (Sparkle on macOS; lightweight GitHub Releases Rust updater on Windows/Linux)

---

## Repository Layout (`native/`)

```text
native/
├── Cargo.toml                 # Workspace root (members = ["core"])
├── core/                      # Shared Rust core library (no UI, no GPU, no platform UI deps)
│   ├── Cargo.toml             # crate-type = ["rlib", "staticlib"]
│   ├── include/
│   │   └── letters_core.h     # Small C ABI header for Swift (and any non-Rust shell)
│   └── src/
│       ├── lib.rs             # Public Rust API + Engine state
│       ├── model.rs           # Tab, Settings, ThemePref, SessionData, defaults/clamping
│       ├── session.rs         # OS config path, atomic write, JSON load/save (+ backup)
│       └── ffi.rs             # Thin extern "C" wrapper over Engine (opaque handle)
├── macos/                     # macOS AppKit shell (SwiftPM executable linking libletters_core.a)
│   ├── Package.swift          # Links core/include + target/release/libletters_core.a
│   ├── build.sh               # Builds Rust staticlib -> Swift release -> Letters Core.app -> install
│   └── Sources/
│       ├── CLettersCore/      # SwiftPM C module wrapping letters_core.h
│       └── LettersMac/        # Thin AppKit views + CoreBridge wrapper
├── windows/                   # (Phase 2) Rust + Win32 shell — depends directly on `core` rlib (no FFI)
└── linux/                     # (Phase 2) Rust + GTK4 shell — depends directly on `core` rlib (no FFI)
```

> **Why this boundary works well:**
> - **Windows & Linux** shells (Phase 2) can be written in Rust and import `letters-core` directly as a normal crate — zero FFI overhead.
> - **macOS** links `libletters_core.a` into a SwiftPM AppKit executable via a tiny C header (`letters_core.h`), letting us reuse the proven AppKit editor and window code from `swift/`.

---

## Core Architecture & Boundaries

### What lives in `letters-core` (Rust)
All app state, invariants, and persistence — zero UI framework code:
- **`ThemePref`:** `Auto` (0) | `Dark` (1) | `Light` (2).
- **`Settings`:** `theme: ThemePref`, `font_size: u8` (clamped `12..=28`, default `15`).
- **`Tab`:** `id: u64`, `title: String` (default `"Untitled"`), `content: String`.
- **`Engine`:**
  - `tabs: Vec<Tab>` (invariant: always `>= 1` tab), `active_index: usize`, `next_tab_id: u64`, `settings: Settings`, `session_path: Option<PathBuf>`, `dirty_session: bool`.
  - Operations:
    - `load_or_default(session_path) -> Engine`
    - `new_tab() -> u64` (appends `Untitled`, selects it)
    - `select_tab(index) -> bool`
    - `close_tab(index) -> bool` (if last tab, replaces with fresh empty `Untitled`)
    - `set_tab_content(tab_id, &str)`
    - `set_theme(ThemePref)`
    - `set_font_size(u8)` / `zoom_in()` / `zoom_out()` / `zoom_reset()`
    - `save_now() -> Result<(), String>` (atomic temp-file + rename write; writes backup on successful load)
  - Note: Keep `SessionData` JSON schema clean and forward-compatible (`version`, `tabs`, `active_tab`, `settings`), ignoring unknown fields so Phase 2 fields (`file_path`, `encoding`, `recently_closed`) can be added without breaking v0 sessions.

### Thin C ABI (`letters_core.h`) for macOS Swift shell
Keep the FFI surface minimal (~15 functions) using an opaque `LettersCore*` pointer and UTF-8 strings:
- Lifecycle: `letters_core_open(path_utf8_or_null)`, `letters_core_free(ptr)`, `letters_core_string_free(str_ptr)`
- Tabs: `letters_core_tab_count`, `letters_core_active_index`, `letters_core_tab_id(idx)`, `letters_core_tab_title(idx)`, `letters_core_tab_content(idx)`
- Mutations: `letters_core_new_tab`, `letters_core_select_tab(idx)`, `letters_core_close_tab(idx)`, `letters_core_set_tab_content(id, utf8)`
- Settings: `letters_core_theme`, `letters_core_set_theme(u8)`, `letters_core_font_size`, `letters_core_set_font_size(u8)`
- Persistence: `letters_core_save(ptr)` (returns status code; shell triggers debounced save on a 450 ms timer and synchronous flush on app terminate)

### What lives in the native shell (`macos/` in v0)
Only OS integration and presentation — no duplicated business logic:
- Native window, appearance binding (`NSAppearance` for Auto/Dark/Light), native menu bar & keyboard shortcuts.
- **macOS AppKit shell (`native/macos/`):**
  - Minimal flat tab bar with crisp `0–2 pt` corners, flat borders, instant active state, and zero animations (no drag/rename in v0).
  - Single shared `NSScrollView` swapping per-tab `EditorPane` (`NSTextView` + per-tab `UndoManager` + saved scroll offset).
  - Minimal settings popover (Theme segmented control + Font size `-` / `15 pt` / `+`), opening/closing instantaneously with no animation.
  - Debounce timer (~450 ms) calling `letters_core_save` on a background queue, plus synchronous flush on quit.

---

## Reusable Code & Assets in This Repo

Link and adapt from existing files rather than starting from scratch:

- **macOS AppKit editor (high reuse):**
  - `swift/Sources/Letters/Editor/LettersTextView.swift` — TextKit 1 non-contiguous layout, `CaretFittingLayoutManager` (keeps caret height clean with `1.4` line height), plain-text defaults (disables smart quotes/dashes/substitutions). Strip Find highlights & file drop for v0.
  - `swift/Sources/Letters/Editor/EditorPane.swift` — Per-tab `NSTextView` + dedicated `UndoManager` + `savedScrollOrigin`.
- **macOS window, theme, & chrome (adapt & simplify):**
  - `swift/Sources/Letters/Appearance/Theme.swift` — Proven light/dark sRGB palette (`#FAF9F7` / `#1E1F22` bg, accessible text contrast, `NSAppearance` mapping for Auto/Dark/Light).
  - `swift/Sources/Letters/Window/MainWindowController.swift` — Window setup, single shared `NSScrollView` pattern, frame autosave, theme switching. Trim down heavily for v0 (drop Find, DocumentController, StatusBar stats).
  - `swift/Sources/Letters/Views/TabBarView.swift` & `SettingsPopoverController.swift` — Reference for layout/constraints; strip animations, drag-reorder, inline rename, font presets, spellcheck, and tooltips for v0.
  - `swift/Sources/Letters/App/AppDelegate.swift` & `MainMenu.swift` — Minimal lifecycle + menu wiring.
- **macOS packaging & icon (direct reuse):**
  - `swift/Resources/AppIcon.icon` — App icon asset.
  - `swift/build.sh` — Template for `actool`, `Info.plist`, `strip`, ad-hoc `codesign`, and `~/Applications` install (use bundle name `Letters Core`, ID `app.letters.core`).
- **Rust core reference (patterns to reuse):**
  - `rune/src/session.rs` — Atomic temp-file write + backup/recovery helpers and OS config path resolution (`~/Library/Application Support/Letters/`, `%APPDATA%\Letters`, `~/.config/letters`).
  - `rune/src/model/tab.rs` & `rune/src/model/mod.rs` — Title sanitization, font clamping, and `ThemePref` serde normalization.

---

## Implementation Steps (For Next Agent)

1. **Scaffold `native/` workspace & `letters-core`:**
   - Implement `model.rs`, `session.rs`, `lib.rs` with size-tuned `[profile.release]` (`strip = true`, `opt-level = "z"`, `lto = "fat"`, `codegen-units = 1`, `panic = "abort"`).
   - Write unit tests for critical invariants: always `>= 1` tab, active index clamping, font size clamping, atomic session save/load round-trip.
2. **Add C FFI (`ffi.rs` + `include/letters_core.h`):**
   - Implement the ~15 `extern "C"` functions with null-safety and clear ownership rules (`letters_core_string_free`).
   - Verify `cargo build --release` builds `libletters_core.a` cleanly with zero clippy warnings.
3. **Build minimal `native/macos/` AppKit shell:**
   - Wire `Package.swift` with `CLettersCore` target linking `libletters_core.a`.
   - Implement `CoreBridge.swift` wrapping the C API into ergonomic Swift calls.
   - Build trimmed-down AppKit UI reusing `LettersTextView`, `EditorPane`, and `Theme` from `swift/`: top tab bar (`+`, click, `×`), plain-text editor, minimal bottom bar with Settings button (`Auto`/`Dark`/`Light` + font size `-`/`+`), native menus, debounced save + quit flush. No tooltips, no animations, no Find, no file I/O.
4. **Bundle, verify, and measure:**
   - Add `native/macos/build.sh` to build Rust `staticlib` + Swift `-Osize` release + `Letters Core.app` and install to `~/Applications/Letters Core.app`.
   - Run `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, `cargo test`, and `swift build -c release -Xswiftc -warnings-as-errors`.
   - Measure stripped executable size, `.app` bundle size, launch `phys_footprint`, and peak `phys_footprint` during scrolling/resizing (verify **≤ 20 MB** size and **< 100 MB** peak RAM).
