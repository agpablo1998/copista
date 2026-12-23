# Security

## Reporting a problem

Please report security problems privately, not in a public issue:
**Security → Report a vulnerability** on the
[repository page](https://github.com/agpablo1998/trug/security/advisories/new).

Include what you found, how to reproduce it, and which version (`trug --version`). You should
get a first answer within a week. Fixes go into the next release and are credited to you unless
you prefer otherwise.

Only the latest release is supported.

## What Trug can access

Knowing this helps judge a report:

- **Screen Recording permission.** Needed to capture the screen. Captures start only from the
  user's shortcut or menu click; there is deliberately no way to start one from the command line
  or from another process.
- **The clipboard.** Written to after a capture.
- **Files.** It writes screenshots to the folder you configure, and its settings and status to
  `~/.config/trug`. It reads image files you pass to `trug ocr`.
- **Keyboard shortcut settings.** The installer turns off the built-in macOS screenshot
  shortcuts that use the same keys as Trug's, and can turn them back on. It changes nothing else
  in System Settings.
- **No network.** The app contains no networking code. Recognition is on-device.

The running app listens for three local notifications from the same user: reload the config,
refresh the status file, and read a given image file to the clipboard. None of them can start a
screen capture.

## Downloaded builds

Release builds are signed ad-hoc and are not notarised by Apple, so macOS warns on first launch.
Each release lists a SHA-256 checksum for its zip and carries a build attestation: `gh attestation
verify Trug.zip --repo agpablo1998/trug` proves it was built by this repository's release
workflow from the tagged source. If you would rather not run a binary you
cannot verify, build from source: it is one command and has no dependencies.
