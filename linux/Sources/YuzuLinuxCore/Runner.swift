import Foundation
#if canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

/// Tracks helpers and scratch folders so SIGINT can stop them and clean up.
final class JobControl: @unchecked Sendable {
    static let shared = JobControl()
    private let lock = NSLock()
    private var processes: [Process] = []
    private var scratches: [URL] = []
    private var sources: [DispatchSourceSignal] = []
    private var installed = false
    private(set) var cancelled = false

    func install() {
        lock.lock(); defer { lock.unlock() }
        guard !installed else { return }
        installed = true
        #if os(Windows)
        SetConsoleCtrlHandler({ event in
            if event == DWORD(CTRL_C_EVENT) || event == DWORD(CTRL_BREAK_EVENT) || event == DWORD(CTRL_CLOSE_EVENT) {
                JobControl.shared.cancelAndExit(130)
            }
            return true
        }, true)
        #else
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let intSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        let termSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        intSrc.setEventHandler { JobControl.shared.cancelAndExit(130) }
        termSrc.setEventHandler { JobControl.shared.cancelAndExit(143) }
        intSrc.resume()
        termSrc.resume()
        sources = [intSrc, termSrc]
        #endif
    }

    func add(scratch: URL) {
        lock.lock(); scratches.append(scratch); lock.unlock()
    }

    func remove(scratch: URL) {
        lock.lock(); scratches.removeAll { $0 == scratch }; lock.unlock()
        try? FileManager.default.removeItem(at: scratch)
    }

    func track(_ process: Process) {
        lock.lock(); processes.append(process); lock.unlock()
    }

    func untrack(_ process: Process) {
        lock.lock(); processes.removeAll { $0 === process }; lock.unlock()
    }

    func cancelAndExit(_ code: Int32) -> Never {
        lock.lock()
        cancelled = true
        let procs = processes
        let dirs = scratches
        lock.unlock()
        for p in procs { Self.stop(p) }
        for p in procs {
            let deadline = Date().addingTimeInterval(2)
            while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            if p.isRunning { Self.killGroup(p, force: true) }
            p.waitUntilExit()
        }
        for dir in dirs { try? FileManager.default.removeItem(at: dir) }
        exit(code)
    }

    static func stop(_ p: Process) {
        killGroup(p, force: false)
        if p.isRunning { p.terminate() }
    }

    static func killGroup(_ p: Process, force: Bool) {
        let pid = p.processIdentifier
        guard pid > 0 else { return }
        #if os(Windows)
        let killer = Process()
        killer.executableURL = URL(fileURLWithPath: #"C:\Windows\System32\taskkill.exe"#)
        killer.arguments = force ? ["/PID", "\(pid)", "/T", "/F"] : ["/PID", "\(pid)", "/T"]
        killer.standardOutput = FileHandle.nullDevice
        killer.standardError = FileHandle.nullDevice
        try? killer.run()
        killer.waitUntilExit()
        #else
        let sig = force ? SIGKILL : SIGTERM
        _ = kill(-pid, sig)
        _ = kill(pid, sig)
        #endif
    }
}

/// Runs one conversion end to end and returns where the result was saved.
public struct Runner: Sendable {
    public var tools: Tools
    public init(tools: Tools = .detect()) { self.tools = tools }

