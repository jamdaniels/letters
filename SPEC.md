# Letters — Project Specification (v0.1 Prototype)

## Goal & Purpose

**Letters** is a super fast, minimal, lightweight, cross-platform plain-text editor and scratchpad for quickly jotting down daily notes, drafts, and thoughts.

- **Why it exists:** Built-in editors like macOS TextEdit feel dated and awkward for quick tabbed scratchpads, while Windows Notepad and modern alternatives have grown bloated with AI features and heavy runtimes. Letters exists to open instantly, stay out of the way, consume minimal memory and disk space, and just work across macOS, Windows, and Linux.
- **Distribution model:** Open-source GitHub repository (GitHub Releases + build from source). No App Store or Windows Store distribution required.
- **Purpose of this dual prototype (`mygo/` vs. `rune/`):** Before committing to a single stack, we are building the exact same v0.1 specification in two promising native GPU frameworks—**MyGo Native UI** (`github.com/egoist/mygo`, pure Go, `CGO_ENABLED=0`) and **Rune** (`github.com/anomalyco/rune`, pure Rust)—so we can compare real-world binary size, idle RAM, cold launch feel, typing/IME ergonomics, and developer experience side by side on the same machine.

---

## Architecture & Repository Layout

- `mygo/` — Native UI (`package ui`) implementation in pure Go (`CGO_ENABLED=0`).
- `rune/` — Native GPU implementation in pure Rust (`anomalyco/rune` + `rune-kit` / `rune-edit`).
- Both implementations target feature parity against this spec and keep session/settings data in the OS app config/data directory (never inside the repository).

---

## Functional Requirements (v0.1)

### 1. Window & Appearance
- **Standard native OS window** (custom borderless chrome and Focus mode are explicitly *not* required).
- **Themes:** Light and Dark themes supported; **Auto** (follows OS appearance and updates when the system theme changes) is the default.
- **Clean, calm aesthetic:** Soft dark charcoal / clean light paper canvas, generous editor padding, muted chrome, zero top-right hamburger/menu button.
- **Layout:**
  - Top bar: Lightweight horizontal tab strip (`+` button to add a tab, `×` on tabs to close).
  - Main area: Full-bleed padded plain-text editing canvas.
  - Inline Find bar: Appears cleanly when triggered (`Cmd/Ctrl+F`), hidden by default.
  - Bottom status bar: Monospace stats on the left (`X words · <last edited>`), settings cog (`⚙`) on the right.

### 2. Tabs
- Support multiple open tabs in a single window.
- New tabs default to the title **`Untitled`** and empty body with placeholder **`Start writing...`**.
- **Actions & Shortcuts:**
  - New tab: `+` button or `Cmd/Ctrl+T`.
  - Close tab: `×` button or `Cmd/Ctrl+W` (if closing the last tab, reset to a fresh empty `Untitled` tab or close gracefully).
  - Switch tabs: click tab (and `Cmd/Ctrl+1..9` / `Ctrl+Tab` where practical).
  - **Rename tab:** Double-click a tab title to rename it inline (Enter to confirm, Escape to cancel).
  - **Dirty indicator:** Show a subtle indicator (e.g., `•`) on tabs backed by a disk file that have unsaved edits.

### 3. Plain-Text Editor
- Plain text only (UTF-8).
- Placeholder when empty: `Start writing...`.
- Soft word-wrap and smooth vertical scrolling.
- Standard OS text editing ergonomics: cursor & word navigation, text selection, cut/copy/paste, select all, undo/redo, accented characters / IME composition.
- **Typography:**
  - Default font size: **`15 pt`** (adjustable `12–28 pt`).
  - Font zoom shortcuts: `Cmd/Ctrl +` (increase), `Cmd/Ctrl -` (decrease), `Cmd/Ctrl 0` (reset to `15 pt`).
  - Font family presets: System Sans (default), Monospace, Serif — **plus a custom font family text input** allowing the user to type any installed font family name.

### 4. Inline Find (`Cmd/Ctrl+F`)
- Toggle an inline find bar via `Cmd/Ctrl+F`; dismiss via `Escape` or close button.
- Case-insensitive substring search in the active tab.
- Match counter (e.g., `2 / 5` or `0 matches`) with Next (`Enter` / button) and Previous (`Shift+Enter` / button) navigation that moves focus/selection/scroll to the matched occurrence.

### 5. Status Bar & Settings (`⚙`)
- Bottom-left monospace readout: `<words> words` plus `· <last edited>` once edited (compact relative/short time, with full date and time on hover; updates live as you type or switch tabs).
- Bottom-right `⚙` button toggles a compact settings popover/panel containing:
  - **Theme:** `Auto` (default) / `Dark` / `Light`
  - **Font size:** stepper/controls (`12–28 pt`)
  - **Font family:** quick presets (`Sans`, `Mono`, `Serif`) + **custom font family input** (type any installed font name to apply)

### 6. Files, Auto-Save & Session Persistence
- **Session auto-save & restore:** All open tabs (titles, contents, active tab, associated file paths, dirty flags) and user settings (theme, font size, font family) auto-save debounced to the OS app config/data directory (e.g., `~/Library/Application Support/Letters/` on macOS, `%APPDATA%/Letters/` on Windows, `~/.config/letters/` on Linux) and restore automatically on next launch.
- **Disk files (explicit save):**
  - Open (`Cmd/Ctrl+O`): Native file open dialog for `.txt`, `.md`, or any plain-text file; opens in a tab (or reuses an untouched empty `Untitled` tab) named after the file.
  - Save (`Cmd/Ctrl+S`): Explicitly writes to the linked disk file and clears its dirty flag (if the tab is a scratchpad with no disk path yet, triggers Save As).
  - Save As (`Cmd/Ctrl+Shift+S`): Native save dialog; links the tab to the new file path, updates the tab title, and writes to disk.
  - **Safety rule:** Edits to disk-backed files are **never auto-overwritten onto the disk file** without explicit `Cmd/Ctrl+S`, while still being backed up in session storage so nothing is lost if the app quits or crashes.
- **Native OS Menu Bar:** Standard `File` (`New Tab`, `Open…`, `Save`, `Save As…`, `Close Tab`) and `Edit` (`Undo`, `Redo`, `Cut`, `Copy`, `Paste`, `Select All`, `Find…`) menu entries wired to the same actions and shortcuts.

---

## Non-Goals (Out of Scope for v0.1)

- Custom borderless window chrome / Focus mode
- Rich text, Markdown preview, or syntax highlighting
- Cloud sync, plugins, or AI features
- App Store / Windows Store packaging

---

## Prototype Comparison Criteria

Once both `mygo/` and `rune/` compile and run, we will compare them on:

1. **Release binary size** (stripped release build on macOS arm64)
2. **Idle & active memory usage** (physical footprint / RSS with 3 open tabs)
3. **Cold launch speed & typing/scrolling feel** (including IME, undo/redo, Find, custom font rendering)
4. **Compile time & developer ergonomics** (incremental rebuilds, API clarity, stability)
5. **Cross-platform readiness** (CI build simplicity for macOS, Windows, Linux)
