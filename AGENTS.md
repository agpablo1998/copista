# AGENTS.md

Instructions for AI agents. Two audiences: an agent **installing** Trug for someone, and an
agent **working on** this codebase. Humans: the [README](README.md) is the friendlier read.

Trug is a macOS menu-bar app. It copies screenshots to the clipboard and turns on-screen text
and tables into Markdown, on-device. It also works as a command-line tool: `trug ocr <image>`
prints an image's text as Markdown.

## Installing Trug for a user

You can do all of it except one switch. Every command below is non-interactive and safe to
repeat. The person's whole part is: turn on one switch in a window you open for them.

### 1. Check the machine

```bash
sw_vers -productVersion    # must be 26.0 or higher; if not, stop and tell the user
uname -m                   # arm64 = Apple silicon
xcrun --find swift         # prints a path if Apple's Command Line Tools are installed
```

### 2. Install

**If `xcrun --find swift` printed a path, build from source** (about a minute, no dependencies):

```bash
git clone --depth 1 https://github.com/agpablo1998/trug.git
cd trug
make install
```

**If it did not, install the released app** (Apple silicon only; nothing to build, and no need
to install developer tools, which would need the user's password):

```bash
curl -fsSLO https://raw.githubusercontent.com/agpablo1998/trug/main/scripts/install-release.sh
bash install-release.sh
```

That script downloads the latest release, checks its SHA-256, checks the build attestation when
the GitHub CLI is available, and refuses to install on any mismatch. Read it before running it
if your rules ask for that; it is short. Because it downloads with `curl`, the app is not
quarantined and there is no Gatekeeper prompt.

Either way:

- The app goes to `/Applications/Trug.app` (or `~/Applications/Trug.app` when
  `/Applications` is not writable; `TRUG_INSTALL_DIR` overrides). The output ends with the
  installed path.
- It is started, and set to start at login
  (`~/Library/LaunchAgents/io.github.agpablo1998.trug.plist`).
- Running it again replaces the installed copy, and removes a copy in the other Applications
  folder so that only one exists. `~/.config/trug` is never touched.

### 3. Finish: the Screen Recording switch

```bash
/Applications/Trug.app/Contents/MacOS/trug setup
```

`setup` opens System Settings at Privacy & Security → Screen & System Audio Recording, waits up
to five minutes (`trug setup 600` for ten), restarts the app once the switch is on, and prints
the final state as JSON. Exit code 0 means ready.

While it waits, tell the user exactly this:

> A System Settings window just opened. Turn on the switch next to **Trug**. That is all.

macOS reserves this switch for the person at the Mac. Do not click it for them, script System
Settings, or edit the permissions database. If `setup` times out (exit code 2), run it again
when the user is available.

### 4. Verify, at any time

```bash
/Applications/Trug.app/Contents/MacOS/trug status
```

| Exit code | Meaning | What to do |
| --------- | ------- | ---------- |
| 0 | Running and allowed to capture the screen | Done |
| 1 | Not running | `open -a Trug`, wait two seconds, check again |
| 2 | Running, Screen Recording not allowed yet | Run `trug setup` |

```json
{
  "cliVersion": "0.3.0",
  "configPath": "/Users/<user>/.config/trug/config.json",
  "hotkeysRegistered": { "ocr": "cmd+shift+5", "regionToClipboard": "cmd+shift+4" },
  "hotkeysUnavailable": [],
  "macosShortcutClashes": [],
  "needsHuman": [],
  "pid": 12345,
  "running": true,
  "screenRecordingAllowed": true,
  "startsAtLogin": true,
  "version": "0.3.0"
}
```

`needsHuman` lists, in plain words, anything only the person at the Mac can do. When it is
empty and the exit code is 0, the install is complete. `hotkeysUnavailable` lists actions whose
shortcut could not be registered, usually because the spelling in the config is wrong.

### 5. Tell the user the shortcuts

| Shortcut | Action | Config key |
| -------- | ------ | ---------- |
| ⇧⌘2 | Region → clipboard and file | `regionToClipboardAndFile` |
| ⇧⌘3 | Whole screen → clipboard and file | `screenToClipboardAndFile` |
| ⇧⌘4 | Region → clipboard | `regionToClipboard` |
| ⇧⌘5 | Region → text as Markdown | `ocr` |
| none (menu only) | Whole screen → clipboard | `screenToClipboard` |

Also tell them this, because it changes how their Mac behaved before:

> Trug now handles ⇧⌘3, ⇧⌘4 and ⇧⌘5. To make that work, the installer turned off the three
> built-in macOS screenshot shortcuts on those keys. Undo it any time with
> `trug macos-shortcuts on`.

The installer prints exactly which built-in shortcuts it turned off. If the user would rather
keep macOS's own shortcuts, install with `TRUG_KEEP_MACOS_SHORTCUTS=1` and set other keys in
the config (see below). `trug status` lists any remaining overlap as `macosShortcutClashes`.

### Changing shortcuts

Edit `~/.config/trug/config.json` (created on first launch), then apply it:

```bash
/Applications/Trug.app/Contents/MacOS/trug reload
/Applications/Trug.app/Contents/MacOS/trug status   # confirm hotkeysUnavailable is empty
```

- Value format: modifiers `cmd`, `shift`, `alt`, `ctrl` joined with `+`, then one key: a letter,
  a digit, `f1`…`f19`, `space`, `return`, `tab` or `escape`. Example: `"cmd+shift+5"`.
- `""` removes the shortcut. `saveFolder` sets where saved screenshots go (`""` = macOS default).
- If a new shortcut uses a key that macOS also uses for screenshots, the key press never
  reaches Trug until the built-in one is off. `trug macos-shortcuts status` shows the overlap
  and `trug macos-shortcuts off` turns off only the clashing ones. That changes a system
  setting: tell the user what it will turn off first.

### Using it as a tool

```bash
/Applications/Trug.app/Contents/MacOS/trug ocr /path/to/image.png
```

Markdown on stdout, exit 0. Errors on stderr, exit 1. No permission is needed for this; it reads
a file. PNG, JPEG, TIFF and HEIC work. Typical time: 0.3 to 0.5 seconds.

### Updating and removing

```bash
cd trug && git pull && make install   # source install
bash install-release.sh                  # release install
/Applications/Trug.app/Contents/MacOS/trug setup   # after either: the new build needs the switch again

make uninstall                           # remove app and login item, keep settings
scripts/uninstall.sh --purge             # also remove ~/.config/trug
```

A new build is a new program to macOS, so the Screen Recording switch has to be turned on again
after every update. `setup` handles it the same way.

### Troubleshooting

| Symptom | Cause and fix |
| ------- | ------------- |
| `make install` fails with "Swift is not installed" | Use `install-release.sh` instead, or have the user run `xcode-select --install` |
| Build error mentioning `RecognizeDocumentsRequest` | The macOS SDK is older than 26; update the Command Line Tools, or use `install-release.sh` |
| Trug is missing from the Screen Recording list | There must be exactly one `Trug.app` on the Mac: `mdfind "kMDItemCFBundleIdentifier == 'io.github.agpablo1998.trug'"`. Remove extras and install again. If it still does not appear, restart the Mac: macOS caches an app's identity by file path |
| Status stays at exit 2 after the user turned the switch on | `trug setup` again; it restarts the app, which is what makes it notice |
| A shortcut does nothing, or macOS's own screenshot appears instead | `trug status`: if `macosShortcutClashes` is not empty, run `trug macos-shortcuts off`. Otherwise another app owns the key: pick another and `reload` |
| Text capture gives a wrong result | Menu → "Save last text capture as a bad example", then attach the two files from `~/.config/trug/reports/` to an issue |

## Working on this codebase

### Layout

```
Sources/trug/main.swift       Command-line entry: ocr, status, setup, reload, login-item, or run the app
Sources/trug/Agent.swift      Menu-bar app: shortcuts, screen capture, clipboard, config
Sources/trug/OCR.swift        Recognition: Vision passes and voting, tables, bold/italic, Markdown
Sources/trug/Symbols.swift    Shape-based reader for symbols Vision cannot read
Sources/trug/LoginItem.swift  Start at login (a LaunchAgent)
Sources/trug/SystemShortcuts.swift  Turning macOS's clashing screenshot shortcuts off and back on
Sources/trug/Version.swift    Version and bundle identifier (single source of truth)
Tests/TrugTests/              Unit tests (Swift Testing)
Tests/accuracy/validate.py       Accuracy suite against rendered pages with known content
scripts/                         build-app.sh, install.sh, install-release.sh, uninstall.sh, create-signing-cert.sh
docs/                            How it works, accuracy method
```

### Commands

```bash
make build      # compile
make test       # unit tests, about 10 seconds
make app        # dist/Trug.app
make accuracy   # full accuracy suite, about 8 minutes, needs Google Chrome
```

### Rules

- **No network code and no third-party dependencies.** The privacy claim in the README depends
  on it. Apple frameworks only.
- **Recognition changes must not lower accuracy.** Run `make accuracy` before and after and
  include both summaries in the pull request. The suite has sets the engine was tuned on and
  sets it was not; if you tune against a holdout set, say so, and add a fresh one.
- **Never raise a score by loosening the check.** Fix the engine or record the limit in the
  README.
- Screen captures are only ever started by the user's own shortcut or menu click. Do not add a
  way to trigger one from the command line or from another process.
- Do not change the bundle identifier. macOS ties permissions to it, and caches an app's
  identity by file path, so a changed identifier at the same path silently loses Screen
  Recording until the Mac restarts.
- `make app` leaves a second `Trug.app` in `dist/`. Do not leave it there next to an
  installed copy; `make install` moves it into place for that reason.
- Swift 5 language mode, four-space indent, lines up to about 130 characters. Comments explain
  why, not what.
- Version lives in `Sources/trug/Version.swift`. Add an entry to `CHANGELOG.md` with every
  user-visible change.
- Commit messages: imperative mood, a short subject, a body that says why.