    public func convert(_ src: URL, to t: Target) throws -> URL {
        JobControl.shared.install()
        guard FileManager.default.isReadableFile(atPath: src.path) else { throw PlanError.unreadable(src.lastPathComponent) }
        if let why = Planner.unwritableFolder(for: src) { throw PlanError.failed(why) }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("yuzu-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        JobControl.shared.add(scratch: scratch)
        defer {
            JobControl.shared.remove(scratch: scratch)
        }
        let dest = Planner.destination(for: src, to: t)
        let destWasPresent = OutputNamer.pathExists(dest)
        var keepDest = destWasPresent
        defer { OutputNamer.release(dest) }

        if Kind.of(src) == .archive {
            try ArchiveSafety.rejectUnsafeMembers(in: src, tools: tools)
        }

        do {
            switch Planner.plan(src, to: t, dest: dest, scratch: scratch, tools: tools) {
            case .unsupported(let why): throw PlanError.unsupported(why)
            case .missing(let tool): throw PlanError.missingTool(tool)
            case .native(let target):
                try refuseSymlink(dest)
                #if os(Windows)
                if Kind.of(src) == .image {
                    let partial = dest.deletingLastPathComponent()
                        .appendingPathComponent(".yuzu-image-\(UUID().uuidString).\(target.ext)")
                    defer { try? FileManager.default.removeItem(at: partial) }
                    try WindowsImaging.convert(src, to: target, dest: partial)
                    if OutputNamer.pathExists(dest) { keepDest = true }
                    try publishNewFile(partial, to: dest)
                    try verifyOutput(dest, target: target, beside: src)
                    return dest
                }
                #endif
                try Native.convert(src, to: target, dest: dest)
                try refuseEscapingOutput(dest, beside: src)
                return dest
            case .run(let cmds, let produced):
                if t == .pngPages || t == .jpgPages { try FileManager.default.createDirectory(at: produced, withIntermediateDirectories: true) }
                do { for c in cmds { try run(c) } } catch { try? FileManager.default.removeItem(at: produced); throw decorate(error, src: src, target: t) }
                guard FileManager.default.fileExists(atPath: produced.path) else { throw PlanError.failed("no output was written") }
                if t == .extract || Kind.of(src) == .archive && t == .extract {
                    try ArchiveSafety.verifyExtractedTree(at: produced)
                }
                try verifyOutput(produced, target: t, beside: src)
                return produced
            case .office(let cmd, let produced):
                try runOffice(cmd, produced: produced)
                try FileManager.default.moveItem(at: produced, to: dest)
                try verifyOutput(dest, target: t, beside: src)
                return dest
            case .staged(let prep, let cmd, let produced):
                for c in prep { try run(c) }
                try runOffice(cmd, produced: produced)
                try FileManager.default.moveItem(at: produced, to: dest)
                try verifyOutput(dest, target: t, beside: src)
                return dest
            }
        } catch {
            // A failed helper can leave a partial file at the reserved name. Remove only what this job created.
            if !keepDest, OutputNamer.pathExists(dest), !OutputNamer.isSymlink(dest) {
                try? FileManager.default.removeItem(at: dest)
            }
            throw error
        }
    }

    /// Moves a finished image into the reserved name without replacing a file that appeared meanwhile.
    private func publishNewFile(_ produced: URL, to dest: URL) throws {
        if OutputNamer.pathExists(dest) {
            throw PlanError.failed("\(dest.lastPathComponent) already exists")
        }
        #if os(Windows)
        let linked = produced.path.withWindowsWide { src in
            dest.path.withWindowsWide { dst in CreateHardLinkW(dst, src, nil) }
        }
        if !linked {
            throw PlanError.failed("could not save \(dest.lastPathComponent)")
        }
        #else
        try FileManager.default.moveItem(at: produced, to: dest)
        #endif
        if OutputNamer.isSymlink(dest) {
            try? FileManager.default.removeItem(at: dest)
            throw PlanError.failed("refusing to write through a symlink at \(dest.lastPathComponent)")
        }
    }

    func runOffice(_ cmd: Command, produced: URL) throws {
        let log = try run(cmd, allowNonZero: true)
        let combined = (log.stdout + "\n" + log.stderr)
        if !FileManager.default.fileExists(atPath: produced.path) {
            let msg = combined.split(separator: "\n").suffix(4).joined(separator: " ")
            throw PlanError.failed(msg.isEmpty ? "libreoffice wrote no output" : "libreoffice wrote no output: \(msg)")
        }
        if combined.contains("Error:") {
            try? FileManager.default.removeItem(at: produced)
            let msg = combined.split(separator: "\n").filter { $0.contains("Error:") }.suffix(3).joined(separator: " ")
            throw PlanError.failed("libreoffice failed: \(msg)")
        }
    }

    @discardableResult
    func run(_ c: Command, timeout: TimeInterval = 600, allowNonZero: Bool = false) throws -> (stdout: String, stderr: String) {
        JobControl.shared.install()
        if JobControl.shared.cancelled { throw PlanError.failed("cancelled") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: c.tool)
        p.arguments = c.args
        if let cwd = c.cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        if c.tool == "yuzu-mkdir" {
            guard let path = c.args.first else { throw PlanError.failed("mkdir needs a path") }
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            return ("", "")
        }
        try p.run()
        let pid = p.processIdentifier
        #if !os(Windows)
        if pid > 0 { _ = setpgid(pid, pid) }
        #endif
        JobControl.shared.track(p)
        defer { JobControl.shared.untrack(p) }

        let outBox = DataBox(), errBox = DataBox()
        let readers = DispatchGroup()
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.data = out.fileHandleForReading.readDataToEndOfFile()
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = err.fileHandleForReading.readDataToEndOfFile()
            readers.leave()
        }

        let waiter = DispatchGroup()
        waiter.enter()
        DispatchQueue.global(qos: .utility).async {
            p.waitUntilExit()
            waiter.leave()
        }
        if waiter.wait(timeout: .now() + timeout) == .timedOut {
            JobControl.stop(p)
            _ = waiter.wait(timeout: .now() + 5)
            if p.isRunning { JobControl.killGroup(p, force: true) }
            _ = readers.wait(timeout: .now() + 2)
            throw PlanError.failed("\((c.tool as NSString).lastPathComponent) took too long and was stopped")
        }
        _ = readers.wait(timeout: .now() + 30)
        let stdout = String(decoding: outBox.data, as: UTF8.self)
        let stderr = String(decoding: errBox.data, as: UTF8.self)
        if JobControl.shared.cancelled { throw PlanError.failed("cancelled") }
        if !allowNonZero {
            guard p.terminationStatus == 0 else {
                let msg = (stderr + "\n" + stdout).split(separator: "\n").suffix(3).joined(separator: " ")
                throw PlanError.failed("\((c.tool as NSString).lastPathComponent) failed: \(msg)")
            }
        }
        return (stdout, stderr)
    }

