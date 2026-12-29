import Foundation
import YuzuLinuxCore

#if os(Windows)
let platform = "windows"
#else
let platform = "linux"
#endif
let version = "\(YuzuVersion.marketing)-\(platform)"
#if os(Windows)
let builtIn = "subtitles, markdown, csv and zip work with no extra engines."
#else
let builtIn = "subtitles, markdown and csv work with no extra engines. zip uses zip and unzip."
#endif
let usage = """
yuzu \(version), convert files and save the result next to the original.

usage:
  yuzu convert <file>... --to <format>   convert one or more files
  yuzu convert --dry-run <file>... --to <format>   preview output paths without writing
  yuzu targets <file>...                 list formats the installed engines can make
  yuzu targets --all <file>...           list every format yuzu knows for these files
  yuzu targets --explain <file>...       show readiness and missing engines per format
  yuzu pick <file>...                    choose a format and convert
  yuzu doctor                            show engines, and exit 1 if a conversion engine is missing
  yuzu --version

nothing is uploaded. \(builtIn)
other formats use engines already on the machine (ffmpeg, imagemagick, pandoc, libreoffice, poppler).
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
                print("saved \(displayPath(out.path))")
            } catch {
                board.fail(i, "\(displayPath(f.path)): \(error)")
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

/// Pick is a desktop action, and a file-manager launch hides stderr. Show failures in a dialog as well as a notification.
func alert(_ title: String, _ body: String) {
    notify(title, body)
    let text = title + "\n" + body
    #if os(Windows)
    return
    #else
    if let z = which("zenity") { _ = capture(z, ["--error", "--title=Yuzu", "--no-wrap", "--text", text]) }
    else if let k = which("kdialog") { _ = capture(k, ["--error", text]) }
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
    let items = Doctor.items()
    print(Doctor.render(items))
    #if os(Windows)
    print("ready with no extra engines: subtitles, markdown to html or text, csv and tsv")
    print("windows can also convert the still images its codecs support, and pack or unpack zip and tar")
    #endif
    exit(Doctor.complete(items) ? 0 : 1)

case "targets":
    var rest = Array(args.dropFirst())
    let showAll = rest.first == "--all"
    let explain = rest.first == "--explain"
    if showAll || explain { rest.removeFirst() }
    let files = urls(rest[...])
    guard !files.isEmpty else { fail("targets needs at least one file") }
    let known = Catalog.targets(for: files)
    if known.isEmpty { fail("no shared formats for these files") }
    let tools = Tools.detect()
    if explain {
        var reasons: [Target: Set<String>] = [:]
        let scratch = FileManager.default.temporaryDirectory
        for target in known {
            let dest = scratch.appendingPathComponent("yuzu-plan." + target.ext)
            for file in files {
                switch Planner.plan(file, to: target, dest: dest, scratch: scratch, tools: tools) {
                case .missing(let name): reasons[target, default: []].insert(PlanError.missingTool(name).description)
                case .unsupported(let why): reasons[target, default: []].insert(why)
                default: break
                }
            }
            let status = reasons[target]?.sorted().joined(separator: " / ") ?? "ready"
            print("\(target.cliName)\t\(status)")
        }
        exit(0)
    }
    let list = showAll ? known : Catalog.readyTargets(for: files, tools: tools)
    if list.isEmpty { fail("no installed engine can convert these files; run yuzu doctor") }
    print(list.map(\.cliName).joined(separator: "\n"))

case "convert":
    let previews = args.prefix { $0 != "--" }.indices.filter { args[$0] == "--dry-run" }
    let dryRun = !previews.isEmpty
    for index in previews.reversed() { args.remove(at: index) }
    let options = args.prefix { $0 != "--" }
    let formats = options.indices.filter { args[$0] == "--to" || args[$0] == "-t" }
    guard formats.count <= 1 else { fail("choose one output format with --to") }
    guard let i = formats.first, i + 1 < options.count else { fail("convert needs --to <format>") }
    guard let t = Target(cliName: args[i + 1]) else { fail("unknown format \(args[i + 1])") }
    args.removeSubrange(i...(i + 1))
    if let unknown = args.prefix(while: { $0 != "--" }).first(where: { $0.hasPrefix("--") }) {
        fail("unknown option \(unknown). Use -- before filenames starting with --")
    }
    let files = urls(args.dropFirst())
    guard !files.isEmpty else { fail("convert needs at least one file") }
    if dryRun {
        let results = Planner.preview(files, to: t, tools: Tools.detect())
        var failures = 0
        for (src, result) in zip(files, results) {
            switch result {
            case .success(let dest): print("\(displayPath(src.path)) -> \(displayPath(dest.path))")
            case .failure(let error):
                failures += 1
                FileHandle.standardError.write(Data(("failed \(displayPath(src.path)): \(error)\n").utf8))
            }
        }
        exit(failures == 0 ? 0 : 1)
    }
    let r = convertAll(files, to: t, runner: Runner())
    for f in r.failed { FileHandle.standardError.write(Data(("failed " + f + "\n").utf8)) }
    if files.count > 1 {
        let summary = "\(r.ok.count) saved, \(r.failed.count) failed\n"
        FileHandle.standardError.write(Data(summary.utf8))
    }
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
    let choice = chooseFormat(title: title, list: list)
    guard let c = choice, let t = Target(cliName: c) else { exit(0) }
    let r = convertAll(files, to: t, runner: Runner())
    for f in r.failed { FileHandle.standardError.write(Data(("failed " + f + "\n").utf8)) }
    if r.failed.isEmpty { notify("Saved", r.ok.count == 1 ? r.ok[0].lastPathComponent : "\(r.ok.count) files") }
    else { alert("Yuzu could not convert", r.failed.joined(separator: "\n")) }
    exit(r.failed.isEmpty ? 0 : 1)

default:
    fail("unknown command \(cmd)\n\n\(usage)", 2)
}
