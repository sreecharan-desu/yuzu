import Foundation
import XCTest
@testable import YuzuLinuxCore

final class CatalogTests: XCTestCase {
    func testKinds() {
        XCTAssertEqual(Kind.of(ext: "jpeg"), .image)
        XCTAssertEqual(Kind.of(ext: "mkv"), .video)
        XCTAssertEqual(Kind.of(ext: "flac"), .audio)
        XCTAssertEqual(Kind.of(ext: "pdf"), .pdf)
        XCTAssertEqual(Kind.of(ext: "md"), .document)
        XCTAssertEqual(Kind.of(ext: "pptx"), .slides)
        XCTAssertEqual(Kind.of(ext: "csv"), .spreadsheet)
        XCTAssertEqual(Kind.of(ext: "vtt"), .subtitle)
        XCTAssertEqual(Kind.of(ext: "tgz"), .archive)
        XCTAssertEqual(Kind.of(ext: "xyz"), .other)
    }

    func testTargetsHideSameFormat() {
        XCTAssertFalse(Catalog.targets(for: .image, sourceExt: "jpeg").contains(.jpg))
        XCTAssertFalse(Catalog.targets(for: .audio, sourceExt: "aif").contains(.aiff))
        XCTAssertFalse(Catalog.targets(for: .archive, sourceExt: "tar.gz").contains(.tgz))
        XCTAssertTrue(Catalog.targets(for: .slides, sourceExt: "ppt").contains(.pptx))
        XCTAssertEqual(Catalog.targets(for: .other, sourceExt: "xyz"), [])
    }

    func testMixedBatchTargets() {
        let files = ["notes.md", "talk.srt"].map { URL(fileURLWithPath: $0) }
        XCTAssertEqual(Catalog.targets(for: files), [.txt])
        XCTAssertEqual(Catalog.readyTargets(for: files, tools: .detect()), [.txt])
    }

    func testSharedTargets() {
        let a = URL(fileURLWithPath: "/tmp/a.png"), b = URL(fileURLWithPath: "/tmp/b.jpg")
        let both = Catalog.targets(for: [a, b])
        XCTAssertFalse(both.contains(.png))
        XCTAssertFalse(both.contains(.jpg))
        XCTAssertTrue(both.contains(.webp))
        XCTAssertEqual(Catalog.targets(for: [a, URL(fileURLWithPath: "/tmp/c.mp3")]), [])
    }

    func testCliNames() {
        XCTAssertEqual(Target(cliName: "JPEG"), .jpg)
        XCTAssertEqual(Target(cliName: "png-pages"), .pngPages)
        XCTAssertEqual(Target(cliName: "tar.gz"), .tgz)
        XCTAssertNil(Target(cliName: "pages"))
        for t in Target.allCases { XCTAssertEqual(Target(cliName: t.cliName), t) }
    }
}

final class SubtitleTests: XCTestCase {
    let srt = "1\r\n00:00:01,500 --> 00:00:03,000\r\nhello\r\n\r\n2\r\n00:01:02,000 --> 00:01:04,250\r\n<i>two</i>\r\nlines\r\n"

    func testParse() {
        let cues = Subtitles.parse(srt)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0], .init(start: 1.5, end: 3, text: "hello"))
        XCTAssertEqual(cues[1].start, 62)
        XCTAssertEqual(cues[1].text, "<i>two</i>\nlines")
    }

    func testRoundTrip() {
        let vtt = Subtitles.render(Subtitles.parse(srt), as: .vtt)!
        XCTAssertTrue(vtt.hasPrefix("WEBVTT\n\n00:00:01.500 --> 00:00:03.000\nhello\n"))
        let back = Subtitles.render(Subtitles.parse(vtt), as: .srt)!
        XCTAssertEqual(Subtitles.parse(back), Subtitles.parse(srt))
        XCTAssertEqual(Subtitles.render(Subtitles.parse(srt), as: .txt), "hello\ntwo\nlines\n")
    }

    func testStamp() {
        XCTAssertEqual(Subtitles.stamp(3725.042, ","), "01:02:05,042")
        XCTAssertEqual(Subtitles.seconds("02:05.5"), 125.5)
        XCTAssertNil(Subtitles.seconds("nope"))
    }
}

