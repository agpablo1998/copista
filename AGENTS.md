# AGENTS.md

Instructions for AI agents. Two audiences: an agent **installing** Copista for someone, and an
agent **working on** this codebase. Humans: the [README](README.md) is the friendlier read.

Copista is a macOS menu-bar app. It copies screenshots to the clipboard and turns on-screen text
and tables into Markdown, on-device. It also works as a command-line tool: `copista ocr <image>`
prints an image's text as Markdown.

## Installing Copista for a user

Everything here is non-interactive and safe to repeat, except the one step marked HUMAN.

### 1. Check the machine

```bash
sw_vers -productVersion        # must be 26.0 or higher
xcrun --find swift             # must print a path; if not: xcode-select --install (opens a dialog the user must accept)
```

Stop and tell the user if either check fails. Do not try to work around an old macOS version.

### 2. Build and install from source

```bash
git clone --depth 1 https://github.com/agpablo1998/copista.git
cd copista
make install
```

- Takes about a minute. No dependencies beyond Apple's Command Line Tools, and no network
  access after the clone.
- Installs `/Applications/Copista.app` (or `~/Applications/Copista.app` when `/Applications` is
  not writable; `COPISTA_INSTALL_DIR` overrides), starts it, and adds a login item at
  `~/Library/LaunchAgents/io.github.agpablo1998.copista.plist`. The last lines of output give
  the installed path.
- Running it again replaces the installed copy, and removes a copy in the other Applications
  folder so that only one exists. It never touches `~/.config/copista`.
- Prefer this over downloading the release zip: a locally built app is not quarantined, so
  there is no Gatekeeper prompt for the user to get through.

### 3. Verify

```bash
make status        # from the clone; or call the binary directly:
/Applications/Copista.app/Contents/MacOS/copista status
```

Prints JSON and sets the exit code:

| Exit code | Meaning | What to do |
| --------- | ------- | ---------- |
| 0 | Running and allowed to capture the screen | Done |
| 1 | Not running | `open -a Copista`, wait two seconds, check again |
| 2 | Running, Screen Recording not allowed yet | Step 4 |

```json
{
  "cliVersion": "0.1.0",
  "configPath": "/Users/<user>/.config/copista/config.json",
  "hotkeysRegistered": { "ocr": "cmd+shift+1", "regionToClipboard": "cmd+shift+2" },
  "hotkeysUnavailable": [],
  "needsHuman": [],
  "pid": 12345,
  "running": true,
  "screenRecordingAllowed": true,
  "startsAtLogin": true,
  "version": "0.1.0"
}
```

`needsHuman` lists, in plain words, anything only the person at the Mac can do. When it is
empty and the exit code is 0, the install is complete. `hotkeysUnavailable` lists actions whose
shortcut could not be registered, usually because the spelling in the config is wrong.

### 4. HUMAN: Screen Recording permission

macOS shows a prompt when Copista first starts. Only the person at the Mac may answer it.
Tell them, in these words or your own:

> Open System Settings → Privacy & Security → Screen & System Audio Recording, turn on
> Copista, and choose Quit & Reopen.

Do not click the prompt, script System Settings, or edit the permissions database on their
behalf. After they confirm, run the status check again; it should exit 0.

### 5. Tell the user the shortcuts

| Shortcut | Action | Config key |
| -------- | ------ | ---------- |
| ⇧⌘1 | Region → text as Markdown | `ocr` |
| ⇧⌘2 | Region → clipboard | `regionToClipboard` |
| ⌥⇧⌘2 | Region → clipboard and file | `regionToClipboardAndFile` |
| ⌥⇧⌘1 | Whole screen → clipboard | `screenToClipboard` |
| ⌥⇧⌘3 | Whole screen → clipboard and file | `screenToClipboardAndFile` |

### Changing shortcuts

Edit `~/.config/copista/config.json` (created on first launch), then apply it:

