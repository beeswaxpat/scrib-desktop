# Changelog

All notable changes to Scrib Desktop are documented here.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/).

## [1.12.0] - 2026-12-03 - Faster tabs and quit, Explorer file opening and Store packaging

Closing notes, switching tabs and quitting now feel immediate. Double-clicking
`.scrb`, `.txt` or `.rtf` files opens them directly in Scrib (reusing the open
window if one is already running), fresh installs save outside OneDrive backup
folders by default and Microsoft Store MSIX packaging is now configured. The
`.scrb` file format is unchanged.

### Added

- **Explorer double-click and command-line file opening.** Launching Scrib with
  one or more `.scrb`, `.txt`, `.rtf` or `.md` file paths opens them directly in
  tabs (after session restore finishes so the clicked file keeps focus).
- **Single-instance Win32 handoff.** Opening a file while Scrib is already
  running brings the existing window to the front and opens the file in a new
  tab (or focuses its existing tab, prompting to unlock if locked) instead of
  showing an "already running" error.
- **Microsoft Store MSIX packaging.** Added `msix` packaging configuration for
  `BeeswaxPat.ScribDesktop` with built-in `.scrb` file association and no
  `internetClient` capability.

### Changed

- **Instant tab switching and closing.** Replaced the outer tab `onDoubleTap`
  gesture recognizer with a direct tap tracker keyed by tab identity, removing
  the 300 ms gesture-arena delay on every tab click and `X` close button click.
  Double-clicking a tab still renames it inline. Also skipped tab-bar scroll
  animations when all tabs already fit.
- **Instant window hide on quit.** After any unsaved-changes check, Scrib hides
  the window immediately while session save and `WM_CLOSE` teardown complete in
  the background.
- **OneDrive-safe default save folder on fresh installs.** New installs default
  to `%USERPROFILE%\Scrib` instead of `%USERPROFILE%\Desktop\Scrib` so OneDrive
  Folder Backup never redirects or syncs notes. Existing installs keep their
  saved folder untouched.

### Fixed

- Updated the stale `scrib.cfd` contact link in `SECURITY.md` to `scrib.blog`.

## [1.11.0] - 2026-10-18 - Printing and a table fix

Printing arrives (`Ctrl+P`), and a bug that could replace a table cell's text
with the whole note is fixed. That bug affected 1.10.2 and earlier, so
updating is recommended. Scrib is now built with Flutter 3.47.7. The `.scrb`
file format is unchanged.

### Added

- **Printing.** File > Print (`Ctrl+P`, also in the command palette) prints
  the active note through the standard Windows print dialog, so it works with
  any printer installed in Windows, including Microsoft Print to PDF and
  Universal Print. Choose the printer, pages and copies there. Rich text
  prints with its fonts, colors, lists, links and images. Plain text prints in
  the tab's font and size. Scrib prints with the RichEdit engine built into
  Windows (the one WordPad prints with), and the note never goes to a file on
  the way.

  Limitations:
  - Tables and SVG images do not print yet. Scrib says so before it prints.
  - Printing an encrypted note asks first. The printout is not encrypted.
    Windows keeps a copy in its print queue on disk until the printer is done,
    and cloud printers such as Universal Print upload it.
  - A locked tab cannot be printed. Unlock it first.

### Changed

- **Built with Flutter 3.47.7** (was 3.38.6). The rich-text editor package,
  `flutter_quill`, moves from 11.5.0 to 11.6.0, because 11.5.0 does not build
  on Flutter 3.44 or later. `url_launcher`, which opens note links, moves to
  6.3.3.
- **Open, Save As, Insert Image and the default save folder use Flutter's
  `file_selector` dialogs** (was `file_picker` 8). They are the same Windows
  dialogs, and they now stay in front of the Scrib window until you close
  them, as in other Windows apps. Save As only gets the chosen path back, so
  Scrib still writes the note itself after all of its checks. `file_picker` 12 and later write the
  file from inside the Save dialog, which could replace a file before Scrib
  refused the save, so Scrib does not move to them.

### Fixed

- **A table cell could take the whole note's text.** After typing in a table
  cell, clicking the empty area of the note and pressing Ctrl+End replaced the
  cell's text with the entire note as plain text, and saving kept it. This
  affected 1.10.2 and earlier. Clicking the note now takes the cursor out of
  the cell first, so the two never share the keyboard.
- **The first click on a new table now goes into the cell.** It used to leave
  the cursor in the note, so the first letters typed landed below the table.
- **Tab pressed in a table cell no longer inserts a tab into the note.**

