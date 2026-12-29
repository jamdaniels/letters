<p align="center">
  <img src="assets/icon.png" width="128" alt="Letters app icon">
</p>

<h1 align="center">Letters</h1>

<p align="center">A small, native code and Markdown viewer for macOS.</p>

<p align="center">
  <img src="assets/screenshot-markdown.jpg" width="720" alt="Letters with a folder in the sidebar and a Markdown page that has a table, a diagram and a formula">
</p>

## Usage

- **Open** files and folders with ⌘O. A folder gets its own window with a sidebar.
- **Find** a file by name with ⌘P, or text in the current one with ⌘F.
- **Edit** a file with ⌘E for quick changes, or jot down a note in a new tab.

## What it shows

- **Markdown** with tables, task lists, images, LaTeX math and Mermaid diagrams.
- **Code** with syntax colors, plus line numbers while you edit.
- **HTML, SVG and images**, rendered.
- **Quick Look**: press Space on a Markdown, code, log or subtitle file in Finder.

<p align="center">
  <img src="assets/screenshot-side-by-side.jpg" width="820" alt="Two Letters windows side by side: a Swift file with syntax colors and a Markdown file with a task list, code and a table">
</p>

## Good to know

- Tabs, windows and notes come back when you reopen Letters.
- Open files update when another app changes them. If you have unsaved edits, Letters asks which version to keep.
- Theme, font, text size and line width are in the settings (⌘,).
- Looking for a nice font? Try [Katagami](https://github.com/Kevin-Liu-01/Katagami). It's free and works great for both text and code.
- Notes and settings are stored in `~/Library/Application Support/Letters`.
- No tracking. Letters only goes online to load web images in Markdown files and to update itself. HTML pages can't run scripts or load anything from the web.
- If you allow automatic update checks, Letters asks GitHub for a new version once a day. Change this in the settings.

## Install

1. [Download the latest release](https://github.com/jamdaniels/letters/releases/latest), open `Letters.dmg` and drag Letters to Applications.
2. Open Letters. It tells you when there is a new version, if you allow it to check.

Requires a Mac with Apple silicon and macOS 26 or later.

## Build from source

Optional, and needs the full Xcode 26 or later, not just the Command Line Tools.

```sh
git clone https://github.com/jamdaniels/letters.git
cd letters
./build.sh install
```

This builds Letters and puts it in `~/Applications`.

## Development

`./build.sh run` builds and opens the app, `./build.sh test` runs the tests. There is no Xcode project; open `Package.swift` in Xcode instead. `./release.sh` makes a signed and notarized `Letters.dmg` and its update feed; it publishes nothing.

- `Sources/Letters`: the AppKit app
- `Sources/LettersCore`: documents, sessions, search and Markdown parsing, without any UI

Letters uses [HighlightKit](https://github.com/PhraseHQ/HighlightKit), [SwaTex](https://github.com/PhraseHQ/SwaTex), [MermaidKit](https://github.com/2389-research/MermaidKit) and [Sparkle](https://github.com/sparkle-project/Sparkle). Their licenses are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Contributing

Bug reports are welcome. Letters stays small on purpose, so please open an issue before a pull request.

## License

[MIT](LICENSE)