    /// Turns a missing Ubuntu codec plugin into the apt package that provides it.
    private func decorate(_ error: Error, src: URL, target: Target) -> Error {
        let text = "\(error)"
        let ext = src.pathExtension.lowercased()
        if ["heic", "heif"].contains(ext), text.localizedCaseInsensitiveContains("unsupported codec") || text.localizedCaseInsensitiveContains("no decode delegate") {
            return PlanError.failed("HEIC needs libheif-plugin-libde265 (sudo apt install libheif-plugin-libde265)")
        }
        if target == .avif, text.localizedCaseInsensitiveContains("no encode delegate") {
            return PlanError.failed("AVIF needs libheif-plugin-aomenc (sudo apt install libheif-plugin-aomenc)")
        }
        return error
    }

    private func refuseSymlink(_ dest: URL) throws {
        if OutputNamer.isSymlink(dest) {
            throw PlanError.failed("refusing to write through a symlink at \(dest.lastPathComponent)")
        }
    }

    private func refuseEscapingOutput(_ dest: URL, beside src: URL) throws {
        let folder = src.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let written = dest.resolvingSymlinksInPath().standardizedFileURL.path
        if !Platform.contains(folder, written) {
            try? FileManager.default.removeItem(at: dest)
            throw PlanError.failed("output path resolved outside the source folder")
        }
    }

