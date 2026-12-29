# Changelog

All notable changes to this project are documented here.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Planned
- More conversion paths: image to DOCX, Pages, Keynote and Numbers export, RAR extraction.
- Collage, video snapshot, export GIF tool, audio visualizer and trim silence.
- Dragging several Float items out at once and rubber-band selection.

## [1.4.1] - 2026-12-29

### Fixed
- Conversions no longer hang when Yuzu cannot reserve a filename in a read-only folder.
- Linux builds run on Ubuntu 22.04 and Debian 12. The Debian package now declares its minimum glibc version.
- Linux ZIP operations require the appropriate `zip` or `unzip` tool so a tar archive cannot be mistaken for a ZIP file.
- Markdown export keeps balanced parentheses in link destinations such as Wikipedia URLs.

Download `Yuzu.dmg` for macOS, `yuzu-1.4.1-windows-x64.zip` for Windows or the x86_64 tarball or amd64 Debian package for Linux. Verify downloads with the accompanying SHA-256 files. The macOS app is ad-hoc signed and has not been notarized.

## [1.4.0] - 2026-12-29

Preview files in Float on macOS and check batch conversions before writing files on Linux and Windows.

### Downloads
- macOS — `Yuzu.dmg` and `Yuzu.dmg.sha256`. The app is ad-hoc signed and has not been notarized.
- Linux — `yuzu-1.4.0-linux-x86_64.tar.gz` or `yuzu_1.4.0_amd64.deb` and `yuzu-linux.sha256`.
- Windows — `yuzu-1.4.0-windows-x64.zip` and `yuzu-windows.sha256`.

### Added
- Mixed-file format discovery, per-format engine guidance with `targets --explain` and CLI batch summaries.
- Markdown HTML export supports tilde fences, longer backtick fences and ordered lists starting above one.
- Quick Look in Float on macOS. Use the eye button or the file’s context menu to browse the shelf.
- Preview Linux and Windows conversions with `yuzu convert --dry-run`, including numbered output names.

### Fixed
- Subtitle imports handle a leading byte order mark, whitespace separators and tabbed settings. Invalid cue times and WebVTT notes are skipped. Transcripts preserve comparisons and decode common entities.
- Float keeps one tile per file when adding or restoring repeated paths.
- Markdown export preserves headings like C#, leaves underscores in link destinations intact and handles pasted control characters.
- Conflicting output formats and unknown long options stop CLI conversion before any files are written.

## [1.3.1] - 2026-12-27

Archive safety fixes. Update if you open archives you did not make yourself.

### Download
- macOS: `Yuzu.dmg` and `Yuzu.dmg.sha256`. The app is ad-hoc signed. On first launch use System Settings → Privacy & Security → Open Anyway.
- Linux: `yuzu-1.3.1-linux-x86_64.tar.gz`, `yuzu_1.3.1_amd64.deb`, and `yuzu-linux.sha256`.
- Windows: `yuzu-1.3.1-windows-x64.zip` and `yuzu-windows.sha256`.

### Security
- Archives are rejected when their contents cannot be listed. The Mac app previously extracted them anyway.
- Links that point outside the archive, and files that would be written through a link, are rejected before extraction. This includes repacking, where a crafted tar could previously copy files from your disk into the new zip.
- Extraction is refused above 500,000 entries, 20 GiB unpacked, or the free disk space. Sizes are the ones the archive declares.

## [1.3.0] - 2026-12-25

Mac office conversions without LibreOffice, a more reliable Linux command line, and the first Windows command line.

### Download
- macOS: `Yuzu.dmg` and `Yuzu.dmg.sha256`. The app is ad-hoc signed. On first launch use System Settings → Privacy & Security → Open Anyway.
- Linux: `yuzu-1.3.0-linux-x86_64.tar.gz`, `yuzu_1.3.0_amd64.deb`, and `yuzu-linux.sha256`.
- Windows: `yuzu-1.3.0-windows-x64.zip` and `yuzu-windows.sha256`.

