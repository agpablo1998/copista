<p align="center">
  <img src="assets/trug-logo.png" alt="Trug" width="520">
</p>

<p align="center">
  <a href="https://github.com/agpablo1998/trug/actions/workflows/ci.yml"><img src="https://github.com/agpablo1998/trug/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/agpablo1998/trug/releases/latest"><img src="https://img.shields.io/github/v/release/agpablo1998/trug" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-blue" alt="macOS 26 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/licence-MIT-green" alt="MIT licence"></a>
</p>

Trug is a small macOS menu-bar app with two jobs:

1. **Screenshots go straight to the clipboard**, ready to paste, instead of piling up as files.
2. **Text on screen becomes Markdown.** Select a region and its text is on the clipboard. Tables
   come out as Markdown tables, bold and italic are kept, and key symbols such as ⌘ ⇧ ⌥ are read.

Everything runs on your Mac with Apple's Vision framework. Trug makes no network connections.

```
| Shortcut | What it does                               |
| -------- | ------------------------------------------ |
| ⇧⌘4      | Select a region, **copy** to the clipboard |
| ⇧⌘5      | Select a region, copy its text             |
```

That block is what you get on the clipboard after selecting a table like it on screen.

**Installing with an AI agent?** Tell it: *"Install Trug from
https://github.com/agpablo1998/trug following its AGENTS.md."* The agent does everything;
you turn on one switch in a window it opens for you.

## Requirements

- macOS 26 or later.
- Apple silicon for the ready-made app. Intel Macs can build from source.

## Install

### Build from source (recommended)

Needs Apple's Command Line Tools (`xcode-select --install`). No other dependencies.

```bash
git clone https://github.com/agpablo1998/trug.git
cd trug
make install
```

This builds the app, puts it in `/Applications` (or `~/Applications` if that is not writable),
starts it and sets it to start at login. Set `TRUG_INSTALL_DIR` to install somewhere else.
An app you build yourself is not held back by Gatekeeper.

### Download the app

