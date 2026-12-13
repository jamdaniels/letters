# Letters — Swift macOS app review and improvements

**Date:** 2026-12-13  
**Scope:** The complete [`swift/`](swift/) implementation, including the editor, window management, tabs, settings, file handling, persistence, tests, build script, app bundle configuration and icon resources.  
**Status:** Review and recommendations only. No application source files were changed.

## Overall assessment

Letters is already a solid native macOS app. Its small executable, native text editing, straightforward state management and minimal window chrome fit the [project specification](SPEC.md) well. **Keep AppKit and the current visual design. Fix document and session safety first.**

A SwiftUI rewrite, a project-wide MVVM conversion, a different text engine or third-party dependencies would add complexity without solving the most important problems found in this review.

| Area | Assessment |
|---|---|
| Technology choices | Excellent |
| Native macOS integration | Good |
| Editor implementation | Very good |
| Architecture | Good, with several responsibilities concentrated in the window controller |
| Data safety | Needs improvement |
| Performance | Good for normal notes; some operations scale poorly with document size |
| Maintainability | Good |
| Build system | Works well, but duplicates SwiftPM configuration |
| Test coverage | Good foundation, with important gaps |

The main opportunities are to protect drafts and disk files, use more of AppKit's built-in behavior, remove repetitive code, improve large-document performance and prepare for Swift 6 concurrency checking.

## Review method and verification

The review used the locally installed Codex **Build macOS Apps** plugin at `~/.codex/plugins/cache/openai-curated-remote/build-macos-apps/0.1.4/`, particularly its AppKit, window management, responder-chain, SwiftPM and testing guidance. The `improve` skill was not used.

Builds, tests and additional probes ran against an isolated copy with temporary documents and session files. The probes exercised the core models and an AppKit window controller without using the live Letters session. The reviewed source copy was compared with the originals afterward. This was not a full interactive UI, VoiceOver or IME test pass.

| Check | Result |
|---|---|
| `swift build` | Passed |
| `./build.sh all` release build with warnings as errors | Passed |
| Existing custom test suite | 10 passed, 0 failed |
| `codesign --verify --strict` | Passed |
| `plutil -lint` on the generated `Info.plist` | Passed |
| Independent per-tab undo histories | Verified |
| Dirty state after undoing back to saved content | Verified |
| `swift test` | No registered test target |
| Explicit Swift 6 language-mode type check | Concurrency errors |

The stripped release **executable** was approximately **355 KB** on the Apple Silicon machine used for the review. This is not the size of the entire `.app` bundle. The installed compiler was Swift 6.4.2; the application targets macOS 26.0.

File and line references below refer to the reviewed snapshot. The proposed changes and code snippets are recommendations, not implemented fixes.

---

## 1. Document and session safety

### 1.1 Closing a tab permanently discards unsaved contents

