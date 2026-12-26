import Foundation

/// Checks an archive's listing before anything is extracted. Shared by the Mac app and the command line.
/// Every failure to read or parse the listing is a rejection: an archive that cannot be inspected is not extracted.
enum ArchiveRules {
    enum Kind: Equatable { case file, directory, symlink, hardlink, special }

    struct Entry: Equatable {
        var name: String
        var kind: Kind
        var size: Int64
        var linkTarget: String?
    }

    struct Limits {
        var maxEntries = 500_000
        var maxBytes: Int64 = 20 * 1024 * 1024 * 1024
        /// Free space where the archive will be unpacked, when known.
        var freeBytes: Int64?
    }

    /// Runs `tool` with `args` and returns stdout. Must throw when the tool fails.
    typealias Run = (_ tool: String, _ args: [String]) throws -> String

    /// Lists `archive` and returns why it must not be extracted, or nil when it is safe.
    /// Zip files are read with `unzip` when present, otherwise with a tar that reads zip (bsdtar).
    static func inspect(archive: String, unzip: String?, tar: String?, limits: Limits, run: Run) throws -> String? {
        var entries: [Entry]
        if archive.lowercased().hasSuffix(".zip"), let unzip {
            let names = lines(try run(unzip, ["-Z", "-1", "--", archive]))
            guard let parsed = parseZipInfo(names: names, verbose: lines(try run(unzip, ["-Z", "-s", "--", archive]))) else {
                return "could not inspect the archive's contents"
            }
            entries = parsed
            // zipinfo does not print link targets; they are the member's content.
            for i in entries.indices where entries[i].kind == .symlink {
                entries[i].linkTarget = try run(unzip, ["-p", "--", archive, escapeWildcards(entries[i].name)])
            }
        } else {
            guard let tar else { return "no tool is available to inspect the archive" }
            let names = lines(try run(tar, ["-tf", archive]))
            guard let parsed = parseTar(names: names, verbose: lines(try run(tar, ["-tvf", archive]))) else {
                return "could not inspect the archive's contents"
            }
            entries = parsed
        }
        return violation(in: entries, limits: limits)
    }

    static func freeBytes(at path: String) -> Int64? {
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: path)
        return (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    static func nameViolation(_ member: String) -> String? {
        if member.isEmpty { return "empty archive member name" }
        if member.hasPrefix("/") || member.hasPrefix("\\") { return "archive member \(member) is an absolute path" }
        // Windows drive paths such as C:\Windows\...
        let chars = Array(member.prefix(2))
        if chars.count == 2, chars[0].isLetter, chars[1] == ":" { return "archive member \(member) is an absolute path" }
        if member.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..") {
            return "archive member \(member) contains .."
        }
        return nil
    }

    static func violation(in entries: [Entry], limits: Limits) -> String? {
        if entries.count > limits.maxEntries { return "the archive has more than \(limits.maxEntries) entries" }
        var total: Int64 = 0
        // Keys are lowercased: macOS and Windows file systems ignore case.
        var links: [String: String] = [:]
        for e in entries where e.kind == .symlink {
            links[key(components(e.name))] = e.linkTarget ?? ""
        }
        for e in entries {
            if let why = nameViolation(e.name) { return why }
            if e.kind == .special { return "archive member \(e.name) is a device or pipe" }
            let (sum, overflow) = total.addingReportingOverflow(max(0, e.size))
            total = sum
            if overflow || total > limits.maxBytes { return "the archive unpacks to more than \(limits.maxBytes) bytes" }
            let parts = components(e.name)
            if !links.isEmpty {
                for n in parts.indices.dropFirst() where links[key(Array(parts[..<n]))] != nil {
                    return "archive member \(e.name) would be written through a link"
                }
                if e.kind != .symlink, links[key(parts)] != nil { return "archive member \(e.name) replaces a link" }
            }
            if e.kind == .symlink {
                guard let target = e.linkTarget, !target.isEmpty,
                      resolve(target, from: Array(parts.dropLast()), links: links, depth: 0) != nil else {
                    return "archive link \(e.name) points outside the destination"
                }
            }
            if e.kind == .hardlink {
                guard let target = e.linkTarget, nameViolation(target) == nil else {
                    return "archive link \(e.name) points outside the destination"
                }
            }
        }
        if let free = limits.freeBytes, total > free { return "there is not enough free disk space to unpack this archive" }
        return nil
    }

    /// Follows `target` the way the file system would, returning nil when it leaves the archive root.
    private static func resolve(_ target: String, from base: [String], links: [String: String], depth: Int) -> [String]? {
        if depth > 16 || target.hasPrefix("/") || target.hasPrefix("\\") || target.dropFirst().hasPrefix(":") { return nil }
        var stack = base
        for part in target.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init) {
            if part == "." { continue }
            if part == ".." {
                if stack.isEmpty { return nil }
                stack.removeLast()
                continue
            }
            stack.append(part)
            if let next = links[key(stack)] {
                guard let followed = resolve(next, from: Array(stack.dropLast()), links: links, depth: depth + 1) else { return nil }
                stack = followed
            }
        }
        return stack
    }

    /// Pairs `zipinfo -1` names with `zipinfo -s` rows. Returns nil if they do not line up.
    static func parseZipInfo(names: [String], verbose: [String]) -> [Entry]? {
        var rows: [(kind: Kind, size: Int64)] = []
        for line in verbose {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            // perms, zip version, host system, size, ...
            guard f.count >= 9, Double(f[1]) != nil, let size = Int64(f[3]) else { continue }
            rows.append((kind(of: f[0].first), size))
        }
        guard rows.count == names.count else { return nil }
        return zip(names, rows).map { Entry(name: $0, kind: $1.kind, size: $1.size, linkTarget: nil) }
    }

    /// Pairs `tar -tf` names with `tar -tvf` rows from GNU tar or bsdtar. Returns nil if they do not line up.
    static func parseTar(names: [String], verbose: [String]) -> [Entry]? {
        guard names.count == verbose.count else { return nil }
        var out: [Entry] = []
        for (name, line) in zip(names, verbose) {
            let f = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
            guard f.count >= 4 else { return nil }
            // GNU: perms owner/group size ...   bsdtar: perms links owner group size ...
            let column = f[1].contains("/") ? 2 : 4
            guard f.count > column, let size = Int64(f[column]) else { return nil }
            var k = kind(of: f[0].first)
            var target: String?
            if k == .symlink {
                guard let r = line.range(of: name + " -> ", options: .backwards) else { return nil }
                target = String(line[r.upperBound...])
            } else if let r = line.range(of: name + " link to ", options: .backwards) {
                k = .hardlink
                target = String(line[r.upperBound...])
            }
            out.append(Entry(name: name, kind: k, size: size, linkTarget: target))
        }
        return out
    }

    private static func kind(of flag: Character?) -> Kind {
        switch flag {
        case "l": return .symlink
        case "h": return .hardlink
        case "d": return .directory
        case "c", "b", "p", "s": return .special
        default: return .file
        }
    }

    private static func components(_ name: String) -> [String] {
        name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init).filter { $0 != "." }
    }

    private static func key(_ parts: [String]) -> String { parts.joined(separator: "/").lowercased() }

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    }

    /// unzip treats member arguments as patterns.
    private static func escapeWildcards(_ name: String) -> String {
        var out = ""
        for c in name {
            if "*?[]\\".contains(c) { out.append("\\") }
            out.append(c)
        }
        return out
    }
}
