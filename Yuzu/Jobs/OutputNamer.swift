import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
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
        #if os(Windows)
        return windowsAttributes(url) != nil
        #else
        var st = stat()
        return lstat(url.path, &st) == 0
        #endif
    }

    static func isSymlink(_ url: URL) -> Bool {
        #if os(Windows)
        guard let attrs = windowsAttributes(url) else { return false }
        return (attrs & DWORD(FILE_ATTRIBUTE_REPARSE_POINT)) != 0
        #else
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
        #endif
    }

    private static func sidecar(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".yuzu-reserve-\(url.lastPathComponent)")
    }

    private static func processAlive(_ pid: Int32) -> Bool {
        if pid <= 0 { return false }
        #if os(Windows)
        let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid))
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            return GetLastError() == DWORD(ERROR_ACCESS_DENIED)
        }
        defer { CloseHandle(handle) }
        var code: DWORD = 0
        guard GetExitCodeProcess(handle, &code) else { return false }
        return code == DWORD(STILL_ACTIVE)
        #else
        return kill(pid, 0) == 0 || errno == EPERM
        #endif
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

    /// Preview treats even stale reservations as occupied. Only a real job may clean them up.
    private static func occupied(_ url: URL, previewing: Set<String>?) -> Bool {
        guard let previewing else { return taken(url) }
        return previewing.contains(url.path) || pathExists(url) || pathExists(sidecar(for: url))
    }

    enum Claim { case claimed, taken, unavailable }

    /// Creates an exclusive sidecar so another process cannot claim the same output name.
    /// `taken` means another job holds the name. `unavailable` means the folder refused the
    /// sidecar (read-only, missing, out of space), so trying the next name would loop forever.
    private static func claim(_ url: URL) -> Claim {
        let side = sidecar(for: url)
        #if os(Windows)
        let handle = side.path.withWindowsWide { CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_NEW), DWORD(FILE_ATTRIBUTE_NORMAL), nil) }
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            let err = GetLastError()
            return err == DWORD(ERROR_FILE_EXISTS) || err == DWORD(ERROR_ALREADY_EXISTS) ? .taken : .unavailable
        }
        defer { CloseHandle(handle) }
        let bytes = Array("\(GetCurrentProcessId())\n".utf8)
        var written: DWORD = 0
        let ok = bytes.withUnsafeBytes { raw in
            WriteFile(handle, raw.baseAddress, DWORD(bytes.count), &written, nil)
        }
        return ok ? .claimed : .unavailable
        #else
        let fd = open(side.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { return errno == EEXIST ? .taken : .unavailable }
        let pid = "\(getpid())\n"
        _ = pid.withCString { write(fd, $0, strlen($0)) }
        close(fd)
        return .claimed
        #endif
    }


    /// Drops the cross-process reservation for `url` after the output is written or the job fails.
    static func release(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        reserved.removeValue(forKey: url.path)
        try? FileManager.default.removeItem(at: sidecar(for: url))
    }

    /// A destination next to `source` that never overwrites anything.
    static func destination(for source: URL, ext: String, suffix: String? = nil, previewing: Set<String>? = nil) -> URL {
        lock.lock(); defer { lock.unlock() }
        if reserved.count > 512 { reserved = reserved.filter { Date().timeIntervalSince($0.value) < 60 } }
        let dir = source.deletingLastPathComponent()
        let base = stem(for: source)
        let label = suffix.map { "\(base) \($0)" } ?? base
        var candidate = dir.appendingPathComponent(label).appendingPathExtension(ext)
        var n = 2
        while true {
            if occupied(candidate, previewing: previewing) || candidate.standardizedFileURL == source.standardizedFileURL {
                candidate = dir.appendingPathComponent("\(label) \(n)").appendingPathExtension(ext)
                n += 1
                continue
            }
            if previewing != nil { return candidate }
            switch claim(candidate) {
            case .claimed:
                reserved[candidate.path] = Date()
                remember(candidate)
                return candidate
            case .unavailable:
                // The folder can't hold a reservation, so it can't hold the output either.
                // Hand back the name and let the write report the real error.
                return candidate
            case .taken:
                continue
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
    static func folder(for source: URL, suffix: String, previewing: Set<String>? = nil) -> URL {
        lock.lock(); defer { lock.unlock() }
        if reserved.count > 512 { reserved = reserved.filter { Date().timeIntervalSince($0.value) < 60 } }
        let dir = source.deletingLastPathComponent()
        let base = stem(for: source)
        var candidate = dir.appendingPathComponent("\(base) \(suffix)", isDirectory: true)
        var n = 2
        while true {
            if occupied(candidate, previewing: previewing) {
                candidate = dir.appendingPathComponent("\(base) \(suffix) \(n)", isDirectory: true)
                n += 1
                continue
            }
            if previewing != nil { return candidate }
            switch claim(candidate) {
            case .claimed:
                reserved[candidate.path] = Date()
                remember(candidate)
                return candidate
            case .unavailable:
                // The folder can't hold a reservation, so it can't hold the output either.
                // Hand back the name and let the write report the real error.
                return candidate
            case .taken:
                continue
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

#if os(Windows)
private func windowsAttributes(_ url: URL) -> DWORD? {
    let attrs = url.path.withWindowsWide { GetFileAttributesW($0) }
    if attrs == INVALID_FILE_ATTRIBUTES { return nil }
    return attrs
}

extension String {
    func withWindowsWide<T>(_ body: (UnsafePointer<WCHAR>) -> T) -> T {
        var utf16 = Array(self.utf16)
        utf16.append(0)
        return utf16.withUnsafeBufferPointer { body($0.baseAddress!) }
    }
}
#endif
