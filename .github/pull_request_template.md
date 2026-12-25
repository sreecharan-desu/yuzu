## What does this change?

## How was it tested?

- [ ] `scripts/build.sh` succeeds on macOS
- [ ] `scripts/make-dmg.sh` succeeds and `(cd dist && shasum -a 256 -c Yuzu.dmg.sha256)` passes
- [ ] `swift test` succeeds
- [ ] `scripts/build-windows.ps1` succeeds on Windows when the change touches the command-line build
- [ ] Tried the change in the app or CLI (file types used: )
- [ ] Updated `CHANGELOG.md` under Unreleased if the change is visible to users
