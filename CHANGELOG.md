# Changelog

All notable changes to Trug are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.3.0] - 2026-12-23

### Changed

- **New default shortcuts, on the keys people already use for screenshots:** ⇧⌘2 region to
  clipboard and file, ⇧⌘3 whole screen to clipboard and file, ⇧⌘4 region to clipboard, ⇧⌘5
  region to text. Whole screen to the clipboard only has no shortcut of its own (macOS does it
  on ⌃⇧⌘3) and stays in the menu. Existing installs keep the shortcuts in their config file.
- Installing now turns off the built-in macOS screenshot shortcuts that use the same keys, so
  that the key presses reach Trug. `TRUG_KEEP_MACOS_SHORTCUTS=1` skips this.

### Added

- `trug macos-shortcuts status|off|on`: see, turn off and restore the built-in shortcuts that
  clash with Trug's. Uninstalling restores them.
- `trug status` reports any remaining overlap as `macosShortcutClashes`.

## [0.2.0] - 2026-12-23

### Changed

- **Renamed from Copista to Trug.** Another product already uses the name Copista. A trug is the
  shallow basket a gardener carries to gather what they pick.
  - The app is now `Trug.app`, the command is `trug`, and settings live in `~/.config/trug`.
  - Installing 0.2.0 removes a 0.1.0 Copista install and carries its settings over. macOS treats
    Trug as a new app, so Screen Recording has to be allowed once more: run `trug setup`.
  - Release downloads are now `Trug.zip` and `Trug.zip.sha256`.
- The app installs to `/Applications` when it is writable, and only one copy is kept on the Mac.

### Added

- `trug setup`: opens the Screen Recording settings, waits for the switch, restarts the app.
- `scripts/install-release.sh`: installs the released app without building it, after checking
  its checksum and build attestation.

### Fixed

- A table's header row is no longer left outside the table.
- A reading that covers much less text than the others no longer gets a vote, which makes
  results repeatable.

## 0.1.0 - 2026-12-19

First public release, under the name Copista. Its download was withdrawn after the rename.

### Added

- Menu-bar app with global shortcuts: region or whole screen to the clipboard, optionally also
  saved as a file.
- Text capture: a selected region's text goes to the clipboard as Markdown.
  - Tables become Markdown tables, with or without grid lines, including wrapped cells.
  - Bold and italic are detected from stroke width and slant.
  - Key symbols, arrows and marks (⌘ ⇧ ⌥ ⌃ ⏎ ↩ ⌫ ⌦ ⎋ ⇪ ← ↑ ↓ ✓ ✗ ★ ☆ ≠ ±) are read by shape.
  - Three readings at different scales are voted word by word.
- Command line: `ocr`, `status`, `reload`, `login-item`.
- Shortcuts and save folder configurable in `~/.config/trug/config.json`.
- "Start at login" and "Save last text capture as a bad example" in the menu.
- Accuracy suite that scores recognition against rendered pages with known content.

[Unreleased]: https://github.com/agpablo1998/trug/compare/v0.3.0...HEAD
[0.3.0]: https://github.com/agpablo1998/trug/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/agpablo1998/trug/releases/tag/v0.2.0