## [1.10.2] - 2026-10-17 - Images in .rtf files

A feature release. A rich-text note saved as `.rtf` now keeps its images, so
it can stay readable in Word and WordPad without losing its pictures. The
`.scrb` file format is unchanged.

### Added

- **Images in `.rtf` files.** A rich-text note saved as `.rtf` now keeps its
  images, so a note with pictures no longer has to be encrypted to keep them.
  They use the standard RTF picture format that Word, WordPad and LibreOffice
  read, and Scrib reads them back at the size you set. Suggested by [@BadrPost](https://github.com/BadrPost) in
  [#25](https://github.com/beeswaxpat/scrib-desktop/issues/25).

  Limitations:
  - PNG and JPEG images are stored as they are. GIF, WebP and BMP images are
    converted to PNG, so an animated GIF keeps only its first frame.
  - Tables and SVG images still cannot be stored in RTF. Scrib asks before a
    save would remove them, and auto-save leaves such a note unsaved until you
    choose. Use `.scrb` to keep them.
  - RTF stores images as text, so an `.rtf` with pictures is about twice the
    size of the images in it.
  - Scrib keeps an `.rtf` small enough to reopen (64 MB, which is roughly
    30 MB of pictures). If a note has more, Scrib asks before leaving the last
    pictures out of the file.
  - When opening an `.rtf` from another program, only PNG and JPEG pictures
    come in. Older picture formats some programs use (WMF, EMF) are skipped,
    and the text around them still opens. So are pictures over 4 MB or
    10,000 pixels on a side, and anything past 500 pictures in one file.
  - Image alignment (left, center, right) and picture cropping set in Word are
    not kept.

## [1.10.1] - 2026-10-17 - Quit crash, rich text Save As and lost settings

A bug-fix release. Closing Scrib no longer crashes. Rich text saves under any
file name. Settings lost in the 1.10.0 upgrade come back. The `.scrb` file
format is unchanged. Updating is recommended.

### Fixed

- **Settings were lost when upgrading to 1.10.0.** 1.10.0 changed the app's
  Windows company and product names, which moved its settings folder from
  `%APPDATA%\com.beeswaxpat\scrib_desktop` to
  `%APPDATA%\Beeswax Pat\Scrib Desktop`. Upgraders started over with no
  recent files, no restored session and default preferences. Your notes were
  never affected. Scrib now copies the old settings forward once. Coming
  straight from 1.9.0 or earlier, everything comes back. If you already used
  1.10.0, only preferences you have not changed since are filled in (theme,
  font, line numbers, auto-lock, session restore and recent files); your open
  session and auto-save setting stay as they are. The old folder is left in
  place; delete it yourself if you want those file paths gone.
- **Scrib crashed when it closed.** Quitting ended in an access
  violation inside `flutter_windows.dll` (exit code 0xC000041D), with or
  without unsaved work. The quit flow called `windowManager.destroy()`, which
  stops the message loop while the window still has focus, so the Flutter view
  was torn down under live focus messages. Quit now closes the window the
  normal way and the process exits cleanly. Reported by [@BadrPost](https://github.com/BadrPost) in
  [#25](https://github.com/beeswaxpat/scrib-desktop/issues/25).
- **Rich text was not saved when the file name had no extension.** The Windows
  Save dialog adds no extension of its own, so typing a name like "Meeting
  notes" returned a bare path. Rich text cannot go into a plain file, so the
  save was refused with "Could not save file" and the note stayed unsaved.
  Save As now picks the extension from the note's format: rich text gets
  `.rtf`, plain text gets `.txt` and encrypted notes get `.scrb`. A rich note
  saved as `.txt` is written as `.rtf`. A plain note keeps any other extension
  you type, such as `.md`. Scrib tells you the final name and asks before
  replacing a different file. Reported by [@BadrPost](https://github.com/BadrPost) in
  [#25](https://github.com/beeswaxpat/scrib-desktop/issues/25).
- **Naming an untitled rich-text tab saved nothing.** Renaming the tab wrote
  to a `.txt`, which rich text is refused from, so nothing happened. It now
  writes a `.rtf`. A note with images or tables (which RTF cannot hold) is left
  unsaved with a message pointing to Save As. It also refuses a name that is
  already open in another tab.
- **Save As could write the wrong note.** The Save dialog does not block the
  Scrib window, so switching tabs while it was open saved the other tab's text
  under the new name. Save As now stops and says so.
- **The "Scrib is already running" window could crash on Close.** It used the
  same quit call as above and now closes the same way.

## [1.10.0] - 2026-07-25 - Save-completion integrity and security hardening

A correctness and security release following a full multi-agent code review and
an adversarial security review. No new features. **The `.scrb` file format and
settings schema are unchanged**; existing files open untouched.

Two of these fixes address silent data loss during ordinary editing. Updating
is recommended.

### Fixed

**Save integrity**
- **Text typed while a save was in progress was silently discarded.** A save
  recorded the tab as clean against its live content rather than the bytes
  actually written, so anything typed during the write (an encrypted save is
  well over 100ms, and auto-save repeats every 30 seconds) was marked saved
  without ever reaching disk. The dirty marker cleared and the quit prompt saw
  nothing pending. Saves now record what was written, and a tab edited
  mid-write stays dirty and is persisted by the next save.
- **Encrypting or converting a file could destroy an unrelated file.** The
  extension swaps behind `Ctrl+E` and the mode toggle chose a destination and
  replaced whatever was there with no prompt and no backup, then deleted the
  source. These saves now ask before replacing an existing file, and decline
  rather than overwrite if the prompt cannot be shown.
- Files changed on disk by another program are no longer overwritten without
  warning. Background saves refuse and leave the tab dirty; a manual save asks
  first. Previously a note left open across an external edit or a file sync was
  replaced by the next auto-save.
- Save As refuses a file another tab already has open, which previously left
  both tabs overwriting each other.
- Naming an untitled tab asks before replacing an existing file.
- A tab that locks while a save is in flight is no longer left permanently
  unsaveable.

**Security**
- **Encrypting an existing file left the original recoverable.** The plaintext
  was deleted but not erased, so it remained readable in free space. It is now
  overwritten before removal, along with any stray backup left by an
  interrupted save. Recovery is still possible on SSDs, snapshotted volumes and
  synced folders: see the threat model in README.md.
- A note marked encrypted over a plaintext file can no longer be locked. Doing
  so previously showed a lock screen over a file that was not encrypted and
  could never be unlocked.
- Changing a password no longer applies the new password when the re-encrypt
  fails. Previously the interface reported failure while the next save quietly
  re-encrypted the file with a password the user had been told was not applied.
- Locking a tab now clears its undo history, the decoded images held in memory,
  and the clipboard when it holds text copied from that note.
- `Ctrl+click` shows a link's real destination before opening it, and blocked
  links now say so instead of doing nothing.
- The password strength meter accounts for common passwords, keyboard runs and
  repeated characters. Some passwords it previously rated Strong now rate
  lower.
- Reads are capped at 64 MB, and hostile `.rtf`, table and image payloads are
  bounded so a crafted note cannot hang or exhaust memory.

**Rich text**
- Colored and highlighted text no longer has a stray space inserted on every
  save to RTF, and the colors are now exported rather than dropped.
- Table cell edits are no longer lost when a tab closes mid-edit, and copying a
  table no longer causes edits to land in the wrong copy.
- RTF import keeps the first paragraph of files without a font table, and keeps
  numbering on text that legitimately begins with a number and a tab.

**Search**
- Whole-word search no longer skips matches that follow a rejected candidate,
  and now recognizes accented and non-Latin words. Replace All previously
  corrupted them.
- Replace no longer throws after a Replace All that ended on a trailing match.

**Other**
- Non-UTF-8 text files (`.log`, `.csv`, `.ini` from older Windows tools) open
  instead of being refused.
- Clearing recent files and turning off session restore now remove the stored
  note paths from disk rather than leaving them recoverable in the settings
  database.
- A second copy of Scrib explains that one is already running instead of
  exiting invisibly, and the quit sequence can no longer leave a window that
  cannot be closed.

### Changed
- `flutter_quill` is pinned to exactly 11.5.0. It was documented as pinned, but
  the constraint allowed any 11.x release.
- Release builds publish provenance attestations, verifiable with
  `gh attestation verify <zip> --repo beeswaxpat/scrib-desktop`. The published
  checksum detects transfer corruption; it is not evidence of authenticity, and
  the previous wording overstated it. Builds remain unsigned.
- All GitHub Actions are pinned to commit SHAs, and release write access is
  scoped to the publishing job.
- README.md and SECURITY.md document the threat model accurately, including
  hostile note files, the unsigned download, and Windows paging.

### Tests
- 518 to 613 tests.

## [1.9.0] - 2026-07-16 - Save integrity, exact find and replace, and RTF fidelity

A correctness release across every layer: the save paths, rich-text find and
replace, RTF import/export, the calculator, and the UI. **The `.scrb` file
format and settings schema are unchanged**; existing files open untouched.

### Fixed

**Save integrity**
- **Critical: background saves could write decrypted plaintext over an
  encrypted `.scrb`.** After toggling decryption with `Ctrl+E`, the auto-save,
  close-tab save, and quit save paths wrote the decrypted content back to the
  `.scrb` path, destroying the encrypted file and leaving the note unencrypted
  on disk. Every save path now refuses encryption/extension mismatches and
  routes format changes through the manual save's explicit extension swap.
  See SECURITY.md for guidance if you used `Ctrl+E` in an earlier version.
- Saving a rich-text note into a `.txt` no longer writes raw JSON into the
  file; the save converts to `.rtf` with a notice. Plain `.txt` files that an
  older build wrote with the rich-text envelope open as rich text again.
- Re-opening an already open encrypted note (Recent Files, Open, drag-drop)
  no longer wipes its unsaved edits by reloading from disk.
- Saving rich text to RTF asks before dropping images and tables (RTF cannot
  carry them); auto-save defers such writes to a manual save instead of
  silently discarding embeds.
- Crash recovery now repairs interrupted saves for files outside the default
  save folder, not just inside it.
- A crafted `.scrb` header can no longer stall the app with a huge PBKDF2
  work factor: the per-file iteration count is capped at 2,000,000 on read.
- Opening the same file through different path capitalizations no longer
  produces two tabs that silently overwrite each other's saves.
- Save As of an encrypted note shows the Encrypting overlay during the save.
- A failed save during tab locking keeps the tab unlocked with its edits
  intact, instead of wiping unsaved work.
- One more save mutator now refuses locked tabs, and Save As reports failure
  instead of claiming success when the write was refused.

**Editor and UI**
- The editor is bound to the tab's identity, not its position: closing the
  active tab could previously leave the editor attached to the closed tab's
  content and route typing into the wrong note.
- App shortcuts now win over the rich-text engine's built-ins: `Ctrl+Shift+S`
  performed strikethrough instead of Save As, and `Ctrl+K` opened the
  engine's unrestricted link dialog instead of Scrib's allowlisted one.
- Rich-text **Find and Replace target exact document positions**: notes with
  images or tables are no longer corrupted by Replace or Replace All landing
  at shifted offsets.
- Replace verifies the match under the cursor before replacing; on a
  mismatch it jumps to the next match instead of overwriting other text.
- Tables inside lists or blockquotes keep saving cell edits.
- An unknown embed type renders a placeholder chip instead of failing to
  render the note.
- The status bar shows the file's actual extension (`.md`, `.json`, ...)
  instead of only the editing mode.
- The encryption indicator is readable on the light theme, and the note-color
  ring is visible on the light theme.
- Escape cancels a tab rename in progress.
- The command palette hides plain-text-only text-size actions in rich tabs.
- Text-size dialog controller lifecycle corrected.

**RTF**
- Formatting is group-scoped on import, so styles no longer bleed past the
  group that set them.
- WordPad and Word generator metadata no longer imports as note text.
- Numbered lists export with their numbers; lists, checklists, headers, and
  block quotes survive a save and reopen round-trip.
- Subscript and superscript survive import.
- The full font table is parsed, including multi-word font names.

**Calculator**
- Results in scientific notation chain with `=`, and the parser accepts
  e-notation input.
- Deeply nested expressions show a clear error instead of risking a crash.
- Pinned behaviors: `(-8)^0.5` reports undefined, `0^0 = 1`, and overflow
  reports the result as too large.

### Added
- **Tab jumps**: `Ctrl+1` through `Ctrl+8` go to that tab, `Ctrl+9` to the
  last tab.
- **Reopen closed tab** (`Ctrl+Shift+T`).
- **Go to line** (`Ctrl+G`, plain text) plus a live `Ln, Col` readout in the
  status bar.
- **Find bar options**: Match case and Whole word toggles, `F3` /
  `Shift+F3` for next/previous while the find bar has focus, `Shift+Enter`
  for previous match, selected text pre-fills the query, and Enter keeps
  focus in the bar.
- **Hyperlinks survive RTF round-trips** as HYPERLINK fields; link targets
  are restricted to http, https, and mailto on import, the same allowlist the
  editor enforces.
- **Tag-triggered release workflow**: pushing a `v*` tag builds the Windows
  release, packages it as a zip with a SHA-256 checksum file, and publishes a
  GitHub Release with generated notes. The checksum is computed by the same
  workflow job that builds and uploads the zip, so it detects a corrupted or
  truncated download, not a compromised release: an attacker who could replace
  the zip could publish a matching checksum with it. The binary is not
  code-signed either. Build from source if you need stronger assurance.
- ARCHITECTURE.md: module map, load-bearing invariants, and save-path routing
  for contributors.
- Dependabot updates for GitHub Actions and pub (with `flutter_quill` kept
  pinned), a pull request template with an invariants checklist, and issue
  template contact links.

### Improved
- Search All Tabs is debounced and cached, follows tabs that move or close
  while results are open, works from the keyboard, and finds text inside
  tables. Cross-tab search and the per-tab counts now share one extraction
  path.
- The rich-text editor re-serializes the document only on actual document
  changes, not on every cursor move.
- Table cell text counts toward word counts and is searchable.
- Cursor movement no longer re-scans the document for the status bar.
- Images decode at display size with a bounded cache, instead of at full
  resolution on every rebuild.
- The active tab scrolls into view on switch, and the tab strip has a
  scrollbar.
- RTF parsing is faster, and hostile RTF input is bounded.
- The link gates reject raw whitespace and control characters anywhere in a
  URL, closing scheme-smuggling attempts; both gates are covered by a
  hostile-variant test battery (case tricks, embedded tabs and newlines,
  homoglyph schemes, `file:`/`data:` and friends).

### Notes
- Auto-save and auto-lock timers, atomic-write failure paths, session-restore
  corruption handling, and the embed codecs all gained regression tests.
- Test suite grown from 332 to 518.

## [1.8.0] - 2026-07-11 - A formatting toolbar you can actually reach, checklists, and links

A rich-text usability release, triggered by a real bug report: the bullet
list button existed but was invisible. **The `.scrb` file format and settings
schema are unchanged**; existing files open untouched.

### Fixed
- **The formatting toolbar no longer clips buttons off-screen.** It was a
  fixed-height row about 850 px wide, so at the default 900 px window (or
  anything narrower) everything from the list buttons rightward was silently
  cut off. The toolbar now wraps onto additional rows, so every control is
  visible and clickable at any window width. Covered by a regression test
  that renders the toolbar at 700 px and asserts nothing overflows.
- **List buttons now switch between list types.** Clicking Bullets while on
  a numbered list previously removed the list; it now converts it, matching
  Word and Google Docs.
- **RTF export of checklist lines** no longer produces unbalanced groups
  (a latent bug that mattered once checklists arrived).

### Added
- **Checklist** (`Ctrl+Shift+9`): to-do lines with clickable checkboxes.
  Pressing Enter continues the checklist; Enter on an empty item ends it.
  Stored in the note, so in a `.scrb` it is encrypted like everything else.
  RTF export writes `[ ]` / `[x]` markers.
- **Links** (`Ctrl+K`): insert, edit, or remove a hyperlink. The cursor only
  needs to be inside a link to edit the whole link. `Ctrl+Click` opens it in
  the browser. Only `http`, `https`, and `mailto` are accepted: a note can
  never carry a `javascript:`, `file:`, or other active-scheme link, and the
  same allowlist is enforced again at launch time.
- **Subscript and superscript** buttons, mutually exclusive, exported to RTF
  as `\sub` / `\super`.
- **Standard list shortcuts**: `Ctrl+Shift+8` bullets, `Ctrl+Shift+7`
  numbered, `Ctrl+Shift+9` checklist (the Word / Google Docs bindings).
- Insert menu and command palette entries for Link and the list types.
- Clear Formatting now also clears sub/superscript and links.

### Notes
- Links, checklists and sub/superscript are rich-text features; `.rtf` export
  keeps sub/superscript and renders checklists as text markers, while link
  targets are dropped (the display text is kept).
- Test suite grown from 311 to 332.

## [1.7.0] - 2026-07-03 - Locked tabs, auto-lock, session restore, and a command palette

A security and workflow pass built around one idea: an encrypted note should
be able to go back to being encrypted without closing your workspace. **The
`.scrb` file format and settings schema are unchanged**; existing files open
untouched.

### Added
- **Lock a tab (`Ctrl+L`).** Locking an encrypted tab saves any unsaved
  changes, then wipes the decrypted content and the password from the tab's
  state. The tab stays open and shows a lock screen; re-entering the password
  unlocks it in place. Security menu also has **Lock All Encrypted Tabs**.
- **Auto-lock.** Optionally lock every encrypted tab after 1, 5, or 15
  minutes without a keystroke or click (Security menu, off by default).
- **Session restore.** Scrib now reopens the tabs you had open when you quit,
  including the active tab and per-tab colors. Encrypted files come back
  **locked**: launch never prompts for a password and never decrypts anything
  you did not ask for. The stored session records file paths only, never
  content or passwords. Toggle it in the View menu ("Reopen Tabs on Launch");
  turning it off also deletes the stored session record. (Deleting the record
  removes the key from the settings database. Hive appends rather than
  rewrites, so the superseded entries stay in the file until a compaction.)
- **Command palette (`Ctrl+Shift+P`).** Fuzzy-search every command in the app:
  file operations, search, insert, view, theme, security, and tab navigation.
  Arrow keys plus Enter run a command without touching the mouse.
- **Change Password** (Security menu). Re-encrypts the file with a new
  password in one step (and persists any unsaved edits while doing so).

### Security
- A locked tab can never be written to disk: every save path (manual save,
  Save As, auto-save, save-all-on-quit) refuses locked tabs, so the encrypted
  file on disk cannot be clobbered by an empty in-memory document.
- Locking disposes the rich-text editor's in-memory document object, and the
  lock screen replaces the editor widget entirely while locked.
- Auto-lock saves before wiping, so it never discards unsaved work; a dirty
  encrypted tab whose password is no longer in memory is left untouched
  rather than losing changes.

### Notes
- Only encrypted notes that exist on disk can lock (a never-saved encrypted
  tab has nowhere to persist its content first).
- Session restore skips files that were moved or deleted since the last quit.

## [1.6.0] - 2026-06-28 - Movable images, tables, and a built-in calculator

A rich-text editing pass. **The `.scrb` file format and settings schema are
unchanged**: tables and image sizing are stored inside the note's own content,
so existing files open untouched and a note without these features is
byte-identical to before.

### Added
- **Images now sit inline with text.** An image behaves like a large character
  on the line, so you can type to its left or right, press Enter to put text
  above or below it, and use the alignment buttons (left, center, right) to place
  it. This replaces the old fixed full-width block, which could not have text
  beside it.
- **Resize and remove images on hover.** Hovering an image shows controls to make
  it smaller or larger, or remove it. The chosen size is stored on the image and
  survives save and reopen.
- **Insert tables.** A table button (Insert menu and rich-text toolbar) opens a
  grid picker: drag across it to choose the size, up to 8 columns by 10 rows.
  Cells are edited in place, the first row is styled as a header, and a hover
  toolbar adds or removes rows and columns or deletes the table. A table is
  stored inside the note, so in a `.scrb` it is AES-256 encrypted with the text.
- **Built-in calculator.** Insert menu and rich-text toolbar. It evaluates as you
  type (operator precedence, parentheses, powers, modulo, decimals), keeps a
  short history, and an Insert result button drops the answer at the cursor in
  either plain-text or rich-text notes.

### Security
- The calculator uses a small built-in expression parser, not `eval` or a
  third-party math package, so a note can never run code through it.

### Notes
- Tables and inline image sizing exist in rich-text mode only. Saving to `.rtf`
  is still text-only (it drops images and tables); `.scrb` preserves everything.

## [1.5.0] - 2026-06-27 - Image embeds

Rich-text notes can now hold images. The `.scrb` format and settings schema are
unchanged; an image is stored inside the note's own content, so a note without
images is byte-identical to before.

### Added
- **Insert images into rich-text notes**, from the Insert menu or the rich-text
  toolbar. A wide range of formats is accepted: PNG, JPEG, GIF (animated), WebP,
  BMP and SVG (vector) render directly, while TIFF, TGA, ICO, PSD, PNM, EXR and
  other formats are decoded and normalized to PNG on insert. Anything that
  cannot be decoded is rejected with a clear message.
- **Images stay encrypted.** An embedded image is stored as base64 inside the
  note's Delta, so in a `.scrb` it is encrypted together with the text and
  nothing is written unencrypted to disk.
- **Downscale on insert.** Images larger than 2000 px on the longest side are
  downscaled (and re-encoded) to keep notes responsive; an image that is still
  too large after downscaling is rejected rather than embedded.

### Notes
- Image embeds exist in rich-text mode only. Saving an image note as `.rtf`
  drops the images (RTF export here is text-only); `.scrb` is the format that
  preserves them.
- Typing in a note that holds very large images can lag, because the whole
  document is re-serialized as you edit. The downscale-on-insert guard keeps
  typical inserts small enough that this is not noticeable.

### Dependencies
- Added `flutter_svg` (renders SVG embeds) and `image` (decodes and downscales
  images on insert).

## [1.4.0] - 2026-06-27 - Faster note closing, tab management, and a plaintext-leak fix

A responsiveness and usability pass with one security fix. **The `.scrb` file
format and settings schema are unchanged**, so existing encrypted files and
settings carry over untouched.

### Performance
- **Closing a note is now instant.** Pressing a tab's X (or switching tabs) no
  longer freezes the window while the newly active note lays out. The tab now
  closes and repaints right away, and a large note's content fills in on the
  next frame instead of blocking the close. Measured on a 258 KB rich-text note,
  the close dropped from roughly 590 ms of frozen UI to about 38 ms.
- The formatting toolbar reads the active editor through a listenable instead of
  a post-frame rebuild, removing a duplicate layout frame on every rich-text
  activation.
- Note: very large rich-text notes still take time to lay out (flutter_quill
  renders the whole document), but that now happens after the tab has visibly
  closed rather than before it.

### Added
- **Right-click tab menu**: Close, Close Others, Close to the Right, Close All,
  and Rename. Bulk closes are applied in a single update; any tab with unsaved
  changes still prompts before it is closed.
- **Tab hover feedback and full-path tooltips.** Tabs highlight on hover, the
  close button brightens, and hovering a tab shows its full file path.
- **Line Numbers toggle** in the View menu (the gutter existed but had no way to
  turn it on).
- **Keyboard Shortcuts reference** dialog, opened from Help or `F1`.
- **Password strength meter** and a no-recovery reminder in the set-password
  dialog, alongside the existing Caps Lock warning.

### Security
- **Encrypting a file now removes the plaintext original.** Toggling encryption
  on a `.txt` / `.rtf` previously wrote the new `.scrb` but left the original
  unencrypted file on disk. The original is now deleted once the encrypted copy
  is confirmed written (with a warning if it cannot be removed). Decrypting
  likewise removes the now-stale `.scrb`. Covered by regression tests. Removing
  a file cannot guarantee its bytes are unrecoverable from free space, a
  backup, a snapshot, or a synced folder; see SECURITY.md.

### Fixed
- Edit-menu Undo / Redo / Select All and `Ctrl+Y` now always target the live
  editor after a tab switch.
- Corrected a `file_service.dart` doc comment that claimed the v3 default was
  600,000 PBKDF2 iterations; the actual default is 100,000 (rationale lives in
  `constants.dart`).

### Internal / quality
- New `EditorProvider.closeTabs` batch-close method backs the tab context menu.
- Test suite grown to 220+ with coverage for batch tab close and the
  encrypt / decrypt plaintext-removal behavior.

### Known limitations
- The `wordWrap` setting is not yet wired into the editor; turning wrap off needs
  a non-wrapping editor view and is tracked for a follow-up.

## [1.3.0] — 2026-06-20 — Data-integrity & format hardening

A correctness / safety pass focused on data loss, an encryption-downgrade bug,
RTF fidelity, and a self-describing encrypted-file format. **Every existing
`.scrb` file still decrypts** — v2 files are read by a preserved v2 code path.
Files saved by 1.3.0 use the new v3 format and require 1.3.0 or later to open.

### Security / data integrity
- **Encryption-downgrade fix.** Reopening an already-open encrypted tab no
  longer leaves it flagged as plaintext, which previously could cause the next
  save to write the decrypted contents to disk **unencrypted**. Now covered by
  a regression test.
- **Crash-recovery no longer touches your files.** Recovery previously deleted
  *any* `*.tmp` and rewrote *any* `*.bak` in the save folder. Staging/backup
  files now use Scrib-specific suffixes (`.scrib-tmp` / `.scrib-bak`), and a
  backup is kept (not discarded) when the primary looks truncated.
- **`.scrb` v3 format with self-describing, authenticated KDF parameters.** The
  PBKDF2 iteration count and KDF id are now stored in the header and covered by
  the HMAC, so the work factor can be raised in a future release without
  breaking any existing file and a tampered parameter is rejected before key
  derivation is trusted. (The default count is unchanged for now; raising it is
  a one-line change once per-session key caching lands.)
- **Per-destination write serialization.** Overlapping saves to the same file
  (rapid Ctrl+S, auto-save racing a manual save) can no longer interleave.

### Fixed
- **Auto-save no longer corrupts `.rtf` files.** Rich-text `.rtf` tabs are now
  auto-saved as real RTF instead of having the internal `scrib_rich` JSON
  envelope written into them.
- **RTF non-ASCII round-trip.** `\uN` escapes are now emitted as signed 16-bit
  values (so CJK and astral characters such as emoji are no longer corrupted),
  surrogate pairs are handled, `\uN` is decoded on import, `\ul0` is honored as
  "underline off", and `\'XX` bytes are mapped through the Windows-1252 table.
- **Malformed Delta no longer throws** during RTF export — it falls back to
  escaped plain text.

### UX
- **Save & Quit.** Closing the window with unsaved changes now offers to save
  everything first; it refuses to quit if any tab still needs a filename or
  password rather than silently discarding work.
- **Dirty untitled tabs prompt before closing** instead of being dropped
  silently.
- Drag-and-drop now filters unsupported files and folders with a clear message.

### Internal / quality
- Password dialogs are now `StatefulWidget`s that own and dispose their
  controllers and focus nodes (no per-keystroke `FocusNode` leak).
- `MoveFileExW` pointers are freed with the matching allocator.
- Font-size limits and the custom-size dialog are unified on the shared
  constants; the duplicate toolbar dialog was removed.
- **Test suite grown from 65 to 200+** covering the v2/v3 crypto matrix,
  atomic-write recovery (including false-positive guards), RTF fidelity, the
  save/save-as decision tree, settings, and widget behavior.
- Added `SECURITY.md` with a private vulnerability-disclosure policy.

## [1.2.0] — 2026-04-17 — Hardening pass

This release is a correctness / safety / maintainability pass. **The `.scrb`
file format and Hive settings schema are unchanged** — existing encrypted
files decrypt identically, and all your settings (window position, recent
files, fonts, theme) survive the upgrade.

### Added
- **Windows-atomic file saves** via `MoveFileExW(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)`.
  Saves can no longer leave orphaned `.tmp` files or fail silently over existing files.
- **Crash recovery**: any `.bak` / `.tmp` files from an interrupted save are
  cleaned up or restored automatically on next launch.
- **Mode-toggle revert**: switching Plain ↔ Rich shows a SnackBar with a
  **Revert** action that restores the previous content in one click (within
  the current session, until the tab is saved).
- **Extension-change notification**: toggling encryption now surfaces a
  SnackBar whenever it causes a rename (`.scrb` ↔ `.txt`/`.rtf`) instead of
  silently moving files.
- **Overwrite confirmation** when renaming a tab onto an existing file.
- **Accessibility**: `Semantics` widgets on all icon-only buttons (toolbar,
  search, tab close, formatting, new-tab) for Windows Narrator.
- **65 unit tests** covering AES round-trip, HMAC tamper detection,
  atomic-write crash recovery, RTF conversion, tab management, mode revert,
  and settings persistence.
- **GitHub Actions CI** (`.github/workflows/flutter.yml`) runs analyze +
  test + Windows release build on every push and PR.
- **Threat-model section** in the README covering what Scrib does and does
  not defend against.

### Changed
- **Find & Replace preserves undo history** — Replace / Replace All now use
  `TextEditingValue` instead of overwriting `controller.text`, so Ctrl+Z
  undoes each replacement individually.
- **Theme memoization**: `ScribTheme.darkTheme` / `lightTheme` are cached by
  accent index, removing per-keystroke `ThemeData` allocations.
- **Colors** centralized into a `ScribColors` theme extension (removes ~8
  hex literals duplicated across widgets).
- `main_screen.dart` slimmed from 1,256 → 574 lines — dialogs moved to
  `lib/dialogs/`, save/save-as decision tree moved to
  `lib/services/file_operations.dart`.
- `RtfService` is now stateless with static methods (no need to instantiate
  per save).
- Exception messages in SnackBars no longer expose internal library
  exception details.

### Fixed
- **`setState` after `await`** is now `mounted`-guarded everywhere, preventing
  crashes when the window closes during an encrypt/decrypt operation.
- **Tab-index staleness** after async rename / close: every such operation
  re-looks-up the tab by identity instead of by the (possibly-shifted) index
  it captured at the start.
- Auto-save failures are now logged in debug builds (still silent in release
  — behavior unchanged for users).

### Removed
- `encrypt` package (used `pointycastle` directly — byte format identical).
- Unused `hive_generator` and `build_runner` dev dependencies.

### Security
- Version byte sourced from `scrbVersionV2` constant rather than a magic
  number, reducing the risk of a future version bump forgetting to update
  the HMAC-auth construction.

## [1.1.0] — 2026-02-16

Initial open-source release.
