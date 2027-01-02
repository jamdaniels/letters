# Welcome to Letters

A small, native app for reading Markdown, code and plain text, with light editing when you need it.

- **Open** a file or folder: drop it on the window or press `⌘O`.
- **Edit** a file with `⌘E`, and press `⌘E` again to go back to reading.
- **Jot down** a note in a new tab with `⌘T`. Notes are kept without saving.

That’s all you need. The rest of this page is for looking things up. Find it again in the menu bar under **Help**.

## Shortcuts

| Action | Shortcut |
| --- | --- |
| Open | `⌘O` |
| Quick Open, find a file by name | `⌘P` |
| Edit or view the file | `⌘E` |
| Save | `⌘S` |
| Find in the text | `⌘F` |
| Bold, italic or link in Markdown | `⌘B`, `⌘I` or `⌘K` |
| Show or hide the sidebar | `⇧⌘B` |
| Select several files in the sidebar | `⌘`-click or `⇧`-click |
| New tab | `⌘T` |
| Close tab | `⌘W` |
| Reopen closed tab | `⇧⌘T` |
| Next or previous tab | `⌃Tab` or `⌃⇧Tab` |
| New window | `⌘N` |
| Copy the whole text | `⇧⌘C` |
| Larger, smaller or default text | `⌘+`, `⌘-` or `⌘0` |
| Settings | `⌘,` |

## Settings

Press `⌘,` to change the colors, font, text size and line width, whether files open in View or Edit mode, and more. Changes apply right away.

Turn on **Autosave** to save your edits to files by themselves, a moment after you stop typing. If another app changed the file, Letters asks which version to keep first. It is off by default, and notes in new tabs are never written to a file.

The themes are Default, GitHub, One, Catppuccin and Gruvbox. Each has a light and a dark version, and **Mode** sets which one is used: Auto follows your Mac.

All settings are also in a file named `settings.json`, which you can edit in any app. Open it with **Letters > Open Settings File** in the menu bar, or find it here:

```
~/Library/Application Support/Letters/settings.json
```

If the file has a typo, Letters ignores it until it is fixed. If you change a setting in Letters before that, a copy of your version is kept in the same folder. Its name starts with `settings.damaged`.

## Supported files

| Type | Extensions |
| --- | --- |
| Markdown | `md` `markdown` `mdown` `mkd` `mdx` |
| Web pages | `html` `htm` `svg` |
| Images | `png` `jpg` `gif` `heic` `webp` and more |
| Code | `swift` `js` `ts` `py` `rb` `go` `rs` `java` `c` `cpp` `css` `json` `yaml` `toml` `sh` `sql` and many more |

Any other text file opens as plain text. In Finder, press Space on a Markdown or code file to preview it with Letters.

## Markdown

Letters shows GitHub-style Markdown: tables, task lists, images, code blocks and more. Click a task’s box to check it off in the file.

While you edit, the **Format** menu makes the selection or the word at the cursor bold, italic or a link. Choose the same again to undo it. Return continues lists and quotes, and Return on an empty item ends them. Tab moves a list item one level in, and `⇧Tab` moves it back out. This works in Markdown files and in notes.

Write formulas between dollar signs. `$e^{i\pi} + 1 = 0$` becomes $e^{i\pi} + 1 = 0$.

A code block with the language `mermaid` becomes a diagram:

```mermaid
flowchart LR
    Open --> Read --> Edit --> Save
```
