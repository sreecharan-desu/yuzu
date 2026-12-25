import Foundation
import YuzuLinuxCore

let version = "\(YuzuVersion.marketing)-linux"
let usage = """
yuzu \(version), convert files and save the result next to the original.

usage:
  yuzu convert <file>... --to <format>   convert one or more files
  yuzu targets <file>...                 list formats the installed engines can make
  yuzu targets --all <file>...           list every format yuzu knows for these files
  yuzu pick <file>...                    choose a format in a dialog (zenity or kdialog)
  yuzu doctor                            show engines, and exit 1 if a conversion engine is missing
  yuzu --version

nothing is uploaded. engines (ffmpeg, imagemagick, pandoc, libreoffice, poppler) come from your system.
libreoffice is optional. office files and pdf export need writer, calc, and impress.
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
                print("saved \(out.path)")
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
    let dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        + ["/usr/local/bin", "/usr/bin", "/bin", "/snap/bin"]
    for d in dirs {
        let p = "\(d)/\(name)"
        if FileManager.default.isExecutableFile(atPath: p) { return p }
    }
    return nil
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

func notify(_ title: String, _ body: String) {
    if let n = which("notify-send") { _ = capture(n, ["-a", "Yuzu", title, body]) }
}

/// Pick is a desktop action, and a file-manager launch hides stderr. Show failures in a dialog as well as a notification.
func alert(_ title: String, _ body: String) {
    notify(title, body)
    let text = title + "\n" + body
    if let z = which("zenity") { _ = capture(z, ["--error", "--title=Yuzu", "--no-wrap", "--text", text]) }
    else if let k = which("kdialog") { _ = capture(k, ["--error", text]) }
}

var args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { print(usage); exit(0) }

switch cmd {
case "--version", "-v", "version":
    print("yuzu \(version)")

case "-h", "--help", "help":
    print(usage)

case "doctor":
    let items = Doctor.items()
    print(Doctor.render(items))
    exit(Doctor.complete(items) ? 0 : 1)

case "targets":
    var rest = Array(args.dropFirst())
    let showAll = rest.first == "--all"
    if showAll { rest.removeFirst() }
    let files = urls(rest[...])
    guard !files.isEmpty else { fail("targets needs at least one file") }
    let known = Catalog.targets(for: files)
    if known.isEmpty { fail("no shared formats for these files") }
    let list = showAll ? known : Catalog.readyTargets(for: files, tools: Tools.detect())
    if list.isEmpty { fail("no installed engine can convert these files; run yuzu doctor") }
    print(list.map(\.cliName).joined(separator: "\n"))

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
    let known = Catalog.targets(for: files)
    guard !known.isEmpty else { alert("Yuzu", "no shared formats for these files"); fail("no shared formats") }
    let list = Catalog.readyTargets(for: files, tools: Tools.detect())
    guard !list.isEmpty else {
        alert("Yuzu", "no installed engine can convert these files. run yuzu doctor")
        fail("no installed engine can convert these files; run yuzu doctor")
    }
    let title = files.count == 1 ? files[0].lastPathComponent : "\(files.count) files"
    var choice: String?
    if let z = which("zenity") {
        let (st, out) = capture(z, ["--list", "--title=Yuzu", "--text=convert \(title) to", "--column=format",
                                    "--height=420", "--width=280"] + list.map(\.cliName))
        if st == 0, !out.isEmpty { choice = out }
    } else if let k = which("kdialog") {
        let (st, out) = capture(k, ["--title", "Yuzu", "--radiolist", "convert \(title) to"] + list.flatMap { [$0.cliName, $0.cliName, "off"] })
        if st == 0, !out.isEmpty { choice = out }
    } else {
        fail("pick needs zenity or kdialog; use yuzu convert instead")
    }
    guard let c = choice, let t = Target(cliName: c) else { exit(0) }
    let r = convertAll(files, to: t, runner: Runner())
    for f in r.failed { FileHandle.standardError.write(Data(("failed " + f + "\n").utf8)) }
    if r.failed.isEmpty { notify("Saved", r.ok.count == 1 ? r.ok[0].lastPathComponent : "\(r.ok.count) files") }
    else { alert("Yuzu could not convert", r.failed.joined(separator: "\n")) }
    exit(r.failed.isEmpty ? 0 : 1)

default:
    fail("unknown command \(cmd)\n\n\(usage)", 2)
}
