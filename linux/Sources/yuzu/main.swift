import Foundation
import YuzuLinuxCore

#if os(Windows)
let platform = "windows"
#else
let platform = "linux"
#endif
let version = "\(YuzuVersion.marketing)-\(platform)"
let usage = """
yuzu \(version), convert files and save the result next to the original.

usage:
  yuzu convert <file>... --to <format>   convert one or more files
  yuzu targets <file>...                 list formats these files can become
  yuzu pick <file>...                    choose a format and convert
  yuzu doctor                            show which engines are installed
  yuzu --version

nothing is uploaded. subtitles, markdown, csv and zip work with no extra engines.
other formats use engines already on the machine (ffmpeg, imagemagick, pandoc, libreoffice, poppler).
"""

func fail(_ msg: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data(("yuzu: " + msg + "\n").utf8))
    exit(code)
}

func urls(_ args: ArraySlice<String>) -> [URL] {
    let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    return args.filter { $0 != "--" }.map { URL(fileURLWithPath: $0, relativeTo: cwd).standardizedFileURL }
}

/// How many files run at once. Matches the Mac job runner: office tools stay serial,
/// media is capped, images can run a few at a time.
func concurrency(for files: [URL]) -> Int {
    let kinds = Set(files.map(Kind.of))
    if kinds.contains(where: { [.document, .slides, .spreadsheet, .pdf].contains($0) }) { return 1 }
    if kinds.contains(where: { $0 == .video || $0 == .audio }) { return 2 }
    if kinds == [.image] { return 4 }
    return 2
}

/// Converts with a concurrency cap, printing one line per file. Results stay in input order.
func convertAll(_ files: [URL], to t: Target, runner: Runner) -> (ok: [URL], failed: [String]) {
    let board = ConvertBoard(count: files.count)
    let width = max(1, min(concurrency(for: files), files.count))
    let slots = DispatchSemaphore(value: width)
    let group = DispatchGroup()
    let pool = DispatchQueue(label: "yuzu.convert", attributes: .concurrent)
    for (i, f) in files.enumerated() {
        slots.wait()
        group.enter()
        pool.async {
            defer { slots.signal(); group.leave() }
            do {
                let out = try runner.convert(f, to: t)
                board.succeed(i, out)
                print("saved \(displayPath(out.path))")
            } catch {
                board.fail(i, "\(f.lastPathComponent): \(error)")
            }
        }
    }
    group.wait()
    return board.result()
}

final class ConvertBoard: @unchecked Sendable {
    private let lock = NSLock()
    private var outputs: [URL?]
    private var errors: [String?]

    init(count: Int) {
        outputs = Array(repeating: nil, count: count)
        errors = Array(repeating: nil, count: count)
    }

    func succeed(_ i: Int, _ url: URL) {
        lock.lock(); outputs[i] = url; lock.unlock()
    }

    func fail(_ i: Int, _ message: String) {
        lock.lock(); errors[i] = message; lock.unlock()
    }

    func result() -> (ok: [URL], failed: [String]) {
        lock.lock(); defer { lock.unlock() }
        return (outputs.compactMap { $0 }, errors.compactMap { $0 })
    }
}

func which(_ name: String) -> String? {
    let dirs = Tools.searchDirectories(env: ProcessInfo.processInfo.environment)
    return Tools.find(name, in: dirs)
}

func capture(_ tool: String, _ args: [String]) -> (Int32, String) {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return (-1, "") }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
}

func sharedReady(_ files: [URL], tools: Tools) -> [Target] {
    guard let first = files.first else { return [] }
    var common = Planner.readyTargets(for: first, tools: tools)
    for file in files.dropFirst() {
        let next = Set(Planner.readyTargets(for: file, tools: tools))
        common = common.filter(next.contains)
    }
    return common
}

func sharedBlocked(_ files: [URL], tools: Tools) -> [(Target, String)] {
    guard !files.isEmpty else { return [] }
    let ready = Set(sharedReady(files, tools: tools))
    var seen = Set<String>()
    var blocked: [(Target, String)] = []
    for file in files {
        for item in Planner.blockedTargets(for: file, tools: tools) where !ready.contains(item.0) {
            if seen.insert(item.0.cliName).inserted { blocked.append(item) }
        }
    }
    return blocked
}

func displayPath(_ path: String) -> String {
    #if os(Windows)
    return path.replacingOccurrences(of: "/", with: "\\")
    #else
    return path
    #endif
}

func notify(_ title: String, _ body: String) {
    if let n = which("notify-send") { _ = capture(n, ["-a", "Yuzu", title, body]) }
}

func doctorPath(_ name: String, tools: Tools) -> String? {
    if name == "magick" { return tools.imageMagick }
    #if os(Windows)
    if name == "zip" { return tools.path("zip") ?? tools.path("tar") }
    if name == "unzip" { return tools.path("unzip") ?? tools.path("tar") }
    #endif
    return tools.path(name)
}

func doctorNames() -> [String] {
    #if os(Windows)
    return ["ffmpeg", "magick", "pandoc", "soffice", "pdftoppm", "pdftotext", "tar", "zip", "unzip"]
    #else
    return ["ffmpeg", "magick", "convert", "rsvg-convert", "pandoc", "soffice", "pdftoppm", "pdftotext", "zip", "unzip", "tar"]
    #endif
}

