<p align="center">
  <img src="assets/icon.png" width="128" alt="Letters app icon">
</p>

<h1 align="center">Letters</h1>

<p align="center">A small, native text and Markdown editor for macOS.</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshot-dark.png">
    <img src="assets/screenshot-light.png" width="720" alt="Letters with a folder in the sidebar and a Markdown file that has a task list, a table, a formula, a diagram and code">
  </picture>
</p>

## Usage

- **Write** in a new tab. Notes are saved as you type, without a file.
- **Open** files and folders with ⌘O. A folder gets its own window with a sidebar.
- **Switch** between viewing and editing a file with ⌘E.
- **Find** a file by name with ⌘P, or text in the current one with ⌘F.

## What it shows

- **Markdown** with tables, task lists, local images, LaTeX math and Mermaid diagrams.
- **Code** with syntax colors and line numbers.
- **HTML, SVG and images**, rendered.

## Good to know

- Tabs, windows and notes come back when you reopen Letters.
- Open files update when another app changes them. If you have unsaved edits, Letters asks which version to keep.
- Theme, font, text size and line width are in the settings (⌘,).
- Notes and settings are stored in `~/Library/Application Support/Letters`.
- No network access, no tracking. HTML pages can't run scripts or load anything from the web.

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