1. Download [`Trug.zip`](https://github.com/agpablo1998/trug/releases/latest/download/Trug.zip) from the [latest release](https://github.com/agpablo1998/trug/releases/latest) and unzip it.
2. Move `Trug.app` to your Applications folder and open it from there.
3. macOS will say it cannot verify the developer, because the app is not notarised by Apple
   (that needs a paid developer account). Open **System Settings → Privacy & Security**, scroll
   to the message about Trug and choose **Open Anyway**.
4. Choose **Start at login** from the camera icon in the menu bar if you want it always on.

Each release lists a SHA-256 checksum so you can confirm the download.

From a terminal, `scripts/install-release.sh` does all of this in one go, checks the download,
and avoids the Gatekeeper step:

```bash
curl -fsSLO https://raw.githubusercontent.com/agpablo1998/trug/main/scripts/install-release.sh
bash install-release.sh
```

### First launch: Screen Recording

Trug captures the screen, so macOS asks for permission once:
**System Settings → Privacy & Security → Screen & System Audio Recording → turn on Trug**,
then choose **Quit & Reopen**. Nothing else is needed; shortcuts work without Accessibility access.

## Shortcuts

| Shortcut | What it does |
| -------- | ------------ |
| ⇧⌘2      | Select a region, the image goes to the clipboard and is saved as a file |
| ⇧⌘3      | The whole screen (the one under the pointer) goes to the clipboard and is saved as a file |
| ⇧⌘4      | Select a region, the image goes to the clipboard |
| ⇧⌘5      | Select a region, its text goes to the clipboard as Markdown |

While selecting a region, press Space to pick a whole window instead.

Copying the whole screen without saving a file is in Trug's menu, and macOS already does it
on ⌃⇧⌘3.

**These replace macOS's own screenshot shortcuts.** ⇧⌘3, ⇧⌘4 and ⇧⌘5 belong to macOS, which
would swallow the key presses, so installing Trug turns off three built-in shortcuts: save the
screen as a file, save a selected area as a file, and the screenshot and recording toolbar.
The toolbar is still there: open the Screenshot app from Spotlight.

- Undo at any time with `trug macos-shortcuts on`, or in **System Settings → Keyboard →
  Keyboard Shortcuts → Screenshots**. Uninstalling Trug turns them back on.
- To leave macOS untouched, install with `TRUG_KEEP_MACOS_SHORTCUTS=1 make install` and choose
  other keys in the config.

To change them, choose **Edit shortcuts…** from the menu-bar icon, edit
`~/.config/trug/config.json`, then choose **Reload shortcuts** (or run `trug reload`):

```json
{
  "hotkeys": {
    "regionToClipboardAndFile": "cmd+shift+2",
    "screenToClipboardAndFile": "cmd+shift+3",
    "regionToClipboard": "cmd+shift+4",
    "ocr": "cmd+shift+5",
    "screenToClipboard": ""
  },
  "saveFolder": ""
}
```

- Format: any of `cmd`, `shift`, `alt`, `ctrl` plus one key (a letter, a digit, `f1`…`f19`,
  `space`, `return`, `tab`, `escape`).
- An empty string removes a shortcut; the action stays in the menu.
- `saveFolder` is where saved screenshots go. Empty means macOS's own screenshot folder.
- After changing a shortcut to a key macOS also uses for screenshots, run
  `trug macos-shortcuts off` so the key press reaches Trug.

## Command line

The app's executable doubles as a command-line tool:

```bash
trug ocr picture.png      # print an image's text as Markdown
trug status               # the running app's state as JSON
trug setup                # open the Screen Recording settings and wait until Trug is allowed
trug reload               # re-read the config file
trug login-item on|off    # start at login, or not
trug macos-shortcuts status|off|on   # the built-in macOS screenshot shortcuts on the same keys
```

It lives at `/Applications/Trug.app/Contents/MacOS/trug`. `trug --help` lists everything.

## What text capture reads

- **Languages:** the 30 that Apple Vision reads, including English, Spanish, French, German,
  Portuguese, Italian, Russian, Ukrainian, Chinese, Japanese, Korean, Arabic, Thai and
  Vietnamese. Not Hebrew, Hindi or Greek.
- **Tables:** with or without grid lines, on light or dark backgrounds, including cells that
  wrap onto several lines.
- **Emphasis:** bold and italic, measured from stroke width and slant.
- **Symbols:** ⌘ ⇧ ⌥ ⌃ ⏎ ↩ ⌫ ⌦ ⎋ ⇪ ← ↑ ↓ ✓ ✗ ★ ☆ ≠ ±, which Vision cannot read on its own.

A capture takes about a third of a second on an Apple silicon Mac.

### Accuracy

Measured on pages rendered with known content, so the score is against ground truth. "Unseen"
sets were written after the engine was built; the first run on them is the honest estimate.

| What | Result |
| ---- | ------ |
| Table cells exactly right, unseen tables with grid lines | 537 of 538 |
| Table cells exactly right, unseen tables without grid lines and with symbols (first run) | 222 of 234 |
| Same set after fixes | 229 of 234 |
| Prose characters right, unseen text | 100% of 1,240 |
| Bold, unseen fonts | 99.8% precision, 96.5% recall |
| Italic, unseen fonts | 100% precision, 97.3% recall |
| Symbols found in unseen material (first run) | 125 of 139, 6 invented |
| Same set after fixes | 136 of 139, none invented |
| Symbols invented on 125 pages that contain none | 0 |

These are rendered web pages, not photographs or every app's real rendering, so treat them as an
upper bound. [docs/accuracy.md](docs/accuracy.md) explains the method and how to rerun it.

### Known limits

- ⌃ is only read as the Control key when it touches another key symbol; alone it stays a caret.
- On non-Retina screens a small ✗ comes out as X, ± as +, and small serif italics can be missed.
- ⇥ comes out as →. Symbols drawn inside a keycap box are not read.
- Superscripts lose their position (km² becomes km2).
- In code, a full stop between two letters can be dropped (`i.price` becomes `i price`).
- A table with no grid lines needs one column of short entries to be recognised as a table.
- On non-Retina screens, a table without grid lines whose cells wrap onto several lines can come
  out split in two.

If a capture comes out wrong, choose **Save last text capture as a bad example** from the menu.
It writes the image and the result to `~/.config/trug/reports/`, which is what a bug report
needs. Check the image for anything private before sharing it.

## Privacy

- Recognition is on-device. The app has no networking code.
- Screenshots go to the clipboard, and to a file only with the shortcuts that say so.
- The last text capture is held in memory so it can be saved as a bad example; it is written
  to disk only when you choose that menu item.

## How it works

[docs/how-it-works.md](docs/how-it-works.md) describes the pipeline: three-scale voting over
Apple Vision, the shape-based symbol reader, the layout-based table fallback, and the pixel
measurements behind bold and italic.

## Updating and uninstalling

```bash
git pull && make install     # update a source install
make uninstall               # remove the app and its login item, keep settings
scripts/uninstall.sh --purge # also remove settings
```

A locally built app is signed ad-hoc, so macOS asks for Screen Recording again after each
rebuild. If you rebuild often, `scripts/create-signing-cert.sh` sets up a local certificate that
keeps the permission; the script explains the trade-off.

## Contributing

Bug reports with a bad example are the most useful contribution. See
[CONTRIBUTING.md](CONTRIBUTING.md) for the build, the tests and the accuracy check that every
change to recognition has to pass. Security reports: see [SECURITY.md](SECURITY.md).

## Licence

[MIT](LICENSE). The wordmark is set in Chalkboard SE, a typeface that ships with macOS.
