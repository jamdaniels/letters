<p align="center">
  <img src="assets/icon.png" width="128" alt="Letters app icon">
</p>

<h1 align="center">Letters</h1>

<p align="center">A small, native code and Markdown viewer for macOS.</p>

<p align="center">
  <a href="https://github.com/jamdaniels/letters/releases/latest">Download latest release</a> · Apple silicon · macOS 26 or later
</p>

<p align="center">
  <img src="assets/screenshot-markdown.jpg" width="720" alt="Letters with a folder in the sidebar and a Markdown page that has a table, a diagram and a formula">
</p>

## What it shows

- **Markdown** with tables, task lists, images, LaTeX math and Mermaid diagrams.
- **Code** with syntax colors, plus line numbers while you edit.
- **HTML, SVG and images**, rendered.
- **Quick Look**: press Space on a Markdown, code, log or subtitle file in Finder.

## Usage

- **Open** files and folders with ⌘O (or drag them in). A folder gets its own window with a sidebar.
- **Find** a file by name with ⌘P, or text in the current one with ⌘F.
- **Edit** a file with ⌘E for quick changes, or jot down a note in a new tab (⌘T).

<p align="center">
  <img src="assets/screenshot-side-by-side.jpg" width="820" alt="Two Letters windows side by side: a Swift file with syntax colors and a Markdown file with a task list, code and a table">
</p>

## Good to know

- Tabs, windows and notes come back when you reopen Letters.
- Open files update when another app changes them. If you have unsaved edits, Letters asks which version to keep.
- Theme, font, text size, line width and default open mode are in Settings (⌘,). Looking for a font? [Katagami](https://github.com/Kevin-Liu-01/Katagami) is free and works great for both text and code.
- Notes and settings are stored in `~/Library/Application Support/Letters`. Changes to `settings.json` there apply right away (Letters > Open Settings File).
- No tracking. HTML and SVG pages can't run scripts or load anything from the web. Letters only goes online to load web images in Markdown files and, if you allow automatic update checks in Settings, to check GitHub for a new version once a day.

## Install

[Download the latest release](https://github.com/jamdaniels/letters/releases/latest), open `Letters.dmg` and drag Letters to Applications. Open it once so Finder registers the Quick Look extension.

## Development

Building from source is optional and needs the full Xcode 26 or later, not just the Command Line Tools.

```sh
git clone https://github.com/jamdaniels/letters.git
cd letters
./build.sh install
```

This builds Letters and installs it in `/Applications`, in place of the copy there. A self-built Letters doesn't update itself.

For development, `./build.sh run` builds and opens Letters Dev, a separate app that shares no settings, sessions or notes with the installed one. It has no Quick Look extension, so previews stay with the installed Letters; `./build.sh quicklook` includes it until the next `./build.sh run`. `./build.sh test` runs the tests, and `./release.sh` makes a signed, notarized `Letters.dmg` and update feed without publishing. There is no Xcode project; open `Package.swift` in Xcode instead.

- `Sources/Letters`: the AppKit app and Quick Look extension
- `Sources/LettersCore`: documents, sessions, search and Markdown parsing, without any UI
- `Sources/LettersDiagrams`: sandboxed helper that renders Mermaid diagrams and images

Letters uses [HighlightKit](https://github.com/PhraseHQ/HighlightKit), [SwaTex](https://github.com/PhraseHQ/SwaTex), [MermaidKit](https://github.com/2389-research/MermaidKit) and [Sparkle](https://github.com/sparkle-project/Sparkle). Their licenses are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Contributing

Bug reports are welcome. Letters stays small on purpose, so please open an issue before a pull request.

## License

[MIT](LICENSE)
