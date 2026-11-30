# yuzu

[![CI](https://github.com/sreecharan-desu/yuzu/actions/workflows/ci.yml/badge.svg)](https://github.com/sreecharan-desu/yuzu/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Version](https://img.shields.io/github/v/release/sreecharan-desu/yuzu)](https://github.com/sreecharan-desu/yuzu/releases)

Native macOS menu bar app that converts, edits, and acts on files at the pointer — drag a file, tap a key, drop on what you want. Live site: [yuzu-blush.vercel.app](https://yuzu-blush.vercel.app)

<p align="center">
  <img src="docs/hero.jpg" width="100%" alt="Yuzu convert ring open under the pointer">
</p>

## Install

1. Download **Yuzu.dmg** or **Yuzu.app.zip** from [Releases](https://github.com/sreecharan-desu/yuzu/releases/latest).
2. Open the disk image and drag **Yuzu** into Applications, or unzip and move **Yuzu.app** there.
3. Open Yuzu from Applications. Releases are ad-hoc signed, not notarized, so the first launch needs an exception:
   - **System Settings → Privacy & Security**, find the Yuzu message, click **Open Anyway**, or
   - Right-click Yuzu → **Open** → **Open**.

Optional helpers for video, WebP, and office formats:

```sh
brew install ffmpeg webp exiftool
brew install --cask libreoffice   # optional
```

### Code signing (manual)

CI ships an ad-hoc signed `.app` / `.dmg`. Developer ID signing and notarization are a manual step after you download a release build — Apple credentials are not used in GitHub Actions. Sign and notarize on a Mac with your certificates before wider distribution:

```sh
codesign --force --deep --options runtime --sign "Developer ID Application: Your Name (TEAMID)" Yuzu.app
xcrun notarytool submit Yuzu.app.zip --apple-id YOU@example.com --team-id TEAMID --wait
xcrun stapler staple Yuzu.app
```

## Run from source

Needs macOS 13+, Xcode 26+, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
git clone https://github.com/sreecharan-desu/yuzu.git && cd yuzu
scripts/build.sh          # universal Release build → dist/Yuzu.app
open dist/Yuzu.app
```

Disk image (optional):

```sh
brew install create-dmg
scripts/make-dmg.sh       # dist/Yuzu.dmg
```

## Stack

- Swift / AppKit (macOS 13+, universal arm64 + x86_64)
- XcodeGen (`project.yml`) for the Mac app
- Swift Package Manager (`Package.swift`) for the Linux CLI sharing Foundation-only helpers from `Yuzu/Jobs`
- ImageIO, AVFoundation, PDFKit, Vision; optional ffmpeg, cwebp, LibreOffice

## Tests

Linux core tests cover catalog routing, subtitle parse/render, CSV/TSV helpers, Markdown → HTML, and `OutputNamer` collision avoidance:

```sh
swift test
```

CI runs them on Ubuntu (`scripts/build-linux.sh`) and builds the Mac app on macOS runners. Tag pushes (`v*`) also run [`.github/workflows/release.yml`](.github/workflows/release.yml), which attaches `Yuzu.app.zip` to the GitHub Release.

## License

[MIT](LICENSE)
