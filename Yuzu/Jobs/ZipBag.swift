import Foundation

/// Reads and writes zip packages with the tools already on macOS. Entry bytes stay binary-safe.
enum ZipBag {
    static let maxEntryBytes = 32 * 1024 * 1024
    static let env = ["COPYFILE_DISABLE": "1"]

    static func entries(_ archive: URL) throws -> [String] {
        let text = try string("/usr/bin/unzip", ["-Z1", archive.path])
        return text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    static func contains(_ archive: URL, _ entry: String) -> Bool {
        (try? entries(archive))?.contains(entry) ?? false
    }

    static func read(_ archive: URL, _ entry: String) throws -> Data {
        let data = try bytes("/usr/bin/unzip", ["-p", archive.path, entry])
        guard !data.isEmpty else { throw YuzuError.unreadable(archive.lastPathComponent) }
        guard data.count <= maxEntryBytes else {
            throw YuzuError.unsupported("\(archive.lastPathComponent) is too large to convert safely.")
        }
        return data
    }

    static func readIfPresent(_ archive: URL, _ entry: String) -> Data? {
        guard contains(archive, entry) else { return nil }
        return try? read(archive, entry)
    }

    /// Writes a zip. `storedFirst` is added uncompressed first, which ODF packages require for `mimetype`.
    static func write(at dest: URL, files: [(String, Data)], storedFirst: String? = nil) throws {
        let dir = try Scratch.dir("zip")
        defer { Scratch.cleanup(dir) }
        let fm = FileManager.default
        if let storedFirst {
            guard let payload = files.first(where: { $0.0 == storedFirst })?.1 else {
                throw YuzuError.writeFailed(dest.lastPathComponent)
            }
            let url = dir.appendingPathComponent(storedFirst)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try payload.write(to: url)
        }
        for (name, data) in files where name != storedFirst {
            let url = dir.appendingPathComponent(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let tmp = dir.appendingPathComponent("out.zip")
        if let storedFirst {
            try ToolLocator.run("/usr/bin/zip", ["-X0q", tmp.path, storedFirst], env: env, cwd: dir)
        }
        let rest = files.map(\.0).filter { $0 != storedFirst }
        if !rest.isEmpty {
            try ToolLocator.run("/usr/bin/zip", ["-Xr9Dq", tmp.path] + rest, env: env, cwd: dir)
        }
        if OutputNamer.pathExists(dest) { try fm.removeItem(at: dest) }
        try fm.moveItem(at: tmp, to: dest)
    }

    static func xml(_ archive: URL, _ entry: String) throws -> XMLDocument {
        try XMLDocument(data: try read(archive, entry), options: [])
    }

    static func nodes(_ doc: XMLNode, _ local: String) -> [XMLNode] {
        (try? doc.nodes(forXPath: ".//*[local-name()='\(local)']")) ?? []
    }

    static func attr(_ node: XMLNode, _ local: String) -> String? {
        guard let el = node as? XMLElement else { return nil }
        if let v = el.attribute(forLocalName: local, uri: nil)?.stringValue { return v }
        return el.attributes?.first { ($0.localName ?? $0.name) == local }?.stringValue
    }

    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default:
                if let v = ch.asciiValue, v < 32 && ch != "\t" && ch != "\n" && ch != "\r" { continue }
                out.append(ch)
            }
        }
        return out
    }

    /// True when a zip member would escape the extract folder.
    static func isUnsafeMember(_ name: String) -> Bool {
        if name.hasPrefix("/") || name.hasPrefix("\\") { return true }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        return parts.contains("..")
    }

    private static func string(_ tool: String, _ args: [String]) throws -> String {
        String(decoding: try bytes(tool, args), as: UTF8.self)
    }

    private static func bytes(_ tool: String, _ args: [String]) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        _ = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw YuzuError.unreadable((args.last as NSString?)?.lastPathComponent ?? "archive") }
        return data
    }
}
