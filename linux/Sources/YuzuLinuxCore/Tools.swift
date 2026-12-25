import Foundation

/// Finds command line engines on PATH. nothing is bundled, same as the mac app.
public struct Tools: Sendable {
    public var paths: [String: String]

    public init(paths: [String: String]) { self.paths = paths }

    public static let known = ["ffmpeg", "magick", "convert", "rsvg-convert", "pandoc", "soffice", "libreoffice", "pdftoppm", "pdftotext", "zip", "unzip", "tar"]

    public static var installHint: [String: String] {
        #if os(Windows)
        [
            "ffmpeg": "winget install Gyan.FFmpeg",
            "magick": "winget install ImageMagick.ImageMagick",
            "pandoc": "winget install JohnMacFarlane.Pandoc",
            "soffice": "winget install TheDocumentFoundation.LibreOffice",
            "pdftoppm": "winget install oschwartz10612.Poppler",
            "pdftotext": "winget install oschwartz10612.Poppler",
            "zip": "Windows tar can pack and unpack zip and tar",
            "unzip": "Windows tar can pack and unpack zip and tar",
            "tar": "tar ships with Windows 10 and later",
        ]
        #else
        [
            "ffmpeg": "sudo apt install ffmpeg",
            "magick": "sudo apt install imagemagick",
            "rsvg-convert": "sudo apt install librsvg2-bin",
            "pandoc": "sudo apt install pandoc",
            "soffice": "sudo apt install libreoffice",
            "pdftoppm": "sudo apt install poppler-utils",
            "zip": "sudo apt install zip unzip",
            "heic": "sudo apt install libheif-plugin-libde265",
            "avif": "sudo apt install libheif-plugin-aomenc",
        ]
        #endif
    }

    /// Ubuntu's libheif loads HEIC only when the libde265 plugin is installed. ImageMagick alone is not enough.
    public static func heicDecoder() -> String? {
        plugin(named: "libheif-libde265.so")
    }

    /// AVIF encoding on Ubuntu ImageMagick 6 needs the libheif aomenc plugin.
    public static func avifEncoder() -> String? {
        plugin(named: "libheif-aomenc.so")
    }

    private static func plugin(named file: String) -> String? {
        let roots = [
            "/usr/lib/x86_64-linux-gnu/libheif/plugins",
            "/usr/lib/aarch64-linux-gnu/libheif/plugins",
            "/usr/lib/libheif/plugins",
        ]
        for root in roots {
            let path = root + "/" + file
            if FileManager.default.fileExists(atPath: path) { return path }
        }
        return nil
    }

    /// Looks every known tool up on PATH, then in the usual install folders.
    public static func detect(env: [String: String] = ProcessInfo.processInfo.environment) -> Tools {
        let dirs = searchDirectories(env: env)
        var found: [String: String] = [:]
        for name in known {
            if let p = find(name, in: dirs) { found[name] = p }
        }
        #if os(Windows)
        // C:\Windows\System32\convert.exe reformats disks. It is not ImageMagick.
        if let convert = found["convert"], !isImageMagickConvert(convert) {
            found.removeValue(forKey: "convert")
        }
        #endif
        return Tools(paths: found)
    }

    public func path(_ name: String) -> String? { paths[name] }

    /// ImageMagick 7 ships `magick`. Linux ImageMagick 6 ships `convert`.
    /// Windows `convert.exe` is the disk tool, so it is used only when it sits next to `magick`.
    public var imageMagick: String? {
        if let magick = paths["magick"] { return magick }
        #if os(Windows)
        if let convert = paths["convert"], Self.isImageMagickConvert(convert) { return convert }
        return nil
        #else
        return paths["convert"]
        #endif
    }

    public var office: String? { paths["soffice"] ?? paths["libreoffice"] }

    /// zip unpacker: Info-ZIP when present, otherwise tar (built into Windows).
    public var zipReader: String? { paths["unzip"] ?? paths["tar"] }
    public var zipWriter: String? { paths["zip"] ?? paths["tar"] }

    public static func searchDirectories(env: [String: String]) -> [String] {
        var dirs = (env["PATH"] ?? env["Path"] ?? "").split(separator: Platform.pathSeparator).map(String.init)
        #if os(Windows)
        dirs += windowsPathEntries()
        dirs += windowsInstallDirectories(env: env)
        #else
        dirs += ["/usr/local/bin", "/usr/bin", "/bin"]
        #endif
        var seen = Set<String>()
        return dirs.filter { dir in
            let key = Platform.normalize(dir)
            if dir.isEmpty || seen.contains(key) { return false }
            seen.insert(key)
            return true
        }
    }

    public static func find(_ name: String, in dirs: [String]) -> String? {
        for d in dirs {
            for candidate in Platform.executableNames(name) {
                let p = (d as NSString).appendingPathComponent(candidate)
                if Platform.isExecutable(p) { return p }
            }
        }
        return nil
    }

    #if os(Windows)
    static func isImageMagickConvert(_ path: String) -> Bool {
        let dir = (path as NSString).deletingLastPathComponent
        let magick = (dir as NSString).appendingPathComponent("magick.exe")
        return FileManager.default.fileExists(atPath: magick)
    }

    /// PATH from the registry, so a terminal opened before install still finds newly installed engines.
    static func windowsPathEntries() -> [String] {
        var dirs: [String] = []
        for scope in [#"HKCU\Environment"#, #"HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment"#] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: #"C:\Windows\System32\reg.exe"#)
            p.arguments = ["query", scope, "/v", "Path"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            guard (try? p.run()) != nil else { continue }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self)
            for line in text.split(whereSeparator: \.isNewline) {
                let raw = String(line)
                guard let range = raw.range(of: "REG_") else { continue }
                let value = raw[range.upperBound...].split(separator: " ", maxSplits: 1).last.map(String.init) ?? ""
                let expanded = value.trimmingCharacters(in: .whitespaces)
                dirs += expanded.split(separator: ";").map(String.init)
            }
        }
        return dirs
    }

    static func windowsInstallDirectories(env: [String: String]) -> [String] {
        let pf = env["ProgramFiles"] ?? #"C:\Program Files"#
        let pf86 = env["ProgramFiles(x86)"] ?? #"C:\Program Files (x86)"#
        let local = env["LOCALAPPDATA"] ?? ""
        var dirs = [
            #"C:\Windows\System32"#,
            local + #"\Microsoft\WinGet\Links"#,
            pf + #"\Pandoc"#,
            pf + #"\LibreOffice\program"#,
            pf86 + #"\LibreOffice\program"#,
            pf + #"\poppler\Library\bin"#,
            pf + #"\ffmpeg\bin"#,
        ]
        if !local.isEmpty {
            dirs.append(local + #"\Pandoc"#)
            dirs.append(local + #"\Programs\Pandoc"#)
        }
        for root in [pf, pf86] {
            let base = URL(fileURLWithPath: root, isDirectory: true)
            let kids = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
            for kid in kids where kid.lastPathComponent.lowercased().hasPrefix("imagemagick") {
                dirs.append(kid.path)
            }
            for kid in kids where kid.lastPathComponent.lowercased().hasPrefix("poppler") {
                dirs.append(kid.appendingPathComponent("Library\\bin").path)
                dirs.append(kid.appendingPathComponent("bin").path)
            }
        }
        return dirs
    }
    #endif
}
