# Yuzu

Yuzu is a macOS menu bar app for files. Drag a file, tap a modifier key, and drop it on a ring option. The result is saved next to the original and never overwrites an existing file.

Linux and Windows command-line builds use the same naming, Markdown, subtitle, and CSV helpers. Site: [yuzu.sreecharandesu.in](https://yuzu.sreecharandesu.in)

<p align="center">
  <img src="docs/hero.jpg" width="100%" alt="Yuzu convert ring open under the pointer">
</p>

## Install

### macOS

1. Download `Yuzu.dmg` and `Yuzu.dmg.sha256` from [Releases](https://github.com/sreecharan-desu/yuzu/releases/latest).
2. Check the download: `shasum -a 256 -c Yuzu.dmg.sha256`.
3. Move **Yuzu** into Applications.
4. Releases are ad-hoc signed, not notarized. On first launch, use **System Settings → Privacy & Security → Open Anyway**, or right-click Yuzu and choose **Open**.

Most conversions use macOS itself, including Word, Excel, PowerPoint, CSV and PDF. Optional helpers:

```sh
brew install ffmpeg webp exiftool
brew install --cask libreoffice
```

LibreOffice is optional. Install it for higher-fidelity office layout and for old `.xls` and `.ppt` files. ffmpeg is needed for video and audio formats other than MOV, MP4 and M4A.

Signing notes: [docs/SIGNING.md](docs/SIGNING.md).

### Linux

Download the tar.gz or `.deb` and `yuzu-linux.sha256` from [Releases](https://github.com/sreecharan-desu/yuzu/releases/latest). The build is for x86_64 and needs glibc 2.35 or newer, such as Ubuntu 22.04, Debian 12, Fedora 36 or later. From the directory that holds those files:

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

### Windows

Download `yuzu-<version>-windows-x64.zip` and `yuzu-windows.sha256` from [Releases](https://github.com/sreecharan-desu/yuzu/releases/latest). Check the hash, unpack the zip, then:

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1
yuzu doctor
yuzu convert talk.srt --to vtt
```

Subtitles, Markdown, CSV, zip, tar, and the still images Windows already supports work without extra installs. `yuzu doctor` lists optional engines such as LibreOffice, and `yuzu targets` only offers formats those engines can make right now.

Windows notes: [docs/windows.md](docs/windows.md).

## Use

On the Mac, drag one or more files and tap the shortcut for Convert, Tools, or Actions.

In Float, hover over a file and click the eye or right-click and choose **Quick Look**. Use the arrow keys to browse the shelf. Double-click a tile to open it in its usual app.

On Linux and Windows:

```sh
yuzu targets file.heic
yuzu targets --explain photo.png
yuzu convert notes.md talk.srt --to txt
yuzu convert --dry-run talk.srt --to vtt
yuzu convert *.srt --to vtt
yuzu pick *.png
```

Mixed batches offer formats shared by all inputs. The --explain option lists missing tools for each target. Batch conversions write a summary to standard error and keep successful outputs if another file fails.

Use `--dry-run` to check inputs, installed engines and estimated output names before a batch. It reports each problem and exits with an error if any input fails. It does not inspect file contents, run converters or reserve names, so another job can change the final paths.

On Windows you can also right-click files and choose **Send to → Convert with Yuzu**.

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

Windows needs the Swift toolchain and the Visual Studio C++ build tools.

```powershell
swift test
powershell -File scripts/build-windows.ps1
```

## Layout

```
Yuzu/          macOS app
linux/         Linux and Windows CLI, tests, and Linux packaging
windows/       Windows packaging
scripts/       build, disk image, and fixtures
docs/          screenshots, signing, Linux notes, and Windows notes
```

`linux/Sources/YuzuLinuxCore/Shared/` links `Yuzu/Jobs/Markdown.swift` and `Yuzu/Jobs/OutputNamer.swift`, so the Mac app and the command-line builds compile the same sources.

## Test

```sh
swift test
```

CI builds the Mac app on `macos-15`, runs the Linux tests and package on Ubuntu 24.04, and runs the Windows tests and package on `windows-2025`.

## License

[MIT](LICENSE)
