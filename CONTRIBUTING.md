# Contributing to Trug

Thanks for helping. The most useful contributions, in order:

1. **A capture that came out wrong**, with the image. Choose "Save last text capture as a bad
   example" from the menu and attach the two files from `~/.config/trug/reports/` to a bug
   report. Look at the image first and crop or redact anything private.
2. Fixes to recognition, with the accuracy numbers before and after.
3. Everything else: features, documentation, tests.

## Setting up

You need macOS 26 and Apple's Command Line Tools (`xcode-select --install`). Xcode works too.

```bash
git clone https://github.com/agpablo1998/trug.git
cd trug
make build     # compile
make test      # unit tests
make app       # dist/Trug.app
make install   # install your build and start it
```

`make help` lists every task. The layout of the code is in [AGENTS.md](AGENTS.md).

## Changing recognition

Recognition is easy to improve on one example and quietly worsen on ten others, so every change
to `OCR.swift` or `Symbols.swift` is checked against ground truth:

```bash
make accuracy
```

This renders pages with known content in headless Google Chrome, reads them with your build, and
prints a score per set. It takes about five minutes. Run it on `main` and on your branch and
put both summaries in the pull request.

- A change must not lower any score. If it has to, say which and why.
- The `holdout` sets exist to catch overfitting. If you adjust the engine after looking at
  holdout failures, say so, and add a new unseen set so there is still an honest number.
- Do not make a test pass by loosening the check. Fix the engine, or document the limit in the
  README.

[docs/accuracy.md](docs/accuracy.md) describes the sets.

## Ground rules

- No network code and no third-party dependencies. Trug's privacy claim depends on that.
- Screen captures start only from the user's own shortcut or menu click.
- Keep the app small and quick: a text capture should stay under half a second on Apple silicon.
- Swift 5 language mode, four-space indent. Comments say why, not what.

## Pull requests

- One change per pull request. Branch from `main`.
- Add a line to `CHANGELOG.md` under "Unreleased" for anything a user would notice.
- CI must pass: it builds the app and runs the unit tests on macOS 26.
- By contributing you agree that your work is released under the [MIT licence](LICENSE).

## Releasing (maintainers)

1. Set the version in `Sources/trug/Version.swift` and move "Unreleased" to a dated section
   in `CHANGELOG.md`.
2. Commit, then tag: `git tag v0.2.0 && git push origin main v0.2.0`.
3. The release workflow builds the app, zips it, and publishes a GitHub release with a checksum.

Two workflows look after releases without anyone watching:

- **Release watchdog.** GitHub is short of Mac runners. A job that none picks up in about
  fifteen minutes is cancelled ("The job was not acquired by Runner of type hosted") and the run
  is reported as failed, although nothing was built. The watchdog re-runs those. It starts right
  after a check, release or download test ends without success, and twice an hour as a backstop.
  A run where something really failed is left for a person and shows as a failed watchdog run.
- **Verify release** runs after each release and once a week. It installs the published
  download with `scripts/install-release.sh` and checks that it is the latest version, that its
  signature and attestation verify, and that it can read text.