### Added
- Windows command line build (`yuzu.exe`), with a per-user installer and Send to > Convert with Yuzu.
- Windows converts the still images its codecs support, including JPEG, PNG, BMP, GIF and TIFF, so ImageMagick is optional for those formats. Transparent pixels become white in JPEG and BMP.
- `yuzu targets` and `yuzu pick` list formats that can run with the engines installed now, and say which extra engine the other formats need.
- Spreadsheet CSV, TSV, XLSX, ODS and PDF conversions work without LibreOffice. LibreOffice is still used for layout when it is installed, and for old `.xls` files.
- PowerPoint `.pptx` and OpenDocument `.odp` convert to PDF, images, PPTX and ODP without LibreOffice. PDF to PowerPoint and PDF to Excel also work without it.
- Word `.doc` converts to DOCX without LibreOffice. Pages files fall back to the preview PDF inside the package when Pages and LibreOffice are both missing.

### Changed
- Linux `yuzu targets` and `yuzu pick` list only formats the installed engines can make. `yuzu targets --all` still lists every known format.
- Linux `yuzu doctor` exits with status 1 when a conversion engine is missing, and names Writer, Calc, and Impress when LibreOffice is only partly installed.
- The Linux package suggests `libreoffice-writer`, `libreoffice-calc`, `libreoffice-impress`, and `libreoffice-draw`.
- Linux CLI version is read from the same marketing version as the Mac app.
- Linux batch conversion uses the same concurrency caps as the Mac job runner.

### Fixed
- Markdown and HTML keep quotes, lists and links when converting to HTML, Markdown, EPUB or Word.
- Finished conversions release their reserved output names, so converting again reuses the original name instead of adding ` 2`.
- Wheel options that need a missing helper stay visible but cannot be dropped on.
- Archive extract and repack refuse members that would write outside the destination folder.
- Linux HEIC and AVIF conversions stop before the helper runs when the Ubuntu libheif plugin is missing.
- Linux user installs point the desktop entry and Nautilus script at the installed `yuzu` binary.
- A failed `yuzu pick` prints the error and shows it in a dialog, including when no notification service is running.
- Linux SVG conversion uses `rsvg-convert` and says so when `librsvg2-bin` is missing.
- Linux `yuzu doctor` reports the SVG helper and the Ubuntu HEIC and AVIF plugins.
- Linux HEIC and AVIF failures name the missing libheif plugin package.
- Linux `yuzu pick` does not print a desktop-notification error when no notification service is running.
- Disk image checksum files include the filename so `shasum -a 256 -c` can verify them.
- Archive pack and repack accept names that start with `-`, and repack keeps hidden files other than metadata junk.
- SVG conversion rasterizes the drawing instead of failing in ImageIO.
- HEIC, BMP, GIF and TIFF convert to WebP through PNG, which cwebp can read.
- A debug `tooljob` with a missing numeric `n=` is rejected instead of crashing.
- Linux helper runs drain stdout and stderr while the process is alive, so a noisy converter cannot deadlock.
- Linux output names are reserved across processes, and a conversion does not follow a symlink at the output path.
- Linux SIGINT and SIGTERM stop and reap the helper and remove scratch directories.
- Linux pack and extract accept names that begin with `-`, and extraction refuses `../` members and symlinks that point outside the destination.
- Linux `yuzu doctor` reports ImageMagick as available when Ubuntu's `convert` binary is present.
- Linux PDF to DOCX and spreadsheet CSV/TSV conversions pass LibreOffice filter names without extra quotes.
- Linux EPUB to PDF goes through Pandoc and LibreOffice, because LibreOffice cannot load EPUB on its own.
- Linux image conversion fails when the helper writes a different codec than the requested suffix, including AVIF on ImageMagick 6 without an AVIF encoder.
- Linux DOC to Markdown goes through LibreOffice HTML and Pandoc, because LibreOffice cannot export Markdown.
- Linux ODP to PPTX passes LibreOffice the explicit Impress PowerPoint filter.
- Single-page PDF export no longer crashes when a page fails to render.
- Thumbnail requests complete with the Finder icon when Quick Look cannot produce a preview.
- Markdown links with `javascript:` or `data:` URLs are not written into HTML output.
- Output folders keep dotted names (`my.report pages`) and reserve names during parallel jobs.
- PDF split reports a write failure instead of returning a partial folder.

