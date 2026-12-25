import Foundation

/// Finds command line engines on PATH. nothing is bundled, same as the mac app.
public struct Tools: Sendable {
    public var paths: [String: String]

    public init(paths: [String: String]) { self.paths = paths }

    public static let known = ["ffmpeg", "magick", "convert", "rsvg-convert", "pandoc", "soffice", "libreoffice", "pdftoppm", "pdftotext", "zip", "unzip", "tar"]

    public static let installHint: [String: String] = [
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

    /// Looks every known tool up on PATH (plus /usr/bin and /usr/local/bin).
    public static func detect(env: [String: String] = ProcessInfo.processInfo.environment) -> Tools {
        let dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init) + ["/usr/local/bin", "/usr/bin", "/bin"]
        var found: [String: String] = [:]
        for name in known {
            for d in dirs {
                let p = d + "/" + name
                if FileManager.default.isExecutableFile(atPath: p) { found[name] = p; break }
            }
        }
        return Tools(paths: found)
    }

    public func path(_ name: String) -> String? { paths[name] }

    /// ImageMagick 7 ships `magick`, 6 (debian, ubuntu) ships `convert`.
    public var imageMagick: String? { paths["magick"] ?? paths["convert"] }
    public var office: String? { paths["soffice"] ?? paths["libreoffice"] }
}
