# Yuzu

[![CI](https://github.com/sreecharan-desu/yuzu/actions/workflows/ci.yml/badge.svg)](https://github.com/sreecharan-desu/yuzu/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Version](https://img.shields.io/github/v/release/sreecharan-desu/yuzu)](https://github.com/sreecharan-desu/yuzu/releases)

Yuzu is a native macOS menu bar app for converting and acting on files at the pointer. Drag a file, tap a modifier key, and drop onto a ring option. The result is saved next to the original and never overwrites an existing file.

A Linux command-line build shares the same naming, Markdown, subtitle, and CSV helpers. Site: [yuzu-blush.vercel.app](https://yuzu-blush.vercel.app)

<p align="center">
  <img src="docs/hero.jpg" width="100%" alt="Yuzu convert ring open under the pointer">
</p>

## Features

- Convert ring (Shift): images, video, audio, documents, slides, sheets, subtitles, and archives
- Tools ring (Command): compress, crop, annotate, redact, add background, metadata, QR, PDF, and media tools
- Actions ring (Control): AirDrop, Float, Copy, Copy Path, Move, Open in Terminal
- Float shelf that parks on a screen edge and lets files be dragged back out
- Local processing only: no network calls, analytics, or bundled converters
- Optional helpers: ffmpeg, cwebp, exiftool, LibreOffice on the Mac; ffmpeg, ImageMagick, Pandoc, LibreOffice, and Poppler on Linux

## Layout

```
Yuzu/                 macOS app (AppKit, SwiftUI)
  App/                menu bar, login item, welcome window
  Catalog/            file kinds, convert targets, tools
  Drag/               global file-drag monitor
  Wheel/              ring UI and thumbnails
  Jobs/               conversion engines and output naming
  Tools/              tool panels
  Float/              shelf window
linux/                Linux CLI, core library, tests, packaging
scripts/              Mac and Linux build, disk image, fixtures
docs/                 screenshots, signing notes, Linux notes
project.yml           XcodeGen project for the Mac app
Package.swift         SwiftPM package for the Linux CLI
```

`linux/Sources/YuzuLinuxCore/Shared/` contains symlinks to `Yuzu/Jobs/Markdown.swift` and `Yuzu/Jobs/OutputNamer.swift`. Those files import Foundation only, so the Mac app and the Linux build compile the same sources.

## Install (macOS)

1. Download **Yuzu.dmg** or **Yuzu.app.zip** from [Releases](https://github.com/sreecharan-desu/yuzu/releases/latest).
2. Open the disk image and drag **Yuzu** into Applications, or unzip and move **Yuzu.app** there.
3. Open Yuzu from Applications. Releases are ad-hoc signed, not notarized, so the first launch needs an exception:
   - **System Settings → Privacy & Security**, find the Yuzu message, click **Open Anyway**, or
   - Right-click Yuzu → **Open** → **Open**.

Optional helpers:

```sh
brew install ffmpeg webp exiftool
brew install --cask libreoffice   # optional
```

Developer ID signing and notarization are a manual Mac-side step after download. See [docs/SIGNING.md](docs/SIGNING.md).

## Install (Linux)

Download the tar.gz or `.deb` and `yuzu-linux.sha256` from [Releases](https://github.com/sreecharan-desu/yuzu/releases/latest). Check the downloads from the directory that holds those files:

```sh
sha256sum -c yuzu-linux.sha256
```

From the unpacked tar.gz:

```sh
./install.sh
yuzu doctor
yuzu convert photo.png --to webp
```

Details: [docs/linux.md](docs/linux.md).

## Build from source

### macOS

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
scripts/make-dmg.sh       # dist/Yuzu.dmg and dist/Yuzu.dmg.sha256
(cd dist && shasum -a 256 -c Yuzu.dmg.sha256)
```

### Linux

Needs a Swift 6 toolchain.

```sh
sudo apt install ffmpeg imagemagick pandoc libreoffice poppler-utils zip unzip g++
swift test
scripts/build-linux.sh    # dist/yuzu-<version>-linux-<arch>.tar.gz, a .deb, and yuzu-linux.sha256
(cd dist && sha256sum -c yuzu-linux.sha256)
```

## Usage

On the Mac, drag one or more files and tap the shortcut for Convert, Tools, or Actions. Settings holds the shortcut recorder, launch at login, and helper status.

On Linux:

```sh
yuzu targets file.heic
yuzu convert *.srt --to vtt
yuzu pick *.png            # zenity or kdialog
```

## Tests

Linux core tests cover catalog routing, subtitle parse/render, CSV/TSV helpers, Markdown → HTML, output naming, and a few end-to-end native conversions:

```sh
swift test
```

CI builds the Mac app on `macos-latest` and runs the Linux tests, package, and a subtitle smoke conversion on Ubuntu 24.04. Tag pushes (`v*`) also run [`.github/workflows/release.yml`](.github/workflows/release.yml).

## License

[MIT](LICENSE)
