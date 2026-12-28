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
- **Quick Look**: press Space on a Markdown or code file in Finder.

<p align="center">
  <img src="assets/screenshot-side-by-side.jpg" width="820" alt="Two Letters windows side by side: a Swift file with syntax colors and a Markdown file with a task list, code and a table">
</p>

## Good to know

- Tabs, windows and notes come back when you reopen Letters.
- Open files update when another app changes them. If you have unsaved edits, Letters asks which version to keep.
- Theme, font, text size and line width are in the settings (⌘,).
- Notes and settings are stored in `~/Library/Application Support/Letters`.
- No tracking. Letters only goes online to load web images in Markdown files. HTML pages can't run scripts or load anything from the web.

## Install

Requires macOS 26 or later and the full Xcode 26 or later, not just the Command Line Tools.

```sh
git clone https://github.com/jamdaniels/letters.git
cd letters
./build.sh install
```

This builds Letters and puts it in `~/Applications`. To update, run `git pull` and `./build.sh install` again.

Letters is built and tested on Apple silicon. Intel Macs are untested.

## Development

`./build.sh run` builds and opens the app, `./build.sh test` runs the tests. There is no Xcode project; open `Package.swift` in Xcode instead.

- `Sources/Letters`: the AppKit app
- `Sources/LettersCore`: documents, sessions, search and Markdown parsing, without any UI

Letters uses [HighlightKit](https://github.com/PhraseHQ/HighlightKit), [SwaTex](https://github.com/PhraseHQ/SwaTex) and [MermaidKit](https://github.com/2389-research/MermaidKit). Their licenses are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Contributing

Bug reports are welcome. Letters stays small on purpose, so please open an issue before a pull request.

## License

[MIT](LICENSE)
