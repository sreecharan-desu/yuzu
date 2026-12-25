# yuzu on windows

notes on how the windows build is put together and why.

## what yuzu does on the mac

yuzu is a menu bar app. while you drag a file and tap a modifier key, a ring of options opens under the pointer. the windows build is the same converter as the linux command line tool: same formats, same never-overwrite names, same local engines.

## why the mac app can't just run on windows

AppKit, SwiftUI, ImageIO, PDFKit, Vision and the other apple frameworks the mac app uses are not available on windows. the drag ring also depends on global input monitoring that windows does not offer to a normal desktop app in the same way. the windows release is therefore the `yuzu` command, built from the same swift core as linux.

## how it is laid out

- `Package.swift` builds `yuzu.exe`. the mac app is still built from `project.yml`.
- `linux/Sources/YuzuLinuxCore` is the shared converter. windows and linux compile the same planner, runner, naming and markdown files.
- `scripts/build-windows.ps1` tests, builds a release `yuzu.exe`, and writes `dist/yuzu-<version>-windows-<arch>.zip` plus `dist/yuzu-windows.sha256`.
- `windows/packaging/install.ps1` copies the program to `%LOCALAPPDATA%\Programs\Yuzu`, adds that folder to the user PATH, and adds **Send to > Convert with Yuzu**.

Yuzu itself needs no extra install. Subtitles, Markdown to HTML or text, CSV and TSV, zip and tar, and the still images Windows can already read and write work with no extra engines. A transparent image saved as JPEG or BMP is flattened onto white. Other formats use engines already on the machine, same idea as homebrew on the mac and apt on linux. LibreOffice is optional and is not installed with Windows:

```powershell
winget install Gyan.FFmpeg
winget install ImageMagick.ImageMagick
winget install JohnMacFarlane.Pandoc
winget install oschwartz10612.Poppler
winget install TheDocumentFoundation.LibreOffice
```

`yuzu doctor` lists what was found. windows `tar.exe` packs and unpacks zip and tar, so a separate zip tool is optional. `C:\Windows\System32\convert.exe` reformats disks; yuzu never treats it as ImageMagick.

after `scripts/build-windows.ps1`, check the package from `dist`:

```powershell
Get-FileHash .\yuzu-*-windows-*.zip -Algorithm SHA256
Get-Content .\yuzu-windows.sha256
```

## front end

- `yuzu convert <files> --to <format>` for terminals and scripts.
- `yuzu pick <files>` prints a numbered list of formats the files share, then converts.
- **Send to > Convert with Yuzu** runs `yuzu pick` on the selected files.

## known limits

- no drag ring, no tray icon, no float shelf, no tools ring. windows gets conversions only.
- iWork formats are mac only. heic input needs an ImageMagick build with HEIC support.
- pdf to docx goes through LibreOffice and is rough. epub to pdf goes through Pandoc and LibreOffice.
- the release zip is built on x64 and includes the Visual C++ runtime DLLs next to `yuzu.exe`. arm64 windows is not packaged yet.
- a terminal opened before install does not see the new PATH until it is reopened. `yuzu doctor` also looks in the usual install folders, so engines installed with winget are still found.