## [1.2.1] - 2026-11-01

Linux build.

### Added
- `yuzu` command line tool for Linux, shipped as a tar.gz and a .deb.

## [1.2.0] - 2026-10-24

One download for Intel and Apple Silicon.

### Added
- Universal binary (`arm64` and `x86_64`). macOS 13 Ventura or later.
- On macOS 26 the ring, Float and toasts use Liquid Glass. On earlier supported systems they use the system material, with the same layout.

### Changed
- Removing a photo's background needs macOS 14. On macOS 13 that switch stays off and says so. Solid, gradient, blur, custom and screenshot backgrounds still work.
- Launch at login is available on every Mac that can run Yuzu.

## [1.1.0] - 2026-10-19

A redesign. Same features, a calmer and more consistent look.

### Changed
- New app icon: the Ring mark, in ink and pearl, with a matching monochrome menu bar glyph.
- A design system for every surface: ink on white (inverted in dark mode), three neutral steps,
  hairline borders, an 8 pt grid, three radii plus pills, one type scale, shadow and motion tokens.
- The ring, toasts, tool panels, Add Background, Float, the welcome window and Settings now use it.
  Yuzu yellow appears only as a small hover or selection detail.
- Primary buttons are ink pills with a slow, restrained hover; panel content arrives with a short
  blur-to-sharp reveal (off when Reduce Motion is on).
- Backdrops: a curated set of eight (Pearl, Mist, Linen, Haze, Stone, Graphite, Ink, Match) replaces
  the 19 mesh, bokeh and frost styles, with perceptual colour blending and fine grain. Saved styles
  that used a removed backdrop map to the closest one.
- Quieter colour swatches and gradients in Add Background.
- A minimal disk image window, and new README screenshots.
- About box credit now reads "© 2026 Sreecharan Desu. MIT License."

### Performance
- Smaller download: the disk image is 3.3 MB, down from 4.6 MB.

## [1.0.0] - 2026-10-19

### Added
- Convert, Tools and Actions rings that open at the pointer when a modifier key is tapped during a file drag.
- About 270 conversion paths across images, video, audio, documents, slides, sheets, subtitles and archives.
- 26 tools, including crop, edit photo, annotate, redact, add background with a screenshot mode and
  20 original backdrops, metadata, read QR, make, merge, split and organize PDF, trim, speed, split,
  mute, join, bleep, normalize, channels, crop video and compress.
- Actions: AirDrop, Float, Copy, Copy Path, Move and Open in Terminal.
- Float, a shelf for files that snaps to screen edges as a glass tab and lets you drag files out.
- A short welcome window that explains the three keys and checks the optional Homebrew helpers.
- A shortcut recorder for each ring in Settings.
- Parallel multi-file jobs (images 4 at a time, media 2, Office files 1) with ordered results and cancel.
- A styled disk image with an Applications shortcut.

### Performance
- The ring is on screen within the first display refresh after the key tap (median 8.8 ms on an M1 MacBook Air).
- Native image output decodes once and skips needless flattening: large JPEG to HEIC about 2x faster,
  HEIC to JPEG about 4x faster, WebP about 2x faster.
- Quick Look thumbnails are cached.

[Unreleased]: https://github.com/sreecharan-desu/yuzu/compare/v1.4.1...HEAD
[1.4.1]: https://github.com/sreecharan-desu/yuzu/compare/v1.4.0...v1.4.1
[1.4.0]: https://github.com/sreecharan-desu/yuzu/compare/v1.3.1...v1.4.0
[1.3.1]: https://github.com/sreecharan-desu/yuzu/compare/v1.3.0...v1.3.1
[1.3.0]: https://github.com/sreecharan-desu/yuzu/compare/v1.2.1...v1.3.0
[1.2.1]: https://github.com/sreecharan-desu/yuzu/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/sreecharan-desu/yuzu/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/sreecharan-desu/yuzu/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/sreecharan-desu/yuzu/releases/tag/v1.0.0