final class PlannerTests: XCTestCase {
    let tools = Tools(paths: ["ffmpeg": "/usr/bin/ffmpeg", "magick": "/usr/bin/magick", "convert": "/usr/bin/convert", "rsvg-convert": "/usr/bin/rsvg-convert", "pandoc": "/usr/bin/pandoc",
                              "tar": "/usr/bin/tar", "zip": "/usr/bin/zip", "unzip": "/usr/bin/unzip"])
    let scratch = URL(fileURLWithPath: "/tmp/scratch")

    func testImageUsesImageMagickAndFlattensJpeg() {
        let s = Planner.plan(URL(fileURLWithPath: "/x/a.png"), to: .jpg, dest: URL(fileURLWithPath: "/x/a.jpg"), scratch: scratch, tools: tools)
        guard case .run(let cmds, _) = s else { return XCTFail("\(s)") }
        XCTAssertEqual(cmds[0].tool, "/usr/bin/magick")
        XCTAssertTrue(cmds[0].args.contains("remove"))
        XCTAssertEqual(cmds[0].args.last, "jpg:" + Platform.imageMagickPath("/x/a.jpg"))
    }

    func testSvgUsesRsvgConvert() {
        let png = Planner.plan(URL(fileURLWithPath: "/x/a.svg"), to: .png, dest: URL(fileURLWithPath: "/x/a.png"), scratch: scratch, tools: tools)
        guard case .run(let pngCmds, _) = png else { return XCTFail("\(png)") }
        XCTAssertEqual(pngCmds.map(\.tool), ["/usr/bin/rsvg-convert"])
        XCTAssertEqual(pngCmds[0].args, ["-o", "/x/a.png", "/x/a.svg"])

        let jpg = Planner.plan(URL(fileURLWithPath: "/x/a.svg"), to: .jpg, dest: URL(fileURLWithPath: "/x/a.jpg"), scratch: scratch, tools: tools)
        guard case .run(let jpgCmds, _) = jpg else { return XCTFail("\(jpg)") }
        XCTAssertEqual(jpgCmds.map(\.tool), ["/usr/bin/rsvg-convert", "/usr/bin/magick"])
        XCTAssertEqual(jpgCmds[0].args.last, "/x/a.svg")
        XCTAssertEqual(jpgCmds[1].args.last, "jpg:" + Platform.imageMagickPath("/x/a.jpg"))
    }