func chooseFormat(title: String, list: [Target]) -> String? {
    #if os(Windows)
    print("convert \(title) to:")
    for (i, t) in list.enumerated() { print("  \(i + 1)) \(t.cliName)") }
    print("number, or empty to cancel: ", terminator: "")
    guard let line = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty else { return nil }
    if let n = Int(line), n >= 1, n <= list.count { return list[n - 1].cliName }
    return line
    #else
    if let z = which("zenity") {
        let (st, out) = capture(z, ["--list", "--title=Yuzu", "--text=convert \(title) to", "--column=format",
                                    "--height=420", "--width=280"] + list.map(\.cliName))
        if st == 0, !out.isEmpty { return out }
        return nil
    }
    if let k = which("kdialog") {
        let (st, out) = capture(k, ["--title", "Yuzu", "--radiolist", "convert \(title) to"] + list.flatMap { [$0.cliName, $0.cliName, "off"] })
        if st == 0, !out.isEmpty { return out }
        return nil
    }
    fail("pick needs zenity or kdialog; use yuzu convert instead")
    #endif
}

var args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { print(usage); exit(0) }

switch cmd {
case "--version", "-v", "version":
    print("yuzu \(version)")

case "-h", "--help", "help":
    print(usage)

case "doctor":
    let tools = Tools.detect()
    for name in doctorNames() {
        let found = doctorPath(name, tools: tools)
        if let p = found { print("ok       \(name)  \(displayPath(p))") }
        else { print("missing  \(name)" + (Tools.installHint[name].map { "  (\($0))" } ?? "")) }
    }
    #if !os(Windows)
    if let p = Tools.heicDecoder() { print("ok       heic  \(p)") }
    else { print("missing  heic  (\(Tools.installHint["heic"]!))") }
    if let p = Tools.avifEncoder() { print("ok       avif  \(p)") }
    else { print("missing  avif  (\(Tools.installHint["avif"]!))") }
    #endif
    print("")
    print("ready with no extra engines: subtitles, markdown to html or text, csv and tsv")
    #if os(Windows)
    print("windows can also convert the still images its codecs support, and pack or unpack zip and tar")
    if tools.imageMagick == nil {
        print("imagemagick is optional. install it for webp, avif, pdf, and image codecs Windows does not include")
    }
    #endif
    if tools.path("ffmpeg") == nil {
        print("ffmpeg is optional. install it for audio and video")
    }
    if tools.path("pandoc") == nil {
        print("pandoc is optional. install it for markdown, html, epub and other document conversions")
    }
    if tools.path("pdftotext") == nil || tools.path("pdftoppm") == nil {
        print("poppler is optional. install it to turn pdf pages into images or text")
    }
    if tools.office == nil {
        print("libreoffice is optional. install it for slides, spreadsheets, and pdf export from office files")
    }

case "targets":
    let files = urls(args.dropFirst())
    guard !files.isEmpty else { fail("targets needs at least one file") }
    let tools = Tools.detect()
    let ready = sharedReady(files, tools: tools)
    let blocked = sharedBlocked(files, tools: tools)
    if ready.isEmpty && blocked.isEmpty { fail("no shared formats for these files") }
    if !ready.isEmpty { print(ready.map(\.cliName).joined(separator: "\n")) }
    if !blocked.isEmpty {
        let note = blocked.map { "\($0.0.cliName) needs \($0.1)" }.joined(separator: ", ")
        FileHandle.standardError.write(Data(("not ready: " + note + ". Run yuzu doctor.\n").utf8))
    }
    if ready.isEmpty { exit(1) }

case "convert":
    guard let i = args.firstIndex(where: { $0 == "--to" || $0 == "-t" }), i + 1 < args.count else { fail("convert needs --to <format>") }
    guard let t = Target(cliName: args[i + 1]) else { fail("unknown format \(args[i + 1])") }
    args.removeSubrange(i...(i + 1))
    let files = urls(args.dropFirst())
    guard !files.isEmpty else { fail("convert needs at least one file") }
    let r = convertAll(files, to: t, runner: Runner())
    for f in r.failed { FileHandle.standardError.write(Data(("failed " + f + "\n").utf8)) }
    exit(r.failed.isEmpty ? 0 : 1)

case "pick":
    let files = urls(args.dropFirst())
    guard !files.isEmpty else { fail("pick needs at least one file") }
    let tools = Tools.detect()
    let list = sharedReady(files, tools: tools)
    let blocked = sharedBlocked(files, tools: tools)
    guard !list.isEmpty else {
        let why = blocked.isEmpty ? "no shared formats" : "no format is ready. " + blocked.map { "\($0.0.cliName) needs \($0.1)" }.joined(separator: ", ")
        notify("Yuzu", why)
        fail(why)
    }
    if !blocked.isEmpty {
        FileHandle.standardError.write(Data(("not ready: " + blocked.map { "\($0.0.cliName) needs \($0.1)" }.joined(separator: ", ") + "\n").utf8))
    }
    let title = files.count == 1 ? files[0].lastPathComponent : "\(files.count) files"
    let choice = chooseFormat(title: title, list: list)
    guard let c = choice, let t = Target(cliName: c) else { exit(0) }
    let r = convertAll(files, to: t, runner: Runner())
    if r.failed.isEmpty { notify("Saved", r.ok.count == 1 ? r.ok[0].lastPathComponent : "\(r.ok.count) files") }
    else { notify("Yuzu could not convert", r.failed.joined(separator: "\n")) }
    exit(r.failed.isEmpty ? 0 : 1)

default:
    fail("unknown command \(cmd)\n\n\(usage)", 2)
}
