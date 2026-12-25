# Yuzu

Yuzu is a macOS menu bar app for files. Drag a file, tap a modifier key, and drop it on a ring option. The result is saved next to the original and never overwrites an existing file.

A Linux command-line build uses the same naming, Markdown, subtitle, and CSV helpers. Site: [yuzu-blush.vercel.app](https://yuzu-blush.vercel.app)

<p align="center">
  <img src="docs/hero.jpg" width="100%" alt="Yuzu convert ring open under the pointer">
</p>

## Install

### macOS

1. Download `Yuzu.dmg` or `Yuzu.app.zip` from [Releases](https://github.com/sreecharan-desu/yuzu/releases/latest).
2. Move **Yuzu** into Applications.
3. Releases are ad-hoc signed, not notarized. On first launch, use **System Settings → Privacy & Security → Open Anyway**, or right-click Yuzu and choose **Open**.

Most conversions use macOS itself, including Word, Excel, PowerPoint, CSV and PDF. Optional helpers:

```sh
brew install ffmpeg webp exiftool
brew install --cask libreoffice
```

LibreOffice is optional. Install it for higher-fidelity office layout and for old `.xls` and `.ppt` files. ffmpeg is needed for video and audio formats other than MOV, MP4 and M4A.

Signing notes: [docs/SIGNING.md](docs/SIGNING.md).

### Linux

Download the tar.gz or `.deb` and `yuzu-linux.sha256` from [Releases](https://github.com/sreecharan-desu/yuzu/releases/latest). From the directory that holds those files:

```sh
sha256sum -c yuzu-linux.sha256
```

From the unpacked tar.gz:

```sh
./install.sh
yuzu doctor
yuzu convert photo.png --to webp
```

A `.deb` install recommends ffmpeg, ImageMagick, pandoc, and the other common engines. LibreOffice is optional. Install it only for office files and PDF export:

```sh
sudo apt install libreoffice-writer libreoffice-calc libreoffice-impress libreoffice-draw
```

`yuzu doctor` prints the install command for anything missing, and `yuzu targets` lists only the formats those engines can make.

Linux notes: [docs/linux.md](docs/linux.md).

## Use

On the Mac, drag one or more files and tap the shortcut for Convert, Tools, or Actions.

On Linux:

```sh
yuzu targets file.heic
yuzu convert *.srt --to vtt
yuzu pick *.png
```

## Build

macOS needs macOS 13+, Xcode 26+, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
git clone https://github.com/sreecharan-desu/yuzu.git && cd yuzu
scripts/build.sh
open dist/Yuzu.app
```

Linux needs a Swift 6 toolchain.

```sh
sudo apt install ffmpeg imagemagick librsvg2-bin libheif-plugin-libde265 libheif-plugin-aomenc pandoc libreoffice-writer libreoffice-calc libreoffice-impress libreoffice-draw poppler-utils zip unzip g++
swift test
scripts/build-linux.sh
(cd dist && sha256sum -c yuzu-linux.sha256)
```

## Layout

```
Yuzu/          macOS app
linux/         Linux CLI, tests, and packaging
scripts/       build, disk image, and fixtures
docs/          screenshots, signing, and Linux notes
```

`linux/Sources/YuzuLinuxCore/Shared/` links `Yuzu/Jobs/Markdown.swift` and `Yuzu/Jobs/OutputNamer.swift`, so both builds compile the same sources.

## Test

```sh
swift test
```

CI builds the Mac app on `macos-latest` and runs the Linux tests and package on Ubuntu 24.04.

## License

[MIT](LICENSE)