    func testSvgNeedsRsvgConvert() {
        // Windows ignores convert.exe, so the planner only reaches the SVG helper when magick is present.
        #if os(Windows)
        let noSvg = Tools(paths: ["magick": #"C:\Program Files\ImageMagick\magick.exe"#])
        #else
        let noSvg = Tools(paths: ["convert": "/usr/bin/convert"])
        #endif
        XCTAssertEqual(Planner.plan(URL(fileURLWithPath: "/x/a.svg"), to: .png, dest: URL(fileURLWithPath: "/x/a.png"), scratch: scratch, tools: noSvg), .missing("rsvg-convert"))
    }

    func testMissingTool() {
        let s = Planner.plan(URL(fileURLWithPath: "/x/a.mp4"), to: .mp3, dest: URL(fileURLWithPath: "/x/a.mp3"), scratch: scratch, tools: Tools(paths: [:]))
        XCTAssertEqual(s, .missing("ffmpeg"))
        XCTAssertEqual(Planner.plan(URL(fileURLWithPath: "/x/a.pptx"), to: .pdf, dest: URL(fileURLWithPath: "/x/a.pdf"), scratch: scratch, tools: tools), .missing("soffice"))
    }

    func testReadyTargetsSkipFormatsThatNeedMissingEngines() {
        let none = Tools(paths: [:])
        let srt = URL(fileURLWithPath: "/x/talk.srt")
        XCTAssertEqual(Set(Planner.readyTargets(for: srt, tools: none)), Set([.vtt, .txt]))
        let deck = URL(fileURLWithPath: "/x/deck.pptx")
        XCTAssertTrue(Planner.readyTargets(for: deck, tools: none).isEmpty)
        XCTAssertTrue(Planner.blockedTargets(for: deck, tools: none).contains(where: { $0.0 == .pdf && $0.1 == "soffice" }))
        let md = URL(fileURLWithPath: "/x/notes.md")
        XCTAssertTrue(Planner.readyTargets(for: md, tools: none).contains(.html))
        XCTAssertFalse(Planner.readyTargets(for: md, tools: none).contains(.pdf))
        #if os(Windows)
        let png = URL(fileURLWithPath: "/x/photo.png")
        let ready = Planner.readyTargets(for: png, tools: none)
        XCTAssertTrue(ready.contains(.jpg))
        XCTAssertFalse(ready.contains(.png))
        XCTAssertFalse(ready.contains(.pdf))
        XCTAssertEqual(ready.contains(.webp), WindowsImaging.canConvert(png, to: .webp))
        let ffmpegOnly = Tools(paths: ["ffmpeg": #"C:\ffmpeg\ffmpeg.exe"#])
        XCTAssertEqual(Planner.plan(png, to: .jpg, dest: URL(fileURLWithPath: "/x/photo.jpg"), scratch: scratch, tools: ffmpegOnly), .native(.jpg))
        #else
        let png = URL(fileURLWithPath: "/x/photo.png")
        let ffmpegOnly = Tools(paths: ["ffmpeg": "/usr/bin/ffmpeg"])
        XCTAssertTrue(Planner.readyTargets(for: png, tools: ffmpegOnly).contains(.jpg))
        XCTAssertFalse(Planner.readyTargets(for: png, tools: none).contains(.jpg))
        #endif
    }

    func testMissingOfficeNamesTheInstaller() {
        let message = PlanError.missingTool("soffice").description
        XCTAssertTrue(message.contains("soffice"))
        XCTAssertTrue(message.contains("yuzu doctor"))
        #if os(Windows)
        XCTAssertTrue(message.contains("winget install TheDocumentFoundation.LibreOffice"))
        #endif
    }

    func testWindowsImagingConvertsPngToJpegWithoutImageMagick() throws {
        #if os(Windows)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yuzu-wic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("photo.png")
        try Self.opaquePNG.write(to: src)
        let dest = dir.appendingPathComponent("photo.jpg")
        try WindowsImaging.convert(src, to: .jpg, dest: dest)
        XCTAssertTrue(FormatCheck.matches(dest, target: .jpg))
        let png = dir.appendingPathComponent("back.png")
        try WindowsImaging.convert(dest, to: .png, dest: png)
        XCTAssertTrue(FormatCheck.matches(png, target: .png))
        for target in [Target.bmp, .gif, .tiff] {
            let out = dir.appendingPathComponent("photo.\(target.ext)")
            try WindowsImaging.convert(src, to: target, dest: out)
            XCTAssertTrue(FormatCheck.matches(out, target: target), target.cliName)
        }
        #endif
    }

    /// 1x1 opaque PNG. Lets the Windows image tests run when ImageMagick is not installed.
    static let opaquePNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP438DwHwAGgAJ/zxIJ8QAAAABJRU5ErkJggg==")!
    /// 2x1 PNG: opaque red, then a fully transparent pixel.
    static let alphaPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAD0lEQVR42mP4z8AARAwMAAz8Af/lhqjSAAAAAElFTkSuQmCC")!

    func testNativePaths() {
        XCTAssertEqual(Planner.plan(URL(fileURLWithPath: "/x/a.srt"), to: .vtt, dest: URL(fileURLWithPath: "/x/a.vtt"), scratch: scratch, tools: tools), .native(.vtt))
        XCTAssertEqual(Planner.plan(URL(fileURLWithPath: "/x/a.md"), to: .html, dest: URL(fileURLWithPath: "/x/a.html"), scratch: scratch, tools: tools), .native(.html))
        XCTAssertEqual(Planner.plan(URL(fileURLWithPath: "/x/a.csv"), to: .tsv, dest: URL(fileURLWithPath: "/x/a.tsv"), scratch: scratch, tools: tools), .native(.tsv))
    }

    func testUnsupported() {
        if case .unsupported = Planner.plan(URL(fileURLWithPath: "/x/a.mp3"), to: .docx, dest: URL(fileURLWithPath: "/x/a.docx"), scratch: scratch, tools: tools) {} else { XCTFail() }
    }
}

final class NativeTests: XCTestCase {
    func testCSVToTSVKeepsQuotedCommas() {
        let out = Native.swapDelimiter("name,note\n\"a, b\",\"say \"\"hi\"\"\"\n", from: ",", to: "\t")
        XCTAssertEqual(out, "name\tnote\na, b\t\"say \"\"hi\"\"\"\n")
        XCTAssertEqual(Native.parseRows(out, delimiter: "\t")[1], ["a, b", "say \"hi\""])
    }

    func testSharedMarkdown() {
        XCTAssertEqual(Markdown.toHTML("# hi\n\nsome **bold** and `code`"), "<h1>hi</h1>\n<p>some <strong>bold</strong> and <code>code</code></p>")
    }

    func testSharedOutputNamerNeverOverwrites() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yuzu-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("photo.png")
        try Data().write(to: src)
        try Data().write(to: dir.appendingPathComponent("photo.jpg"))
        XCTAssertEqual(OutputNamer.destination(for: src, ext: "jpg").lastPathComponent, "photo 2.jpg")
        XCTAssertEqual(OutputNamer.destination(for: src, ext: "jpg").lastPathComponent, "photo 3.jpg")
        XCTAssertEqual(OutputNamer.destination(for: src, ext: "png").lastPathComponent, "photo 2.png")
    }

    func testVersionMatchesProjectFile() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let yml = try String(contentsOf: root.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(yml.contains("MARKETING_VERSION: \"\(YuzuVersion.marketing)\""), yml)
    }
}

final class RunnerTests: XCTestCase {
    func testEndToEndNativeSubtitle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yuzu-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("talk.srt")
        try "1\n00:00:00,000 --> 00:00:01,000\nhi\n".write(to: src, atomically: true, encoding: .utf8)
        let out = try Runner(tools: Tools(paths: [:])).convert(src, to: .vtt)
        XCTAssertEqual(out.lastPathComponent, "talk.vtt")
        XCTAssertEqual(try String(contentsOf: out, encoding: .utf8), "WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nhi\n")
    }

    func testWindowsStockMachineConvertsImagesAndNamesMissingOffice() throws {
        #if os(Windows)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yuzu-stock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tar = #"C:\Windows\System32\tar.exe"#
        let runner = Runner(tools: Tools(paths: ["tar": tar]))

        let png = dir.appendingPathComponent("photo.png")
        try PlannerTests.opaquePNG.write(to: png)
        let jpg = try runner.convert(png, to: .jpg)
        XCTAssertEqual(jpg.lastPathComponent, "photo.jpg")
        XCTAssertTrue(FormatCheck.matches(jpg, target: .jpg))

        let again = try runner.convert(png, to: .jpg)
        XCTAssertEqual(again.lastPathComponent, "photo 2.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: jpg.path))

        let alpha = dir.appendingPathComponent("fade.png")
        try PlannerTests.alphaPNG.write(to: alpha)
        let flatBmp = try runner.convert(alpha, to: .bmp)
        let pixels = try Self.bmpPixels(flatBmp)
        XCTAssertEqual(pixels.count, 2)
        XCTAssertGreaterThan(pixels[1].r, 240)
        XCTAssertGreaterThan(pixels[1].g, 240)
        XCTAssertGreaterThan(pixels[1].b, 240)
        let flat = try runner.convert(alpha, to: .jpg)
        XCTAssertTrue(FormatCheck.matches(flat, target: .jpg))

        let deck = dir.appendingPathComponent("deck.pptx")
        try Data("not a deck".utf8).write(to: deck)
        XCTAssertThrowsError(try runner.convert(deck, to: .pdf)) { error in
            let text = "\(error)"
            XCTAssertTrue(text.contains("soffice"), text)
            XCTAssertTrue(text.contains("winget install TheDocumentFoundation.LibreOffice"), text)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("deck.pdf").path))

        let bad = dir.appendingPathComponent("broken.png")
        try Data("not an image".utf8).write(to: bad)
        XCTAssertThrowsError(try runner.convert(bad, to: .jpg))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("broken.jpg").path))

        let group = DispatchGroup()
        let results = ResultBox()
        for i in 0..<6 {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                let src = dir.appendingPathComponent("shot-\(i).png")
                do {
                    try PlannerTests.opaquePNG.write(to: src)
                    let out = try runner.convert(src, to: .bmp)
                    results.add(FormatCheck.matches(out, target: .bmp))
                } catch {
                    results.add(false)
                }
            }
        }
        group.wait()
        XCTAssertEqual(results.ok, 6)
        #endif
    }

    func testLinuxZipNeedsInfoZipNotGnuTar() throws {
        #if os(Windows)
        throw XCTSkip("Windows tar is bsdtar, which handles zip")
        #else
        // GNU tar can't write or read zip. With only tar installed, zip must show as missing, not ready.
        let tools = Tools(paths: ["tar": "/usr/bin/tar"])
        let scratch = FileManager.default.temporaryDirectory
        let folder = scratch.appendingPathComponent("yuzu-zipcheck-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        XCTAssertEqual(Planner.plan(folder, to: .zip, dest: URL(fileURLWithPath: "/x/f.zip"), scratch: scratch, tools: tools), .missing("zip"))
        XCTAssertFalse(Planner.readyTargets(for: folder, tools: tools).contains(.zip))
        XCTAssertTrue(Planner.readyTargets(for: folder, tools: tools).contains(.tgz))

        let zip = URL(fileURLWithPath: "/x/a.zip")
        XCTAssertEqual(Planner.plan(zip, to: .extract, dest: URL(fileURLWithPath: "/x/a contents"), scratch: scratch, tools: tools), .missing("unzip"))
        XCTAssertEqual(Planner.plan(zip, to: .tgz, dest: URL(fileURLWithPath: "/x/a.tar.gz"), scratch: scratch, tools: tools), .missing("unzip"))
        XCTAssertNil(tools.zipReader)
        XCTAssertNil(tools.zipWriter)
        #endif
    }

    func testFolderToZip() throws {
        let tools = Tools.detect()
        guard tools.zipWriter != nil else { throw XCTSkip("zip not installed") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yuzu-zip-\(UUID().uuidString)")
        let folder = dir.appendingPathComponent("stuff", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "a".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let out = try Runner(tools: tools).convert(folder, to: .zip)
        XCTAssertEqual(out.lastPathComponent, "stuff.zip")
    }

    static func bmpPixels(_ url: URL) throws -> [(r: Int, g: Int, b: Int)] {
        let data = try Data(contentsOf: url)
        guard data.count > 54, data.starts(with: Array("BM".utf8)) else {
            throw NSError(domain: "bmp", code: 1)
        }
        let offset = Int(data[10]) | Int(data[11]) << 8 | Int(data[12]) << 16 | Int(data[13]) << 24
        let width = Int(data[18]) | Int(data[19]) << 8 | Int(data[20]) << 16 | Int(data[21]) << 24
        let bpp = Int(data[28]) | Int(data[29]) << 8
        let bytes = max(bpp / 8, 3)
        let stride = ((width * bytes + 3) / 4) * 4
        var pixels: [(r: Int, g: Int, b: Int)] = []
        for x in 0..<width {
            let i = offset + x * bytes
            guard i + 2 < data.count else { throw NSError(domain: "bmp", code: 2, userInfo: ["bpp": bpp, "stride": stride, "offset": offset, "count": data.count]) }
            pixels.append((Int(data[i + 2]), Int(data[i + 1]), Int(data[i])))
        }
        return pixels
    }
}

final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var passed = 0
    func add(_ ok: Bool) {
        lock.lock(); if ok { passed += 1 }; lock.unlock()
    }
    var ok: Int {
        lock.lock(); defer { lock.unlock() }
        return passed
    }
}
