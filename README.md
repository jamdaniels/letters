# Letters

A small, native text and Markdown editor for macOS. Notes live in tabs and are saved as you type; files and folders open next to them.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-dark.png">
  <img src="docs/screenshot-light.png" width="800" alt="Letters with a folder in the sidebar and a Markdown file that has a task list, a table, a formula, a diagram and code">
</picture>

## Features

- **Notes without files:** New tabs keep their text without being saved anywhere. Tabs and windows come back after a restart.
- **Markdown:** GitHub-style tables, task lists, callouts, local images and simple HTML, plus LaTeX math and Mermaid diagrams. ⌘E switches between viewing and editing.
- **Code:** Syntax colors and line numbers.
- **HTML, SVG and images:** Shown rendered. HTML pages can't run scripts or load anything from the web.
- **Folders:** A sidebar with the files, and Quick Open (⌘P) to find them by name.
- **Live reload:** Open files update when another app changes them. If you have unsaved edits, Letters asks which version to keep.
- **Appearance:** Light and dark, any installed font, adjustable text size and line width.

Letters makes no network connections. Links open in your browser.

## Requirements

- macOS 26 or later
- To build: Xcode 26 or later (the full app, for the icon)

Letters is built and tested on Apple silicon. Intel Macs are untested.

## Install from source

```sh
git clone https://github.com/jamdaniels/letters.git
cd letters
./build.sh install
```

This builds Letters and puts it in `~/Applications`. Run it again after a `git pull` to update; it asks a running Letters to quit first.

## Shortcuts

| Shortcut | Action |
|---|---|
| ⌘T, ⌘W, ⇧⌘T | New tab, close tab, reopen closed tab |
| ⌘N | New window |
| ⌘O, ⌘P | Open a file or folder, Quick Open |
| ⌘E | Switch between viewing and editing |
| ⌘B | Show or hide the sidebar |
| ⌘F, ⌘G, ⇧⌘G | Find, next match, previous match |
| ⌘+, ⌘−, ⌘0 | Larger, smaller, default text size |

## Where your data is

Unsaved notes, open tabs and settings are JSON files in `~/Library/Application Support/Letters`. Files you open stay where they are and change only when you save.

## Development

```sh
./build.sh build   # .build/app/Letters.app
./build.sh run     # build and open
./build.sh test    # run the tests
./build.sh all     # build and test
```

Letters is a Swift package without an Xcode project; Xcode can open `Package.swift` directly.

- `Sources/LettersCore`: documents, sessions, search and Markdown parsing, without any UI
- `Sources/Letters`: the AppKit app
- `Tests`: tests for both

It uses [HighlightKit](https://github.com/PhraseHQ/HighlightKit) for syntax colors, [SwaTex](https://github.com/PhraseHQ/SwaTex) for math and [MermaidKit](https://github.com/2389-research/MermaidKit) for diagrams. Their licenses are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