**Priority: High** · [MainWindowController.swift:396–408](swift/Sources/Letters/MainWindowController.swift#L396) · [Models.swift:496–525](swift/Sources/LettersCore/Models.swift#L496)

Closing a tab removes it from the model, destroys its editor and schedules a session save. The same path handles an empty tab, a scratchpad containing several pages of text and a disk-backed document with unsaved changes.

**Reproduced:** After closing a populated scratchpad and flushing the session, its contents were gone. Closing a dirty disk-backed tab discarded the in-memory edits and left the original disk file unchanged. **Close Other Tabs** can discard several drafts in one operation.

Keep the scratchpad experience fast, but make the consequences of closing a tab predictable:

| Action | Recommended behavior |
|---|---|
| Close an empty scratchpad | Close immediately |
| Close an unchanged disk file | Close immediately |
| Close a modified disk file | Native Save / Don't Save / Cancel sheet |
| Close a populated scratchpad | Keep it in a bounded, persisted recently closed history |
| Reopen the last closed tab | `⌘⇧T` |
| Quit the application | Preserve the open session automatically without writing to linked documents |

Use the same close policy for the menu, keyboard shortcut, close button, middle click and Close Other Tabs. For a multi-tab close, handle cancellation and failed saves before removing the affected tabs. Avoid showing a confirmation dialog for every scratchpad; recovery is preferable for quick notes.

### 1.2 Restoring a session can overwrite newer disk contents

**Priority: High** · [SessionStore.swift:220–241](swift/Sources/LettersCore/SessionStore.swift#L220) · [MainWindowController.swift:547–610](swift/Sources/Letters/MainWindowController.swift#L547) · [Models.swift:546–587](swift/Sources/LettersCore/Models.swift#L546)

When restoring a clean disk-backed tab, Letters assumes its saved session contents still match the file. The session text becomes both the editor content and the supposedly current disk snapshot.

**Reproduced:**

1. Open `notes.txt` in Letters and save the session.
2. Quit Letters.
3. Modify `notes.txt` in another application.
4. Reopen Letters and explicitly reopen the same file.
5. Press `⌘S`.

Letters wrote the old session text over the external edit. Explicitly reopening the file didn't help because `openLoadedFile()` selected the existing tab and returned early, ignoring the newly read contents.

**Recommendation:**

- Reload clean disk-backed tabs from disk when restoring the session. If a file is unavailable, retain the recoverable session copy and show its status.
- Preserve dirty session contents. Do not replace an unsaved draft with whatever happens to be on disk at launch.
- Record the disk version associated with the last successful open or save, including enough information to detect changes across launches.
- Check for external changes before overwriting a file. Offer Reload, Save As or Overwrite when a conflict exists.
- Define explicit reopen behavior for both clean and dirty tabs so that it cannot silently discard either version.

`NSDocument` or `NSFilePresenter` may be useful if coordination requirements grow. A wholesale document-based rewrite is not necessary to address this issue.

### 1.3 Session failures are silently ignored

**Priority: High** · [SessionStore.swift:75, 256, 304–316](swift/Sources/LettersCore/SessionStore.swift#L256) · [MainWindowController.swift:642–662](swift/Sources/Letters/MainWindowController.swift#L642) · [AppDelegate.swift:52](swift/Sources/Letters/AppDelegate.swift#L52)

The current save path discards errors:

```swift
let work: () -> Void = { try? SessionStore.save(snapshot, to: url) }
```

If autosave fails, the user receives no indication that their notes aren't being persisted. The final synchronous flush also ignores errors.

The loader treats a missing, unreadable or corrupted session much like a new installation. One malformed array entry can also discard the entire tab array:

```swift
let decodedTabs = (try? c.decodeIfPresent([PersistedTab].self, forKey: .tabs)) ?? []
```

**Reproduced:** A session containing a valid draft followed by a `null` tab loaded as a single empty tab. Flushing that session overwrote the original recoverable draft.

**Recommendation:**

- Distinguish a missing session from a read failure or decoding failure.
- Preserve the original damaged file before writing a replacement. Keep a last-known-good backup.
- Recover valid tabs individually where possible. Do not silently turn malformed document content into an empty, clean document.
- Report persistent save failures and give the user a way to retry or save a copy.
- Handle a failed final save before allowing termination, rather than relying solely on `applicationWillTerminate`.

Keep atomic writes and the serial background queue. They are good decisions, but atomic replacement alone cannot prevent a valid draft from being replaced with an incorrectly decoded empty session. For scratchpads, the session is the primary document store.

### 1.4 File decoding is too permissive

**Priority: High** · [SessionStore.swift:334–355](swift/Sources/LettersCore/SessionStore.swift#L334) · [MainWindowController.swift:533–545](swift/Sources/Letters/MainWindowController.swift#L533)

`DiskFileIO.readText` tries UTF-8, UTF-16, Latin-1 and finally lossy UTF-8 decoding. A successful decode does not necessarily mean the encoding was correct. The open panel also accepts `.data`, which permits practically any file, and files can arrive through drag and drop or Finder.

**Reproduced:** A Latin-1 file containing `café` opened as `捡曩`. Saving it would replace its original bytes with a UTF-8 representation of the wrong text.

The specification defines Letters as a UTF-8 plain-text editor. Prefer a simple, explicit policy:

- Support valid UTF-8.
- Optionally support UTF-16 when a byte-order mark identifies it, with a clear policy for conversion on save.
- Reject obviously binary files and unsupported encodings with an explanatory native error.
- Apply the same validation to every entry point, not just the open panel.

This is a case where less code would make the app more reliable.

### 1.5 File identity needs stronger handling

**Priority: High** · [Models.swift:362–363, 546–587](swift/Sources/LettersCore/Models.swift#L362) · [SessionStore.swift:55](swift/Sources/LettersCore/SessionStore.swift#L55)

Two additional behaviors were verified in the model:

- The Save As path can associate two independent tabs with the same disk path. Neither tab knows that the other may overwrite its work.
- Trimming whitespace from a legitimate file path can redirect a tab to another file. A name ending in a space mapped to its sibling without that space.

Keep display-title sanitization separate from file identity. Preserve exact file URLs, centralize identity comparisons and check whether a Save As destination belongs to another open tab **before writing**. Handle the conflict explicitly rather than updating the model after the overwrite.

---

## 2. Architecture and code organization

The reviewed Swift implementation is approximately 3,900 lines including tests. That's reasonable for a programmatic AppKit app with Auto Layout and native menu construction. File length alone isn't a reason to refactor; the useful distinction is whether a file owns several unrelated behaviors.

| File | Lines |
|---|---:|
| `MainWindowController.swift` | 763 |
| `Models.swift` | 588 |
| `TabBarView.swift` | 424 |
| `SettingsPopoverController.swift` | 400 |
| `AppDelegate.swift` | 369 |
| `SessionStore.swift` | 356 |
| `EditorPane.swift` | 257 |
| `FindBarView.swift` | 143 |
| `Theme.swift` | 108 |
| `StatusBarView.swift` | 65 |
| `main.swift` | 9 |

### 2.1 Narrow the window controller's responsibilities

[MainWindowController.swift](swift/Sources/Letters/MainWindowController.swift) currently owns window creation and restoration, the toolbar, layout, keyboard monitoring, tab and editor lifecycles, Find, file operations, session persistence, settings, statistics and drag and drop.

Keep it responsible for coordinating what the user sees and interacts with. Extract the two behaviors that need independent error handling and tests first:

- **`DocumentController`** — opening, saving, file identity, conflict detection and close confirmation.
- **`SessionAutosaver`** — debouncing, snapshot scheduling, queue ordering, error reporting and final flushing. Keep serialization and storage in `SessionStore`.

Avoid introducing a service, protocol or view model for every control. Keep the two existing targets. The following is a possible structure, not a requirement to move every file at once:

```text
swift/
├── Package.swift
├── build.sh
├── Resources/
├── Sources/
│   ├── Letters/
│   │   ├── App/
│   │   │   ├── main.swift
│   │   │   ├── AppDelegate.swift
│   │   │   └── MainMenu.swift
│   │   ├── Window/
│   │   │   ├── MainWindowController.swift
│   │   │   └── RootCanvasView.swift
│   │   ├── Editor/
│   │   │   ├── EditorPane.swift
│   │   │   └── LettersTextView.swift
│   │   ├── Views/
│   │   │   ├── TabBarView.swift
│   │   │   ├── FindBarView.swift
│   │   │   ├── StatusBarView.swift
│   │   │   └── SettingsPopoverController.swift
│   │   ├── Services/
│   │   │   ├── DocumentController.swift
│   │   │   └── SessionAutosaver.swift
│   │   └── Appearance/
│   │       ├── Theme.swift
│   │       └── FontResolver.swift
│   └── LettersCore/
│       ├── Settings.swift
│       ├── TabRecord.swift
│       ├── TabManager.swift
│       ├── FindEngine.swift
│       ├── TextStats.swift
│       ├── SessionData.swift
│       └── SessionStore.swift
└── Tests/
```

If source files move into subdirectories, update the current `build.sh` source globs at the same time or consolidate the build under SwiftPM first. The existing globs only match top-level Swift files in each target.

### 2.2 Make `LettersCore` independent of AppKit

[Models.swift](swift/Sources/LettersCore/Models.swift) imports Cocoa largely because `FontResolver` uses `NSFont` and `NSFontManager`. Move font resolution to the app target and keep the core module Foundation-only.

| Target | Responsibilities |
|---|---|
| `LettersCore` | Data, state, algorithms and persistence |
| `Letters` | AppKit, fonts, windows, controls and presentation |

Keep the font preferences in the core model; their conversion into installed fonts belongs in the app. Move the AppKit-dependent font tests alongside an appropriate app-facing test target. Consider moving `TextStats.statusBarText()` to the presentation layer as well, since it formats a particular UI rather than computing statistics.

---

## 3. More idiomatic AppKit behavior

### 3.1 Simplify menu routing and validate commands

[AppDelegate.swift:82–144](swift/Sources/Letters/AppDelegate.swift#L82) contains many methods that only forward actions to the window controller. Examples include Save, Find Next and Increase Font Size:

```swift
@objc private func menuSave(_ sender: Any?) {
    mainWindowController?.saveActiveDocument(sender)
}
```

For window-specific actions, use AppKit's responder chain where possible. The existing standard editing commands already do this. A menu item with no explicit target can be handled by the appropriate responder:

```swift
fileMenu.addItem(
    withTitle: "Save",
    action: #selector(MainWindowController.saveActiveDocument(_:)),
    keyEquivalent: "s"
)
```

Keep explicit application-level handling for New Tab and Open when they need to reopen a closed window. Add `NSMenuItemValidation` for commands whose availability depends on application state. A hidden editor window should not remain an implicit target for destructive actions. Check routing when a sheet, search field, rename field or settings popover is active.

### 3.2 Reduce keyboard event interception

[MainWindowController.swift:256–282](swift/Sources/Letters/MainWindowController.swift#L256) installs a local `NSEvent` monitor for Ctrl+Tab, Ctrl+Shift+Tab, Cmd+1 through Cmd+9 and Escape. The tab-cycling shortcuts are also declared in the [View menu](swift/Sources/Letters/AppDelegate.swift#L313).

Intercepting Escape before the focused control receives it creates a conflict. For example, with Find visible and a tab rename in progress, Escape should cancel the rename first. Input methods also use Escape to cancel marked text.

- Prefer native menu key equivalents and responder-chain commands.
- Let focused controls handle `cancelOperation(_:)` before falling back to closing Find.
- Retain a narrow monitor only for shortcuts AppKit cannot deliver reliably through normal routing.
- Test non-US keyboard layouts, marked text, tab renaming and Find before removing the current monitor.

### 3.3 Let macOS manage window placement

[SessionStore.swift:3–34](swift/Sources/LettersCore/SessionStore.swift#L3) and [MainWindowController.swift:221–234, 642–651, 739–761](swift/Sources/Letters/MainWindowController.swift#L221) implement custom frame restoration, screen checks and fullscreen bookkeeping.

For a single-window editor, consider AppKit's built-in frame autosaving:

```swift
window.setFrameAutosaveName("LettersMainWindow")
```

If it meets the desired behavior, remove or simplify `WindowFrameRect`, manual geometry serialization, screen-intersection checks, move-triggered saves and fullscreen frame tracking. Preserve existing users' last sensible frame on migration and test display changes, fullscreen transitions and window reopening.

Currently, moving or resizing the window schedules serialization of **every open document**, even when no text has changed. Window geometry and draft persistence should be independent.

### 3.4 Make the custom tab strip accessible

[TabBarView.swift](swift/Sources/Letters/TabBarView.swift) uses custom `NSView` instances driven primarily by mouse events. The tab strip is worth keeping, but it should expose its meaning to accessibility clients.

- Expose the appropriate group and tab roles, labels and selected state.
- Implement accessibility press actions for selection.
- Give each close button a specific label such as “Close Notes”, including when the visible icon is a dirty dot.
- Support appropriate keyboard focus and verify selection, renaming and closing with VoiceOver and Full Keyboard Access.

### 3.5 Improve contrast slightly

[Theme.swift:31–32](swift/Sources/Letters/Theme.swift#L31) defines muted text and placeholder colors. Approximate contrast ratios calculated from the palette's sRGB values against the editor backgrounds are:

| Element | Light | Dark |
|---|---:|---:|
| Status text | 3.24:1 | 3.78:1 |
| Placeholder | 2.43:1 | 3.37:1 |

Aim closer to 4.5:1 for small text, particularly the 11-point status bar. Retain the warm paper and charcoal palette, but support the system's Increase Contrast preference and use semantic AppKit colors where appropriate. Verify the actual rendered controls in both appearances.

---

## 4. Performance

The current implementation is a good fit for everyday notes. The main scaling problems are repeated work across entire documents or all open editors.

### 4.1 Update only the Find highlights that changed

[EditorPane.swift:126–149](swift/Sources/Letters/EditorPane.swift#L126) · [MainWindowController.swift:487–517](swift/Sources/Letters/MainWindowController.swift#L487)

Every Find Next or Previous operation removes all temporary background highlights, iterates through every search result, reapplies every highlight and selects the new occurrence. When the query and document are unchanged, only two highlights need to change.

An isolated optimized AppKit probe used one million ASCII characters (`ab cd efgh` repeated 100,000 times) and searched for `a`, producing 100,000 matches:

| Operation | Approximate elapsed time |
|---|---:|
| Find all matches | 8 ms |
| Apply all highlights | 77 ms |
| Repaint highlights for the next match | 42 ms |

These are single-run measurements of the matching and highlighting operations, not end-to-end interactive UI timings. They suggest improving the highlighting strategy before replacing the search algorithm.

- On navigation, restore the old active occurrence's normal match color and apply the active color to the new occurrence.
- Rebuild the full highlight set when the query, document or appearance changes as needed.
- Debounce searches in large documents. For exceptionally large match sets, consider highlighting only visible text while keeping an accurate counter.

### 4.2 Avoid full-document statistics work on every keystroke

[Models.swift:110–123](swift/Sources/LettersCore/Models.swift#L110) · [MainWindowController.swift:344–361](swift/Sources/Letters/MainWindowController.swift#L344)

The current threshold of 200,000 UTF-16 units is a sensible initial optimization. Below it, every keystroke triggers a full word and character count. Above it, the work is deferred but still runs on the main thread.

Keep immediate updates for small notes. For larger notes, debounce background computation on an immutable text snapshot, associate results with a tab ID and revision, and reject stale results. Cache statistics per tab so that tab switches and settings changes don't repeatedly count identical text.

Preserve the existing Unicode character-count behavior. Avoid a complicated incremental counting algorithm until profiling demonstrates a need.

### 4.3 Move document I/O off the main thread

[MainWindowController.swift:547–610](swift/Sources/Letters/MainWindowController.swift#L547) · [SessionStore.swift:220–241](swift/Sources/LettersCore/SessionStore.swift#L220)

Opening and explicitly saving files happen synchronously. Restoring dirty tabs also reads disk files during initialization. Larger files, external drives and cloud-backed directories can stall the UI.

Use background work for expensive reads and writes, while keeping panels, alerts and UI updates on the main actor. Track the tab ID and the revision being saved. If the user edits again before an asynchronous write finishes, only the written revision should become the disk snapshot; later changes must remain dirty.

### 4.4 Keep document contents out of tab views

[TabBarView.swift:20](swift/Sources/Letters/TabBarView.swift#L20) stores an entire `TabRecord` per tab view, including `content` and `diskSnapshot`. Swift strings are copy-on-write, so this is not necessarily an immediate deep copy. However, a view retaining an old record can keep an earlier large string alive after an edit.

The tab UI only needs presentation data:

```swift
struct TabPresentation: Equatable {
    let id: UUID
    let title: String
    let filePath: String?
    let isDirty: Bool
}
```

Passing only these fields also makes the view's dependencies explicit.

### 4.5 Don't restyle every editor for unrelated settings changes

[MainWindowController.swift:714–733](swift/Sources/Letters/MainWindowController.swift#L714) · [EditorPane.swift:96–112](swift/Sources/Letters/EditorPane.swift#L96) · [SettingsPopoverController.swift:341–346](swift/Sources/Letters/SettingsPopoverController.swift#L341)

Toggling spellcheck currently reapplies typography and attributes across every instantiated editor's full text storage. Typing a custom font name can trigger repeated font resolution and editor updates on every character.

| Change | Work to perform |
|---|---|
| Spellcheck | Update spellchecking only |
| Font | Update typography when the resolved font actually changes |
| Theme | Update appearance and affected colors |
| Custom font input | Debounce expensive resolution while preserving field editing |
| Inactive editor | Apply pending typography on selection if profiling justifies it |

---

## 5. Code worth trimming

| Current implementation | Suggested simplification |
|---|---|
| Empty `settingsPopoverDidClose()` implementation | Remove the callback and unused popover delegate plumbing |
| Unused `SettingsPopoverController.isShown` wrapper | Remove the wrapper; keep internal `popover.isShown` checks |
| Mutable placeholder property that is never changed | Use the existing constant directly |
| Menu forwarding methods | Use the responder chain for window-specific actions |
| Repeated tab synchronization and session-save calls | Centralize common post-mutation behavior |
| Manual frame persistence | Prefer AppKit frame autosaving if it meets restoration requirements |
| Duplicate Ctrl+Tab handling | Consolidate after verifying keyboard behavior |
| Repeated session normalization | Normalize at clear boundaries rather than at every conversion |
| Font and spellcheck updates bundled together | Update only the setting that changed |
| Full `TabRecord` retained by each tab view | Use lightweight presentation data |
| Font resolution inside the core module | Move into the AppKit target |
| Broad fallback file decoding | Prefer an explicit UTF-8 policy |

Tighten access control in `LettersCore`. Keep externally visible APIs only where callers need them. For example, `resolveInstalledFont` can be an implementation detail if only the resolver calls it. Restrict direct mutation of fields whose values must stay consistent, such as a tab's path, saved snapshot and dirty state.

---

## 6. Swift 6 and concurrency

[Package.swift](swift/Package.swift) declares `// swift-tools-version: 5.9`. The app builds with the installed Swift 6.4.2 compiler, but using that compiler is different from enabling Swift 6 language mode.

Explicit Swift 6 type checking found issues including:

- The mutable static `FontResolver.lastResolved` cache in [Models.swift:227](swift/Sources/LettersCore/Models.swift#L227).
- `FindResult.empty` on a type without `Sendable` conformance in [Models.swift:142](swift/Sources/LettersCore/Models.swift#L142).
- AppKit and undo-manager properties initialized in a nonisolated [EditorPane](swift/Sources/Letters/EditorPane.swift#L215).
- Calls to main-actor-isolated APIs from nonisolated methods, including menu forwarding in [AppDelegate.swift](swift/Sources/Letters/AppDelegate.swift).

These diagnostics do not by themselves prove current runtime races. They show where intended ownership is not expressed clearly enough for the compiler.

Illustrative declarations:

```swift
@MainActor
final class EditorPane: NSObject, NSTextViewDelegate {
    // ...
}

@MainActor
enum FontResolver {
    // ...
}

public struct FindResult: Equatable, Sendable {
    // ...
}
```

Explicitly isolate UI-facing types and their delegate protocols where appropriate. Make immutable value models transferred to background work `Sendable`, and keep mutable AppKit state out of background tasks. Resolve the remaining compiler diagnostics in both targets and the tests before turning on Swift 6 language mode by default.

The project is small, dependency-free and targets macOS 26. This is a good time to make the migration, after the more urgent data-safety changes.

---

## 7. Build system and testing

### 7.1 Make SwiftPM the source of truth

[Package.swift](swift/Package.swift) and [build.sh](swift/build.sh) independently describe how to compile the project. The script invokes `swiftc`, builds the core module, compiles and links the application and compiles the tests separately. `./build.sh all` builds the core module twice.

This works, but compiler flags, target definitions, deployment versions and source discovery can drift apart. Prefer SwiftPM for building and testing:

```bash
cd swift
swift build -c release
swift test
```

The `swift test` command requires the test-target migration below. Keep the shell script for Mac-specific packaging:

```text
Build SwiftPM release product
    ↓
Create Letters.app bundle
    ↓
Copy executable
    ↓
Compile Icon Composer assets
    ↓
Generate Info.plist
    ↓
Strip executable
    ↓
Code sign and verify
```

Preserve the working app icon, document registrations, bundle identifier, minimum system version and warnings policy. Verify the packaged app's size and behavior after switching build paths. A full Xcode project isn't necessary for this app. The current ad-hoc signature is appropriate for local validation; signature verification alone is not a distribution or notarization check.

### 7.2 Replace the custom test harness

[LettersTests.swift](swift/Tests/LettersTests/LettersTests.swift) implements a runner, assertion helpers and pass/fail bookkeeping. All 10 current tests passed under `./build.sh all`, but `swift test` reported:

```text
error: no tests found
```

The package does not declare a test target. Register one, migrate the top-level runner to Swift Testing and preserve the existing assertions. Example:

```swift
import Testing
@testable import LettersCore

@Test
func closingLastTabCreatesEmptyScratchpad() {
    let manager = TabManager()

    manager.closeTab(at: 0)

    #expect(manager.tabs.count == 1)
    #expect(manager.activeTab.content.isEmpty)
    #expect(manager.activeTab.title == "Untitled")
}
```

This removes custom infrastructure and gives native test discovery, filtering, reporting and Xcode integration. Keep AppKit-specific checks separate from Foundation-only model tests when moving the font resolver.

### 7.3 Add regression coverage

- [ ] External file changes between launches.
- [ ] External file changes while editing and before explicit Save.
- [ ] Failed session writes, including the final flush on quit.
- [ ] Recovery from a partially corrupted session without overwriting good drafts.
- [ ] Closing an unsaved tab, canceling the close and reopening a closed scratchpad.
- [ ] Closing multiple unsaved tabs, including cancellation and save failure.
- [ ] Save As to an already-open document.
- [ ] Unsupported encodings and binary file input.
- [ ] Legitimate filenames with trailing whitespace.
- [ ] Session autosave followed immediately by quit.
- [ ] Independent per-tab undo histories and dirty-state restoration after Undo.
- [ ] Find-result updates after editing, switching tabs and navigating matches.

### 7.4 Decide how the prototypes share session data

The [Swift](swift/Sources/LettersCore/SessionStore.swift#L291), [MyGo](mygo/session.go#L31) and [Rune](rune/src/session.rs#L161) implementations use the same macOS session location by default:

```text
~/Library/Application Support/Letters/session.json
```

The cross-prototype decoding support explains some of the complexity in `SessionStore.swift`. It is useful while comparing implementations, but the formats are not fully symmetric. For example, Swift reads Go's `activeTabId` and `filePath` yet writes `active_tab` and `file_path`. Running multiple prototypes can overwrite each other's session state.

If Swift becomes the primary macOS implementation, establish a versioned Swift session format. Treat the other formats as legacy imports, preserve the original during migration and give actively developed prototypes separate storage locations. Keep compatibility tests until migration has been verified.

---

## 8. What to keep

### AppKit rather than a SwiftUI rewrite

Letters depends on precise typography, selection, undo, keyboard navigation, first-responder control and custom toolbar content. Direct AppKit access is a good fit. A rewrite would put working native editor behavior at risk without solving the identified data-safety issues.

### TextKit 1

The custom `NSLayoutManager` has a specific purpose: fitting the caret to the text while preserving the chosen line spacing. Non-contiguous layout is also deliberate. Do not migrate to TextKit 2 solely because it is newer. Require a demonstrated benefit and test large documents, selection, IME composition and caret behavior before changing engines.

### One lazily created editor pane per tab

This preserves undo history, caret position, selection, scroll position and text layout state. The isolated AppKit probe verified that switching tabs reused the original editor, different tabs had different undo managers, and undoing an edit in one tab did not affect the other. Keep this design.

### Custom tab strip

Native macOS window tabs are not an exact match for the single-window scratchpad experience. Keep the custom strip and improve its accessibility and presentation-state boundaries.

### Settings popover

The specification calls for lightweight settings. A separate preferences window would be unnecessarily heavy for the existing theme, font and spellcheck controls. Keep the gear button and `⌘,` entry point.

### Native window and toolbar

`NSToolbar`, `NSTitlebarAccessoryViewController`, native controls, SF Symbols and system glass treatments are appropriate. Avoid adding more visual effects or custom window chrome. Keep the window's logical title, represented URL and edited state synchronized even though the title is visually hidden.

### No third-party dependencies

The current feature set does not require an external package. Keep the small dependency-free application and its working native text system.

---

## 9. Recommended implementation order

### Pass 1 — Reliability

- [ ] Protect unsaved tabs and add recently closed scratchpad recovery.
- [ ] Detect external modifications on restore, reopen and save.
- [ ] Prevent duplicate file associations and preserve exact paths.
- [ ] Improve session recovery, backups and save-error handling.
- [ ] Enforce the document encoding policy.
- [ ] Add regression tests for each reproduced failure.

### Pass 2 — Simplification and native behavior

- [ ] Use native menu routing and command validation.
- [ ] Reduce keyboard interception without breaking shortcuts or IME behavior.
- [ ] Adopt AppKit frame restoration if it meets the window requirements.
- [ ] Remove unused callbacks and redundant state synchronization.
- [ ] Separate font resolution from the core module.
- [ ] Extract document handling and session autosaving from the window controller.

### Pass 3 — Performance

- [ ] Update only changed Find highlights on navigation.
- [ ] Cache statistics and move expensive counting off the main thread.
- [ ] Move document I/O off the main thread with revision-aware completion handling.
- [ ] Avoid unnecessary editor attribute changes.
- [ ] Stop retaining full document records in tab views.
- [ ] Recheck large-document behavior using representative files and interactive profiling.

### Pass 4 — Modernization and polish

- [ ] Adopt Swift 6 concurrency checks and language mode.
- [ ] Consolidate compilation under SwiftPM and keep the bundle packaging script.
- [ ] Register a test target and migrate the custom harness to Swift Testing.
- [ ] Improve accessibility and contrast.
- [ ] Verify keyboard navigation, VoiceOver, IME behavior, window reopening, display changes and fullscreen transitions interactively.

## Final recommendation

Keep the visual design, AppKit architecture, per-tab editor model and small footprint. The first milestone should be a user being able to trust Letters with the only copy of a draft. Closing a tab, restoring a damaged session or saving after an external edit should never silently destroy recoverable work. The remaining cleanup and modernization can proceed incrementally without destabilizing the editor.
