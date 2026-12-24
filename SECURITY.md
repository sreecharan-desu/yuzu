# Security Policy

## Supported versions

| Version | Supported |
| ------- | --------- |
| 1.2.x   | Yes       |
| 1.1.x   | No        |
| 1.0.x   | No        |

## Reporting a vulnerability

Please don't open a public issue for security problems. Report them privately with
[GitHub's private vulnerability reporting](https://github.com/sreecharan-desu/yuzu/security/advisories/new).

Include the Yuzu version, the macOS or Linux version, steps to reproduce, and the impact you see. You
should get a reply within a week, and we'll keep you posted while a fix is prepared.

## Scope

Yuzu processes files locally and has no network code. Of particular interest are issues where a crafted
file could make Yuzu or one of the helpers it runs (ffmpeg, cwebp, exiftool, LibreOffice on the Mac;
ffmpeg, ImageMagick, Pandoc, LibreOffice, Poppler, zip, unzip, and tar on Linux) write outside the
folder of the original file, follow a symlink at the output path, extract an archive member outside
the destination, overwrite an existing file, or run unexpected commands.
