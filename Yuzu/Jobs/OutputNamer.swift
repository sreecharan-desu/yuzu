import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum OutputNamer {
    /// Names handed out in the last minute, so parallel jobs never pick the same file before either writes it.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var reserved: [String: Date] = [:]
    private static let scopeKey = "yuzu.outputClaims"

    /// Collects every reservation made on this thread so a job can drop them after success or failure.
    private final class ClaimScope {
        var urls: [URL] = []
    }

    static func beginScope() {
        Thread.current.threadDictionary[scopeKey] = ClaimScope()
    }

    static func endScope() {
        if let scope = Thread.current.threadDictionary[scopeKey] as? ClaimScope {
            for url in scope.urls { release(url) }
        }
        Thread.current.threadDictionary.removeObject(forKey: scopeKey)
    }

    private static func remember(_ url: URL) {
        (Thread.current.threadDictionary[scopeKey] as? ClaimScope)?.urls.append(url)
    }

    /// True when anything exists at `url`, including a dangling symlink. `fileExists` follows links and misses those.
    static func pathExists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }

    static func isSymlink(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    private static func sidecar(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".yuzu-reserve-\(url.lastPathComponent)")
    }

    private static func processAlive(_ pid: Int32) -> Bool {
        if pid <= 0 { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    private static func sidecarTaken(_ url: URL) -> Bool {
        let side = sidecar(for: url)
        guard pathExists(side) else { return false }
        guard let text = try? String(contentsOf: side, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return true }
        if processAlive(pid) { return true }
        try? FileManager.default.removeItem(at: side)
        return false
    }

    private static func taken(_ url: URL) -> Bool {
        if pathExists(url) { return true }
        if sidecarTaken(url) { return true }
        if let at = reserved[url.path], Date().timeIntervalSince(at) < 60 { return true }
        return false
    }

    /// Creates an exclusive sidecar so another process cannot claim the same output name.
    @discardableResult
    private static func claim(_ url: URL) -> Bool {
        let side = sidecar(for: url)
        let fd = open(side.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { return false }
        let pid = "\(getpid())\n"
        _ = pid.withCString { write(fd, $0, strlen($0)) }
        close(fd)
        return true
    }


    /// Drops the cross-process reservation for `url` after the output is written or the job fails.
    static func release(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        reserved.removeValue(forKey: url.path)
        try? FileManager.default.removeItem(at: sidecar(for: url))
    }

    /// A destination next to `source` that never overwrites anything.
    static func destination(for source: URL, ext: String, suffix: String? = nil) -> URL {
        lock.lock(); defer { lock.unlock() }
        if reserved.count > 512 { reserved = reserved.filter { Date().timeIntervalSince($0.value) < 60 } }
        let dir = source.deletingLastPathComponent()
        let base = stem(for: source)
        let label = suffix.map { "\(base) \($0)" } ?? base
        var candidate = dir.appendingPathComponent(label).appendingPathExtension(ext)
        var n = 2
        while true {
            if taken(candidate) || candidate.standardizedFileURL == source.standardizedFileURL {
                candidate = dir.appendingPathComponent("\(label) \(n)").appendingPathExtension(ext)
                n += 1
                continue
            }
            if claim(candidate) {
                reserved[candidate.path] = Date()
                remember(candidate)
                return candidate
            }
        }
    }
}

extension OutputNamer {
    /// Stem used for output names. Compound archives such as `.tar.gz` drop both suffixes.
    static func stem(for source: URL) -> String {
        let name = source.lastPathComponent
        let lower = name.lowercased()
        for ext in [".tar.gz", ".tar.bz2", ".tar.xz"] where lower.hasSuffix(ext) {
            return String(name.dropLast(ext.count))
        }
        return source.deletingPathExtension().lastPathComponent
    }

    /// A new folder next to `source`, e.g. "report pages", never reusing an existing name.
    static func folder(for source: URL, suffix: String) -> URL {
        lock.lock(); defer { lock.unlock() }
        if reserved.count > 512 { reserved = reserved.filter { Date().timeIntervalSince($0.value) < 60 } }
        let dir = source.deletingLastPathComponent()
        let base = stem(for: source)
        var candidate = dir.appendingPathComponent("\(base) \(suffix)", isDirectory: true)
        var n = 2
        while true {
            if taken(candidate) {
                candidate = dir.appendingPathComponent("\(base) \(suffix) \(n)", isDirectory: true)
                n += 1
                continue
            }
            if claim(candidate) {
                reserved[candidate.path] = Date()
                remember(candidate)
                return candidate
            }
        }
    }

    /// Moves a finished scratch file into place next to the source, never overwriting.
    static func deliver(_ produced: URL, for source: URL, ext: String) throws -> URL {
        let dest = destination(for: source, ext: ext)
        if pathExists(dest) { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.moveItem(at: produced, to: dest)
        release(dest)
        return dest
    }
}
