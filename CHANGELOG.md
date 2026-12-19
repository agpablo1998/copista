# Changelog

All notable changes to Copista are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-19

First public release.

### Added

- Menu-bar app with global shortcuts: region or whole screen to the clipboard, optionally also
  saved as a file.
- Text capture: a selected region's text goes to the clipboard as Markdown.
  - Tables become Markdown tables, with or without grid lines, including wrapped cells.
  - Bold and italic are detected from stroke width and slant.
  - Key symbols, arrows and marks (⌘ ⇧ ⌥ ⌃ ⏎ ↩ ⌫ ⌦ ⎋ ⇪ ← ↑ ↓ ✓ ✗ ★ ☆ ≠ ±) are read by shape.
  - Three readings at different scales are voted word by word.
- Command line: `copista ocr`, `status`, `setup`, `reload`, `login-item`.
- Two installers: `make install` (from source) and `scripts/install-release.sh` (released app).
- Shortcuts and save folder configurable in `~/.config/copista/config.json`.
- "Start at login" and "Save last text capture as a bad example" in the menu.
- Accuracy suite that scores recognition against rendered pages with known content.

[Unreleased]: https://github.com/agpablo1998/copista/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/agpablo1998/copista/releases/tag/v0.1.0
