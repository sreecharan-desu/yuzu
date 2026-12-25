import Foundation

/// Which optional pieces are present beside the command-line engines.
public struct Capabilities: Equatable, Sendable {
    public var heic: Bool
    public var avif: Bool
    public var writer: Bool
    public var calc: Bool
    public var impress: Bool

    public init(heic: Bool, avif: Bool, writer: Bool, calc: Bool, impress: Bool) {
        self.heic = heic
        self.avif = avif
        self.writer = writer
        self.calc = calc
        self.impress = impress
    }

    /// Unit tests pass tool paths without installing every plugin. Detection fills the real values.
    public static let assumed = Capabilities(heic: true, avif: true, writer: true, calc: true, impress: true)
    public static let none = Capabilities(heic: false, avif: false, writer: false, calc: false, impress: false)
}

/// Finds command line engines on PATH. nothing is bundled, same as the mac app.
public struct Tools: Sendable {
    public var paths: [String: String]
    public var capabilities: Capabilities

    public init(paths: [String: String], capabilities: Capabilities = .assumed) {
        self.paths = paths
        self.capabilities = capabilities
    }

    public static let known = ["ffmpeg", "magick", "convert", "rsvg-convert", "pandoc", "soffice", "libreoffice", "pdftoppm", "pdftotext", "zip", "unzip", "tar", "zenity", "kdialog", "notify-send"]

    public static let installHint: [String: String] = [
        "ffmpeg": "sudo apt install ffmpeg",
        "magick": "sudo apt install imagemagick",
        "convert": "sudo apt install imagemagick",
        "rsvg-convert": "sudo apt install librsvg2-bin",
        "pandoc": "sudo apt install pandoc",
        "soffice": "sudo apt install libreoffice-writer libreoffice-calc libreoffice-impress libreoffice-draw",
        "libreoffice-writer": "sudo apt install libreoffice-writer",
        "libreoffice-calc": "sudo apt install libreoffice-calc",
        "libreoffice-impress": "sudo apt install libreoffice-impress",
        "pdftoppm": "sudo apt install poppler-utils",
        "pdftotext": "sudo apt install poppler-utils",
        "zip": "sudo apt install zip",
        "unzip": "sudo apt install unzip",
        "tar": "sudo apt install tar",
        "heic": "sudo apt install libheif-plugin-libde265",
        "avif": "sudo apt install libheif-plugin-aomenc",
        "zenity": "sudo apt install zenity",
    ]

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

    /// Looks every known tool up on PATH (plus /usr/local/bin). LibreOffice is also
    /// accepted from its program directory and from the snap launcher.
    public static func detect(env: [String: String] = ProcessInfo.processInfo.environment) -> Tools {
        let dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init) + ["/usr/local/bin", "/usr/bin", "/bin", "/snap/bin"]
        var found: [String: String] = [:]
        for name in known {
            for d in dirs {
                let p = d + "/" + name
                if FileManager.default.isExecutableFile(atPath: p) { found[name] = p; break }
            }
        }
        if found["soffice"] == nil && found["libreoffice"] == nil {
            for extra in ["/usr/lib/libreoffice/program/soffice", "/snap/bin/libreoffice", "/snap/bin/soffice"] {
                if FileManager.default.isExecutableFile(atPath: extra) {
                    found["soffice"] = extra
                    break
                }
            }
        }
        var tools = Tools(paths: found, capabilities: .none)
        tools.capabilities.heic = heicDecoder() != nil
        tools.capabilities.avif = avifEncoder() != nil
        if let office = tools.office {
            let modules = officeModules(for: office)
            tools.capabilities.writer = modules.contains("writer")
            tools.capabilities.calc = modules.contains("calc")
            tools.capabilities.impress = modules.contains("impress")
        }
        return tools
    }

    /// Debian and Ubuntu ship `soffice` with `libreoffice-core`. Writer, Calc, and Impress
    /// are separate packages, so the launcher alone is not enough to convert those files.
    /// A snap or a custom binary is trusted, because its modules are not in the distro path.
    static func officeModules(for officePath: String) -> Set<String> {
        let resolved = (officePath as NSString).resolvingSymlinksInPath
        let distro = officePath == "/usr/bin/soffice"
            || officePath == "/usr/bin/libreoffice"
            || resolved.hasPrefix("/usr/lib/libreoffice/")
            || officePath.hasPrefix("/usr/lib/libreoffice/")
        let program = "/usr/lib/libreoffice/program"
        guard distro, FileManager.default.fileExists(atPath: program) else {
            return ["writer", "calc", "impress"]
        }
        var found: Set<String> = []
        if modulePresent(program, names: ["swriter", "libswlo.so"]) { found.insert("writer") }
        if modulePresent(program, names: ["scalc", "libsclo.so"]) { found.insert("calc") }
        if modulePresent(program, names: ["simpress"]) { found.insert("impress") }
        return found
    }

    private static func modulePresent(_ program: String, names: [String]) -> Bool {
        names.contains { FileManager.default.fileExists(atPath: program + "/" + $0) }
    }

    public func path(_ name: String) -> String? { paths[name] }

    /// ImageMagick 7 ships `magick`, 6 (debian, ubuntu) ships `convert`.
    public var imageMagick: String? { paths["magick"] ?? paths["convert"] }
    public var office: String? { paths["soffice"] ?? paths["libreoffice"] }

    /// Launcher plus the module that format needs. Nil when either piece is absent.
    public func office(needing module: String) -> String? {
        guard let office else { return nil }
        switch module {
        case "writer": return capabilities.writer ? office : nil
        case "calc": return capabilities.calc ? office : nil
        case "impress": return capabilities.impress ? office : nil
        default: return office
        }
    }

    public func missingOffice(_ module: String) -> String {
        office == nil ? "soffice" : "libreoffice-\(module)"
    }
}
