import Foundation

/// Zip, tar and tar.gz using the tools built into macOS (ditto, tar). No AppleDouble files.
enum ArchiveEngine {
    static let env = ["COPYFILE_DISABLE": "1"]

    static func convert(_ src: URL, to t: Target, ctx: JobContext) throws -> URL {
        let kind = FileKind.of(src)
        if t == .extract { return try extract(src, ctx: ctx) }
        if kind == .archive {
            // Repack: extract into scratch, then archive the extracted top level.
            let dir = try Scratch.dir("repack")
            defer { Scratch.cleanup(dir) }
            try rejectUnsafeMembers(src)
            try unpack(src, into: dir, ctx: ctx)
            let items = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .filter { !Self.isArchiveJunk($0.lastPathComponent) }
            guard !items.isEmpty else { throw YuzuError.tool("The archive is empty.") }
            let dest = OutputNamer.destination(for: baseURL(src), ext: t.ext)
            try pack(items.map(\.lastPathComponent), in: dir, to: dest, format: t, ctx: ctx)
            return dest
        }
        let dest = OutputNamer.destination(for: src, ext: t.ext)
        if t == .zip {
            ctx.report(0.1)
            try ToolLocator.run("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--noextattr", "--noqtn", "--noacl", "--keepParent", src.path, dest.path], ctx: ctx, env: env)
        } else {
            try pack([src.lastPathComponent], in: src.deletingLastPathComponent(), to: dest, format: t, ctx: ctx)
        }
        return dest
    }

    /// Finder metadata that should not be treated as archive payload.
    private static func isArchiveJunk(_ name: String) -> Bool {
        name == "__MACOSX" || name == ".DS_Store" || name.hasPrefix("._")
    }

    /// "photos.tar.gz" behaves as "photos" for naming.
    private static func baseURL(_ src: URL) -> URL {
        let name = src.lastPathComponent.lowercased()
        return name.hasSuffix(".tar.gz") || name.hasSuffix(".tar.bz2") || name.hasSuffix(".tar.xz") ? src.deletingPathExtension() : src
    }

    private static func pack(_ names: [String], in dir: URL, to dest: URL, format: Target, ctx: JobContext) throws {
        ctx.report(0.1)
        switch format {
        case .zip:
            // Info-ZIP on macOS: `-x` must come before `--`, and `--` must come after the archive name.
            try ToolLocator.run("/usr/bin/zip", ["-qry", dest.path, "-x", "*.DS_Store", "--"] + names, ctx: ctx, env: env, cwd: dir)
        case .tar:
            try ToolLocator.run("/usr/bin/tar", ["--no-mac-metadata", "-cf", dest.path, "-C", dir.path, "--"] + names, ctx: ctx, env: env)
        case .tgz:
            try ToolLocator.run("/usr/bin/tar", ["--no-mac-metadata", "-czf", dest.path, "-C", dir.path, "--"] + names, ctx: ctx, env: env)
        default:
            throw YuzuError.unsupported("\(format.title) is not an archive format.")
        }
    }

    private static func unpack(_ src: URL, into dir: URL, ctx: JobContext) throws {
        if src.pathExtension.lowercased() == "zip" {
            try ToolLocator.run("/usr/bin/ditto", ["-x", "-k", src.path, dir.path], ctx: ctx)
        } else {
            try ToolLocator.run("/usr/bin/tar", ["-xf", src.path, "-C", dir.path], ctx: ctx)
        }
    }

    /// Extracts next to the archive. A single top-level item lands directly; otherwise a folder named after the archive.
    static func extract(_ src: URL, ctx: JobContext) throws -> URL {
        let dir = try Scratch.dir("extract")
        defer { Scratch.cleanup(dir) }
        ctx.report(0.1)
        try rejectUnsafeMembers(src)
        try unpack(src, into: dir, ctx: ctx)
        try rejectEscapes(in: dir)
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { !Self.isArchiveJunk($0.lastPathComponent) }
        guard !items.isEmpty else { throw YuzuError.tool("The archive is empty.") }
        if items.count == 1 {
            let dest = uniqueSibling(of: src, preferred: items[0].lastPathComponent)
            try fm.moveItem(at: items[0], to: dest)
            return dest
        }
        let dest = uniqueSibling(of: src, preferred: baseURL(src).deletingPathExtension().lastPathComponent)
        try fm.createDirectory(at: dest, withIntermediateDirectories: false)
        for item in items { try fm.moveItem(at: item, to: dest.appendingPathComponent(item.lastPathComponent)) }
        return dest
    }

    private static func uniqueSibling(of src: URL, preferred: String) -> URL {
        let parent = src.deletingLastPathComponent()
        var dest = parent.appendingPathComponent(preferred)
        var n = 2
        let stem = (preferred as NSString).deletingPathExtension
        let ext = (preferred as NSString).pathExtension
        while OutputNamer.pathExists(dest) {
            dest = parent.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            n += 1
        }
        return dest
    }

    private static func rejectUnsafeMembers(_ src: URL) throws {
        let ext = src.pathExtension.lowercased()
        let names: [String]
        if ext == "zip" {
            names = (try? ZipBag.entries(src)) ?? []
        } else {
            let r = try ToolLocator.run("/usr/bin/tar", ["-tf", src.path], check: false)
            names = r.stdout.split(separator: "\n").map(String.init)
        }
        if names.contains(where: ZipBag.isUnsafeMember) {
            throw YuzuError.unsupported("This archive contains a path that would write outside the extract folder.")
        }
    }

    private static func rejectEscapes(in dir: URL) throws {
        let root = dir.standardizedFileURL.path
        let items = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) 
        while let url = items?.nextObject() as? URL {
            let path = url.standardizedFileURL.path
            if path != root && !path.hasPrefix(root + "/") {
                throw YuzuError.unsupported("This archive contains a path that would write outside the extract folder.")
            }
            if OutputNamer.isSymlink(url) {
                let dest = url.resolvingSymlinksInPath().standardizedFileURL.path
                if dest != root && !dest.hasPrefix(root + "/") {
                    throw YuzuError.unsupported("This archive contains a link that points outside the extract folder.")
                }
            }
        }
    }
}
