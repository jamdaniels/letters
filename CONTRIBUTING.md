# Contributing

Bug reports are welcome. Letters stays small on purpose, so please open an issue before a pull request.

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
