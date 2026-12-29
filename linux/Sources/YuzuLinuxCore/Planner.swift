import Foundation

public struct Command: Equatable, Sendable {
    public var tool: String
    public var args: [String]
    public var cwd: String?
    public init(_ tool: String, _ args: [String], cwd: String? = nil) { self.tool = tool; self.args = args; self.cwd = cwd }
}

/// What it takes to make one output.
public enum Step: Equatable, Sendable {
    /// conversions done in swift (subtitles, markdown to html, csv and tsv).
    case native(Target)
    /// external commands run in order. `produced` is where the last one writes.
    case run([Command], produced: URL)
    /// soffice writes into a folder with its own name; the file is moved into place after.
    case office(Command, produced: URL)
    /// prep commands, then soffice. used when the source has to be rewritten first (epub to pdf).
    case staged([Command], Command, produced: URL)
    case missing(String)
    case unsupported(String)
}

public enum PlanError: Error, Equatable, CustomStringConvertible {
    case unsupported(String), missingTool(String), failed(String), unreadable(String)
    public var description: String {
        switch self {
        case .unsupported(let s), .failed(let s): return s
        case .missingTool(let t):
            let hint = Tools.installHint[t].map { " (\($0))" } ?? ""
            return "needs \(t)\(hint). Run yuzu doctor to see what is installed."
        case .unreadable(let s): return "could not read \(s)"
        }
    }
}