    private func verifyOutput(_ produced: URL, target: Target, beside src: URL) throws {
        try refuseEscapingOutput(produced, beside: src)
        if target == .pngPages || target == .jpgPages {
            let files = (try? FileManager.default.contentsOfDirectory(at: produced, includingPropertiesForKeys: nil)) ?? []
            guard let first = files.first(where: { ["png", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }) else {
                throw PlanError.failed("no page images were written")
            }
            if !FormatCheck.matches(first, target: target) {
                throw PlanError.failed("page image is not \(target.cliName)")
            }
            return
        }
        if target == .extract { return }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: produced.path, isDirectory: &isDir), isDir.boolValue { return }
        if !FormatCheck.matches(produced, target: target) {
            let got = FormatCheck.describe(produced)
            try? FileManager.default.removeItem(at: produced)
            throw PlanError.failed("helper wrote \(got) data, not \(target.cliName)")
        }
    }
}

final class DataBox: @unchecked Sendable {
    var data = Data()
}

/// Conversions done in swift without external tools.
public enum Native {
    public static func convert(_ src: URL, to t: Target, dest: URL) throws {
        if OutputNamer.isSymlink(dest) {
            throw PlanError.failed("refusing to write through a symlink at \(dest.lastPathComponent)")
        }
        let text = try readText(src)
        let out: String
        switch Kind.of(src) {
        case .subtitle:
            let cues = Subtitles.parse(text)
            guard !cues.isEmpty, let s = Subtitles.render(cues, as: t) else { throw PlanError.unreadable(src.lastPathComponent) }
            out = s
        case .document where t == .html:
            out = html(title: src.deletingPathExtension().lastPathComponent, body: Markdown.toHTML(text))
        case .document where t == .txt:
            out = text
        case .spreadsheet:
            out = swapDelimiter(text, from: src.pathExtension.lowercased() == "tsv" ? "\t" : ",", to: t == .tsv ? "\t" : ",")
        default: throw PlanError.unsupported("no built in conversion for \(t.cliName)")
        }
        try writeNewFile(out, to: dest)
    }

    /// Writes a new file without following a symlink at `dest`.
    static func writeNewFile(_ text: String, to dest: URL) throws {
        if OutputNamer.pathExists(dest) {
            throw PlanError.failed("\(dest.lastPathComponent) already exists")
        }
        let tmp = dest.deletingLastPathComponent().appendingPathComponent(".yuzu-write-\(UUID().uuidString)")
        try text.write(to: tmp, atomically: true, encoding: .utf8)
        do {
            // link fails if dest appeared, including as a symlink, so two processes cannot clobber one name.
            #if os(Windows)
            let linked = tmp.path.withWindowsWide { src in
                dest.path.withWindowsWide { dst in CreateHardLinkW(dst, src, nil) }
            }
            if !linked {
                try? FileManager.default.removeItem(at: tmp)
                throw PlanError.failed("\(dest.lastPathComponent) already exists")
            }
            #else
            if link(tmp.path, dest.path) != 0 {
                try? FileManager.default.removeItem(at: tmp)
                throw PlanError.failed("\(dest.lastPathComponent) already exists")
            }
            #endif
            try? FileManager.default.removeItem(at: tmp)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        if OutputNamer.isSymlink(dest) {
            try? FileManager.default.removeItem(at: dest)
            throw PlanError.failed("refusing to write through a symlink at \(dest.lastPathComponent)")
        }
    }

    static func readText(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if let s = String(data: data, encoding: .utf8) { return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s }
        if let s = String(data: data, encoding: .isoLatin1) { return s }
        throw PlanError.unreadable(url.lastPathComponent)
    }

    public static func html(title: String, body: String) -> String {
        "<!doctype html>\n<html><head><meta charset=\"utf-8\"><title>\(Markdown.escape(title))</title></head><body>\n\(body)\n</body></html>\n"
    }

    /// RFC 4180 parser (quotes, doubled quotes, embedded separators and newlines).
    public static func parseRows(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var chars = text.hasPrefix("\u{FEFF}") ? Substring(text.dropFirst()) : Substring(text)
        while let c = chars.first {
            chars = chars.dropFirst()
            if quoted {
                if c == "\"" {
                    if chars.first == "\"" { field.append("\""); chars = chars.dropFirst() } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"" && field.isEmpty {
                quoted = true
            } else if c == delimiter {
                row.append(field); field = ""
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                row.append(field); rows.append(row); row = []; field = ""
            } else {
                field.append(c)
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    public static func swapDelimiter(_ text: String, from: Character, to: Character) -> String {
        parseRows(text, delimiter: from).map { row in
            row.map { f in
                f.contains(to) || f.contains("\"") || f.contains("\n") ? "\"" + f.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : f
            }.joined(separator: String(to))
        }.joined(separator: "\n") + "\n"
    }
}
