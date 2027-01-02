# Letters

Letters is a small, native macOS viewer for Markdown and code, with light editing. It should stay fast, simple and private: no tracking, and it only goes online for web images and update checks.

- Settings work both in the Settings window and in `settings.json`, which people edit by hand. Add new ones to both. Only the sidebar's sort order (set in the sidebar) and the update check (kept by Sparkle) are in one of them. Invalid JSON must never lose their settings.
- Files belong to the user. Never overwrite changes made by another app, and never change a file's text just to display it.
- Treat opened files as untrusted. Markdown, HTML and SVG must not be able to run code. HTML pages can only use files from their own folder or the open folder they are in, and nothing from the web.
- Show Markdown the usual way. No special rules of our own.
- Prefer what macOS offers over custom code, and avoid workarounds.
- Run the app with `./build.sh run`. It opens Letters Dev, which shares nothing with the installed Letters. `./build.sh test` runs the tests.
- When a feature or shortcut changes, check `Resources/Documentation.md` and the README. When a dependency changes, update `THIRD_PARTY_NOTICES.md`.