public enum Planner {
    /// Plans converting `src` to `t`, writing `dest`. `scratch` is a private temp folder for tools that pick their own names.
    public static func plan(_ src: URL, to t: Target, dest: URL, scratch: URL, tools: Tools) -> Step {
        let kind = Kind.of(src)
        guard Catalog.targets(for: kind, sourceExt: src.pathExtension.lowercased()).contains(t) else {
            return .unsupported("\(src.lastPathComponent) can't be converted to \(t.cliName)")
        }
        let s = src.path, d = dest.path
        switch kind {
        case .image:
            let ext = src.pathExtension.lowercased()
            if let im = tools.imageMagick {
                if ["heic", "heif"].contains(ext), !tools.capabilities.heic { return .missing("heic") }
                if t == .avif, !tools.capabilities.avif { return .missing("avif") }
                var cmds: [Command] = []
                var input = s
                // Ubuntu ImageMagick shells out to rsvg-convert for SVG. Call it directly so a missing
                // librsvg2-bin fails with an install hint instead of a delegate error.
                if ext == "svg" {
                    guard let rsvg = tools.path("rsvg-convert") else { return .missing("rsvg-convert") }
                    if t == .png {
                        return .run([Command(rsvg, ["-o", d, s])], produced: dest)
                    }
                    let raster = scratch.appendingPathComponent("svg.png")
                    cmds.append(Command(rsvg, ["-o", raster.path, s]))
                    input = raster.path
                } else if ext == "gif", t != .gif {
                    input = s + "[0]"
                }
                // flatten onto white for formats without alpha, first frame only for stills from a gif
                var args = [Platform.imageMagickPath(input)]
                if t == .jpg || t == .bmp { args += ["-background", "white", "-alpha", "remove", "-alpha", "off"] }
                if t == .jpg || t == .webp || t == .avif { args += ["-quality", "88"] }
                // IM6 infers the encoder from the suffix and silently writes another codec when it has none.
                // An explicit coder prefix makes a missing encoder fail or write an empty file we reject later.
                cmds.append(Command(im, args + ["\(t.rawValue):\(Platform.imageMagickPath(d))"]))
                return .run(cmds, produced: dest)
            }
            #if os(Windows)
            // Prefer the codecs already in Windows so a PC without ImageMagick still converts stills.
            if WindowsImaging.canConvert(src, to: t) { return .native(t) }
            #endif
            if let ff = tools.path("ffmpeg"), ffmpegImageTargets.contains(t) {
                // ffmpeg covers stills Windows cannot write, such as WebP on a PC without that encoder.
                return .run([Command(ff, ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-i", s, "-frames:v", "1", d])], produced: dest)
            }
            return .missing("magick")

        case .video, .audio:
            guard let ff = tools.path("ffmpeg") else { return .missing("ffmpeg") }
            let base = ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-i", s]
            let args: [String]
            switch t {
            case .gif: args = ["-vf", "fps=12,scale='min(720,iw)':-2:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse", "-loop", "0"]
            case .mp3: args = ["-vn", "-c:a", "libmp3lame", "-q:a", "2"]
            case .m4a: args = ["-vn", "-c:a", "aac", "-b:a", "192k"]
            case .wav: args = ["-vn", "-c:a", "pcm_s16le"]
            case .flac: args = ["-vn", "-c:a", "flac"]
            case .ogg: args = ["-vn", "-c:a", "libvorbis", "-q:a", "5"]
            case .opus: args = ["-vn", "-c:a", "libopus", "-b:a", "128k"]
            case .aiff: args = ["-vn", "-c:a", "pcm_s16be"]
            case .wma: args = ["-vn", "-c:a", "wmav2", "-b:a", "192k"]
            case .webm: args = ["-c:v", "libvpx-vp9", "-crf", "32", "-b:v", "0", "-c:a", "libopus"]
            case .mp4, .mov: args = ["-c:v", "libx264", "-crf", "22", "-preset", "medium", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart"]
            case .mkv: args = ["-c:v", "libx264", "-crf", "22", "-c:a", "aac"]
            case .avi: args = ["-c:v", "mpeg4", "-q:v", "4", "-c:a", "libmp3lame"]
            case .wmv: args = ["-c:v", "wmv2", "-b:v", "2M", "-c:a", "wmav2"]
            default: return .unsupported("\(t.cliName) is not a media format")
            }
            return .run([Command(ff, base + args + [d])], produced: dest)

        case .pdf:
            switch t {
            case .txt:
                guard let p = tools.path("pdftotext") else { return .missing("pdftotext") }
                return .run([Command(p, ["-layout", s, d])], produced: dest)
            case .html:
                guard let p = tools.path("pdftotext") else { return .missing("pdftotext") }
                return .run([Command(p, ["-htmlmeta", s, d])], produced: dest)
            case .pngPages, .jpgPages:
                guard let p = tools.path("pdftoppm") else { return .missing("pdftoppm") }
                // dest is a folder here; pages land as "page-1.png" and so on
                let fmt = t == .pngPages ? "-png" : "-jpeg"
                return .run([Command(p, [fmt, "-r", "150", s, dest.appendingPathComponent("page").path])], produced: dest)
            case .docx:
                guard let o = tools.office(needing: "writer") else { return .missing(tools.missingOffice("writer")) }
                return .office(officeCommand(o, s, filter: "docx:MS Word 2007 XML", infilter: "writer_pdf_import", scratch: scratch),
                               produced: scratch.appendingPathComponent(src.deletingPathExtension().lastPathComponent + ".docx"))
            default: return .unsupported("\(t.cliName) from pdf is not available on linux yet")
            }

        case .document:
            let ext = src.pathExtension.lowercased()
            if t == .html, ["md", "markdown"].contains(ext) { return .native(.html) }
            if t == .txt, ["md", "markdown", "txt", "text"].contains(ext) { return .native(.txt) }
            if t == .md, ext == "doc" {
                // LibreOffice cannot export Markdown, and Pandoc cannot read .doc. Writer HTML, then Pandoc GFM.
                guard let o = tools.office(needing: "writer") else { return .missing(tools.missingOffice("writer")) }
                guard let p = tools.path("pandoc") else { return .missing("pandoc") }
                let html = scratch.appendingPathComponent(src.deletingPathExtension().lastPathComponent + ".html")
                return .run([
                    officeCommand(o, s, filter: "html", scratch: scratch),
                    Command(p, [html.path, "-f", "html", "-t", "gfm", "-o", d]),
                ], produced: dest)
            }
            if t == .pdf, ext == "epub" {
                // LibreOffice on Ubuntu cannot load epub. Pandoc rewrites it to HTML, then Writer exports PDF.
                guard let p = tools.path("pandoc") else { return .missing("pandoc") }
                guard let o = tools.office(needing: "writer") else { return .missing(tools.missingOffice("writer")) }
                let html = scratch.appendingPathComponent("epub.html")
                let produced = scratch.appendingPathComponent("epub.pdf")
                return .staged([Command(p, [s, "-f", "epub", "-t", "html", "-s", "-o", html.path])],
                               officeCommand(o, html.path, filter: "pdf", scratch: scratch),
                               produced: produced)
            }
            if t == .pdf || ext == "doc" || (t == .odt && ext == "docx") {
                guard let o = tools.office(needing: "writer") else { return .missing(tools.missingOffice("writer")) }
                return .office(officeCommand(o, s, filter: t.ext, scratch: scratch),
                               produced: scratch.appendingPathComponent(src.deletingPathExtension().lastPathComponent + "." + t.ext))
            }
            guard let p = tools.path("pandoc") else { return .missing("pandoc") }
            let to: String
            switch t {
            case .docx: to = "docx"
            case .md: to = "gfm"
            case .txt: to = "plain"
            case .html: to = "html"
            case .epub: to = "epub"
            case .rtf: to = "rtf"
            case .odt: to = "odt"
            default: return .unsupported("\(t.cliName) is not a document format")
            }
            var args = [s, "-t", to, "-o", d]
            if t == .html || t == .rtf { args.insert("-s", at: 1) }
            if t == .epub {
                let title = src.deletingPathExtension().lastPathComponent
                    .replacingOccurrences(of: "\"", with: "'")
                    .replacingOccurrences(of: "=", with: "-")
                args += ["--metadata", "title=\(title)"]
            }
            return .run([Command(p, args)], produced: dest)

        case .slides, .spreadsheet:
            let ext = src.pathExtension.lowercased()
            if kind == .spreadsheet, ["csv", "tsv"].contains(ext), [.csv, .tsv].contains(t) { return .native(t) }
            let module = kind == .slides ? "impress" : "calc"
            guard let o = tools.office(needing: module) else { return .missing(tools.missingOffice(module)) }
            var filter = t.ext
            if t == .csv { filter = "csv:Text - txt - csv (StarCalc):44,34,76" }
            if t == .tsv { filter = "csv:Text - txt - csv (StarCalc):9,34,76" }
            // LibreOffice 24.2 on Ubuntu can reject the short pptx filter for Impress sources.
            if t == .pptx { filter = "pptx:Impress MS PowerPoint 2007 XML" }
            let producedExt = t == .tsv ? "csv" : t.ext
            return .office(officeCommand(o, s, filter: filter, scratch: scratch),
                           produced: scratch.appendingPathComponent(src.deletingPathExtension().lastPathComponent + "." + producedExt))

        case .subtitle:
            return .native(t)

        case .archive:
            let ext = src.lastPathComponent.lowercased()
            if t == .extract {
                if ext.hasSuffix(".zip") {
                    guard let cmds = unzipCommands(archive: s, dest: d, tools: tools) else { return .missing("unzip") }
                    return .run([mkdirCommand(d)] + cmds, produced: dest)
                }
                guard let tar = tools.path("tar") else { return .missing("tar") }
                return .run([mkdirCommand(d), Command(tar, tarExtractArgs(archive: s, dest: d))], produced: dest)
            }
            // repack: extract to scratch, then pack that folder
            let inner = scratch.appendingPathComponent("x", isDirectory: true)
            var cmds: [Command] = [mkdirCommand(inner.path)]
            if ext.hasSuffix(".zip") {
                guard let unzip = unzipCommands(archive: s, dest: inner.path, tools: tools) else { return .missing("unzip") }
                cmds += unzip
            } else {
                guard let tar = tools.path("tar") else { return .missing("tar") }
                cmds.append(Command(tar, tarExtractArgs(archive: s, dest: inner.path)))
            }
            guard let pack = packCommands(folder: inner, contentsOnly: true, to: t, dest: dest, tools: tools) else { return .missing(t == .zip ? "zip" : "tar") }
            return .run(cmds + pack, produced: dest)

        case .folder:
            guard let pack = packCommands(folder: src, contentsOnly: false, to: t, dest: dest, tools: tools) else { return .missing(t == .zip ? "zip" : "tar") }
            return .run(pack, produced: dest)

        case .other:
            return .unsupported("yuzu doesn't know this kind of file")
        }
    }

    static func officeCommand(_ o: String, _ s: String, filter: String, infilter: String? = nil, scratch: URL) -> Command {
        var args = ["--headless"]
        if let i = infilter { args.append("--infilter=\(i)") }
        // a private profile so a running libreoffice window doesn't swallow the job
        args += ["-env:UserInstallation=\(Platform.fileURL(scratch.path))/profile", "--convert-to", filter, "--outdir", scratch.path, s]
        return Command(o, args)
    }

    static func mkdirCommand(_ path: String) -> Command {
        Command("yuzu-mkdir", [path])
    }

    static func tarExtractArgs(archive: String, dest: String) -> [String] {
        #if os(Windows)
        // bsdtar on Windows has no --no-same-owner.
        return ["-xf", archive, "-C", dest]
        #else
        return ["-xf", archive, "-C", dest, "--no-same-owner"]
        #endif
    }

    static func unzipCommands(archive: String, dest: String, tools: Tools) -> [Command]? {
        if let unzip = tools.path("unzip") {
            return [Command(unzip, ["-q", "-d", dest, "--", archive])]
        }
        #if os(Windows)
        // Windows tar is bsdtar, which reads zip. GNU tar on Linux does not.
        if let tar = tools.path("tar") {
            return [Command(tar, tarExtractArgs(archive: archive, dest: dest))]
        }
        #endif
        return nil
    }

    static func packCommands(folder: URL, contentsOnly: Bool, to t: Target, dest: URL, tools: Tools) -> [Command]? {
        let cwd = contentsOnly ? folder.path : folder.deletingLastPathComponent().path
        let item = contentsOnly ? "." : folder.lastPathComponent
        switch t {
        case .zip:
            if let z = tools.path("zip") {
                return [Command(z, ["-qr", "-X", dest.path, "-x", "*.DS_Store", "--", item], cwd: cwd)]
            }
            #if os(Windows)
            guard let tar = tools.path("tar") else { return nil }
            // bsdtar writes zip when the destination ends in .zip and -a is set.
            return [Command(tar, ["-a", "-cf", dest.path, "--exclude", ".DS_Store", "--", item], cwd: cwd)]
            #else
            // GNU tar's -a ignores .zip and writes a plain tar, so Linux needs Info-ZIP.
            return nil
            #endif
        case .tar, .tgz:
            guard let tar = tools.path("tar") else { return nil }
            return [Command(tar, [t == .tgz ? "-czf" : "-cf", dest.path, "--", item], cwd: cwd)]
        default: return nil
        }
    }

    static let ffmpegImageTargets: Set<Target> = [.jpg, .png, .webp, .tiff, .gif, .bmp]

    /// Formats `src` can become with the engines installed right now.
    public static func readyTargets(for src: URL, tools: Tools) -> [Target] {
        let scratch = FileManager.default.temporaryDirectory
        return Catalog.targets(for: Kind.of(src), sourceExt: sourceExt(src)).filter { t in
            let dest = scratch.appendingPathComponent("yuzu-plan.\(t.ext.isEmpty ? "out" : t.ext)")
            switch plan(src, to: t, dest: dest, scratch: scratch, tools: tools) {
            case .missing, .unsupported: return false
            default: return true
            }
        }
    }

    /// Formats the catalog offers that need an engine which is not installed.
    public static func blockedTargets(for src: URL, tools: Tools) -> [(Target, String)] {
        let ready = Set(readyTargets(for: src, tools: tools))
        let scratch = FileManager.default.temporaryDirectory
        return Catalog.targets(for: Kind.of(src), sourceExt: sourceExt(src)).compactMap { t in
            guard !ready.contains(t) else { return nil }
            let dest = scratch.appendingPathComponent("yuzu-plan.\(t.ext.isEmpty ? "out" : t.ext)")
            if case .missing(let tool) = plan(src, to: t, dest: dest, scratch: scratch, tools: tools) {
                return (t, tool)
            }
            return nil
        }
    }

    static func sourceExt(_ src: URL) -> String {
        let name = src.lastPathComponent.lowercased()
        if name.hasSuffix(".tar.gz") { return "tar.gz" }
        return src.pathExtension.lowercased()
    }

    /// Estimate a batch without starting engines or creating files. Hold names
    /// until the whole batch is planned so equal stems get distinct outputs.
    public static func preview(_ files: [URL], to target: Target, tools: Tools) -> [Result<URL, PlanError>] {
        var planned = Set<String>()
        let fm = FileManager.default
        return files.map { src in
            guard fm.isReadableFile(atPath: src.path) else { return .failure(.unreadable(src.lastPathComponent)) }
            if let why = unwritableFolder(for: src) { return .failure(.failed(why)) }
            let dest = destination(for: src, to: target, previewing: planned)
            switch plan(src, to: target, dest: dest, scratch: fm.temporaryDirectory, tools: tools) {
            case .missing(let tool):
                return .failure(.missingTool(tool))
            case .unsupported(let reason):
                return .failure(.unsupported(reason))
            default:
                planned.insert(dest.path)
                return .success(dest)
            }
        }
    }

    /// Outputs are saved beside the source, so a folder we can't write to fails up front with a plain message.
    /// Windows folders often carry a read-only flag that does not block writes, so the check is POSIX only.
    static func unwritableFolder(for src: URL) -> String? {
        #if os(Windows)
        return nil
        #else
        let folder = src.deletingLastPathComponent()
        if FileManager.default.isWritableFile(atPath: folder.path) { return nil }
        return "can't save next to \(src.lastPathComponent) because \(folder.path) is read-only"
        #endif
    }

    /// Where the output for `src` goes: next to it, never overwriting (shared OutputNamer).
    public static func destination(for src: URL, to t: Target) -> URL {
        destination(for: src, to: t, previewing: nil)
    }

    private static func destination(for src: URL, to t: Target, previewing: Set<String>?) -> URL {
        switch t {
        case .extract: return OutputNamer.folder(for: src, suffix: "contents", previewing: previewing)
        case .pngPages, .jpgPages: return OutputNamer.folder(for: src, suffix: "pages", previewing: previewing)
        default: return OutputNamer.destination(for: src, ext: t.ext, previewing: previewing)
        }
    }
}
