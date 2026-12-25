import Foundation

/// Path and process helpers that differ between Linux and Windows.
enum Platform {
    static var pathSeparator: Character {
        #if os(Windows)
        return ";"
        #else
        return ":"
        #endif
    }

    /// Case-insensitive containment check that accepts both slash styles on Windows.
    static func contains(_ root: String, _ path: String) -> Bool {
        let r = normalize(root)
        let p = normalize(path)
        if p == r { return true }
        let prefix = r.hasSuffix(separator) ? r : r + separator
        return p.hasPrefix(prefix)
    }

    static func normalize(_ path: String) -> String {
        #if os(Windows)
        return path.replacingOccurrences(of: "/", with: "\\").lowercased()
        #else
        return path
        #endif
    }

    static var separator: String {
        #if os(Windows)
        return "\\"
        #else
        return "/"
        #endif
    }

    /// ImageMagick treats `C:` as a coder prefix. Forward slashes keep the drive letter intact.
    static func imageMagickPath(_ path: String) -> String {
        #if os(Windows)
        return path.replacingOccurrences(of: "\\", with: "/")
        #else
        return path
        #endif
    }

    /// LibreOffice wants a file URL. Windows needs a third slash and encoded spaces.
    static func fileURL(_ path: String) -> String {
        #if os(Windows)
        var p = path.replacingOccurrences(of: "\\", with: "/")
        if p.count >= 2, p[p.index(after: p.startIndex)] == ":" { p = "/" + p }
        let encoded = p.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlPathAllowed) ?? p
        return "file://" + encoded
        #else
        return "file://" + path
        #endif
    }

    static func executableNames(_ name: String) -> [String] {
        #if os(Windows)
        let lower = name.lowercased()
        if lower.hasSuffix(".exe") || lower.hasSuffix(".com") || lower.hasSuffix(".bat") || lower.hasSuffix(".cmd") {
            return [name]
        }
        // LibreOffice's console launcher waits for the conversion; soffice.exe returns immediately.
        if lower == "soffice" { return ["soffice.com", "soffice.exe"] }
        return [name + ".exe", name + ".com", name + ".bat", name + ".cmd", name]
        #else
        return [name]
        #endif
    }

    static func isExecutable(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { return false }
        #if os(Windows)
        return true
        #else
        return FileManager.default.isExecutableFile(atPath: path)
        #endif
    }
}