```bash
/Applications/Copista.app/Contents/MacOS/copista reload
/Applications/Copista.app/Contents/MacOS/copista status   # confirm hotkeysUnavailable is empty
```

- Value format: modifiers `cmd`, `shift`, `alt`, `ctrl` joined with `+`, then one key: a letter,
  a digit, `f1`…`f19`, `space`, `return`, `tab` or `escape`. Example: `"cmd+shift+5"`.
- `""` removes the shortcut. `saveFolder` sets where saved screenshots go (`""` = macOS default).
- ⇧⌘3, ⇧⌘4 and ⇧⌘5 belong to macOS. Copista can only use them after the user turns the
  built-in ones off in System Settings → Keyboard → Keyboard Shortcuts → Screenshots. That is a
  system setting: ask the user before changing it, and prefer that they do it themselves.

### Using it as a tool

```bash
/Applications/Copista.app/Contents/MacOS/copista ocr /path/to/image.png
```

Markdown on stdout, exit 0. Errors on stderr, exit 1. No permission is needed for this; it reads
a file. PNG, JPEG, TIFF and HEIC work. Typical time: 0.3 to 0.5 seconds.

### Updating and removing

```bash
cd copista && git pull && make install   # update; the user must allow Screen Recording again (new build)
make uninstall                           # remove app and login item, keep settings
scripts/uninstall.sh --purge             # also remove ~/.config/copista
```

### Troubleshooting

| Symptom | Cause and fix |
| ------- | ------------- |
| `make install` fails with "Swift is not installed" | Run `xcode-select --install`; the user accepts the dialog |
| Build error mentioning `RecognizeDocumentsRequest` | The macOS SDK is older than 26; update the Command Line Tools |
| Status exit 2 after the user allowed it | The app must restart: `launchctl kickstart -k gui/$(id -u)/io.github.agpablo1998.copista` |
| Copista is missing from the Screen Recording list | Make sure only one `Copista.app` exists on the Mac (`mdfind "kMDItemCFBundleIdentifier == 'io.github.agpablo1998.copista'"`), remove extras, run `make install` again. If it was ever installed at the same path under a different identifier, macOS remembers the old identity for that path until restart: restart the Mac or install to another folder with `COPISTA_INSTALL_DIR` |
| A shortcut does nothing | Another app or macOS owns that key combination; pick another and `reload` |
| Text capture gives a wrong result | Menu → "Save last text capture as a bad example", then attach the two files from `~/.config/copista/reports/` to an issue |

## Working on this codebase

### Layout

```
Sources/copista/main.swift       Command-line entry: ocr, status, reload, login-item, or run the app
Sources/copista/Agent.swift      Menu-bar app: shortcuts, screen capture, clipboard, config
Sources/copista/OCR.swift        Recognition: Vision passes and voting, tables, bold/italic, Markdown
Sources/copista/Symbols.swift    Shape-based reader for symbols Vision cannot read
Sources/copista/LoginItem.swift  Start at login (a LaunchAgent)
Sources/copista/Version.swift    Version and bundle identifier (single source of truth)
Tests/CopistaTests/              Unit tests (Swift Testing)
Tests/accuracy/validate.py       Accuracy suite against rendered pages with known content
scripts/                         build-app.sh, install.sh, uninstall.sh, create-signing-cert.sh
docs/                            How it works, accuracy method
```

### Commands

```bash
make build      # compile
make test       # unit tests, about 10 seconds
make app        # dist/Copista.app
make accuracy   # full accuracy suite, about 5 minutes, needs Google Chrome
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
- Swift 5 language mode, four-space indent, lines up to about 130 characters. Comments explain
  why, not what.
- Do not change the bundle identifier. macOS ties permissions to it, and caches an app's
  identity by file path, so a changed identifier at the same path silently loses Screen
  Recording until the Mac restarts.
- Version lives in `Sources/copista/Version.swift`. Add an entry to `CHANGELOG.md` with every
  user-visible change.
- Commit messages: imperative mood, a short subject, a body that says why.
