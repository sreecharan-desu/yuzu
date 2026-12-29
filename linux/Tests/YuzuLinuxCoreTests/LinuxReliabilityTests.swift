import Foundation
import XCTest
@testable import YuzuLinuxCore

final class LinuxReliabilityTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("yuzu-rel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testPlannerDoesNotQuoteLibreOfficeFilterNames() {
        let tools = Tools(paths: ["soffice": "/usr/bin/soffice"])
        let scratch = dir!
        let pdf = Planner.plan(URL(fileURLWithPath: "/x/note.pdf"), to: .docx, dest: URL(fileURLWithPath: "/x/note.docx"), scratch: scratch, tools: tools)
        guard case .office(let cmd, _) = pdf else { return XCTFail("\(pdf)") }
        XCTAssertTrue(cmd.args.contains("docx:MS Word 2007 XML"), "\(cmd.args)")
        XCTAssertFalse(cmd.args.contains(where: { $0.contains("\"") }))
        XCTAssertTrue(cmd.args.contains("--infilter=writer_pdf_import"))

        let csv = Planner.plan(URL(fileURLWithPath: "/x/sheet.xlsx"), to: .csv, dest: URL(fileURLWithPath: "/x/sheet.csv"), scratch: scratch, tools: tools)
        guard case .office(let csvCmd, _) = csv else { return XCTFail("\(csv)") }
        XCTAssertTrue(csvCmd.args.contains("csv:Text - txt - csv (StarCalc):44,34,76"), "\(csvCmd.args)")
        XCTAssertFalse(csvCmd.args.contains(where: { $0.contains("\"") }))
    }

    func testOdpToPptxUsesExplicitImpressFilter() {
        let tools = Tools(paths: ["soffice": "/usr/bin/soffice"])
        let step = Planner.plan(URL(fileURLWithPath: "/x/slide.odp"), to: .pptx, dest: URL(fileURLWithPath: "/x/slide.pptx"), scratch: dir, tools: tools)
        guard case .office(let cmd, let produced) = step else { return XCTFail("\(step)") }
        XCTAssertTrue(cmd.args.contains("pptx:Impress MS PowerPoint 2007 XML"), "\(cmd.args)")
        XCTAssertFalse(cmd.args.contains("pptx"))
        XCTAssertEqual(produced.lastPathComponent, "slide.pptx")
    }

    func testDocToMarkdownUsesLibreOfficeThenPandoc() {
        let tools = Tools(paths: ["soffice": "/usr/bin/soffice", "pandoc": "/usr/bin/pandoc"])
        let step = Planner.plan(URL(fileURLWithPath: "/x/note.doc"), to: .md, dest: URL(fileURLWithPath: "/x/note.md"), scratch: dir, tools: tools)
        guard case .run(let cmds, _) = step else { return XCTFail("\(step)") }
        XCTAssertEqual(cmds.map(\.tool), ["/usr/bin/soffice", "/usr/bin/pandoc"])
        XCTAssertTrue(cmds[0].args.contains("html"))
        XCTAssertTrue(cmds[1].args.contains("gfm"))
    }

    func testEpubToPdfUsesPandocThenLibreOffice() {
        let tools = Tools(paths: ["soffice": "/usr/bin/soffice", "pandoc": "/usr/bin/pandoc"])
        let step = Planner.plan(URL(fileURLWithPath: "/x/note.epub"), to: .pdf, dest: URL(fileURLWithPath: "/x/note.pdf"), scratch: dir, tools: tools)
        guard case .staged(let prep, let office, _) = step else { return XCTFail("\(step)") }
        XCTAssertEqual(prep.first?.tool, "/usr/bin/pandoc")
        XCTAssertEqual(office.tool, "/usr/bin/soffice")
    }

    func testNoisyHelperDoesNotDeadlock() throws {
        let dest = dir.appendingPathComponent("out.bin")
        let runner = Runner(tools: Tools(paths: [:]))
        let finished = expectation(description: "helper finished")
        let tool: String
        let args: [String]
        #if os(Windows)
        guard let python = pythonExecutable() else { throw XCTSkip("python not installed") }
        let script = dir.appendingPathComponent("noisy.py")
        try """
        import sys
        sys.stderr.write("E"*200000)
        sys.stdout.write("O"*200000)
        open(sys.argv[1], "w", encoding="utf-8").write("ok")
        """.write(to: script, atomically: true, encoding: .utf8)
        tool = python
        args = [script.path, dest.path]
        #else
        let script = dir.appendingPathComponent("noisy.sh")
        try """
        #!/bin/sh
        python3 -c 'import sys; sys.stderr.write("E"*200000); sys.stdout.write("O"*200000)'
        dest=""
        for dest; do :; done
        printf 'ok' > "$dest"
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        tool = script.path
        args = [dest.path]
        #endif
        DispatchQueue.global().async {
            do {
                try runner.run(Command(tool, args))
                finished.fulfill()
            } catch {
                XCTFail("\(error)")
                finished.fulfill()
            }
        }
        wait(for: [finished], timeout: 8)
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "ok")
    }

    func testOutputSymlinkIsNotFollowed() throws {
        let src = dir.appendingPathComponent("talk.srt")
        try "1\n00:00:01,000 --> 00:00:02,000\nhi\n".write(to: src, atomically: true, encoding: .utf8)
        let outside = dir.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let escaped = outside.appendingPathComponent("escaped.vtt")
        let link = dir.appendingPathComponent("talk.vtt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: escaped)
        let out = try Runner(tools: Tools(paths: [:])).convert(src, to: .vtt)
        XCTAssertFalse(OutputNamer.isSymlink(out))
        XCTAssertNotEqual(out.lastPathComponent, "talk.vtt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: escaped.path))
        XCTAssertTrue(OutputNamer.isSymlink(link))
    }

    func testImageConversionDoesNotFollowOutputSymlink() throws {
        let tools = Tools.detect()
        guard tools.imageMagick != nil else { throw XCTSkip("imagemagick not installed") }
        let src = dir.appendingPathComponent("pic.png")
        let im = tools.imageMagick!
        let make = Process()
        make.executableURL = URL(fileURLWithPath: im)
        make.arguments = ["-size", "8x8", "xc:red", src.path]
        try make.run(); make.waitUntilExit()
        let outside = dir.appendingPathComponent("outside.jpg")
        let link = dir.appendingPathComponent("pic.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let out = try Runner(tools: tools).convert(src, to: .jpg)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertTrue(OutputNamer.isSymlink(link))
        XCTAssertEqual(out.pathExtension, "jpg")
        XCTAssertTrue(FormatCheck.matches(out, target: .jpg))
    }

    func testUnwritableFolderFailsInsteadOfHanging() throws {
        #if os(Windows)
        throw XCTSkip("folder permissions work differently on Windows")
        #else
        guard getuid() != 0 else { throw XCTSkip("root can write to read-only folders") }
        let locked = dir.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let src = locked.appendingPathComponent("talk.srt")
        try "1\n00:00:01,000 --> 00:00:02,000\nhi\n".write(to: src, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        // Before the fix the name search spun forever here, so run it on a worker and give it a deadline.
        let finished = DispatchSemaphore(value: 0)
        let outcome = OutcomeBox()
        DispatchQueue.global().async {
            do { outcome.value = .success(try Runner(tools: Tools(paths: [:])).convert(src, to: .vtt)) }
            catch { outcome.value = .failure(error) }
            finished.signal()
        }
        guard finished.wait(timeout: .now() + 10) == .success else {
            return XCTFail("converting into a read-only folder did not finish")
        }
        guard case .failure(let error) = outcome.value else { return XCTFail("expected an error, got \(String(describing: outcome.value))") }
        XCTAssertTrue("\(error)".contains("read-only"), "\(error)")
        let preview = Planner.preview([src], to: .vtt, tools: Tools(paths: [:]))
        guard case .failure(let previewError) = preview.first else { return XCTFail("dry run accepted a read-only folder") }
        XCTAssertTrue(previewError.description.contains("read-only"), previewError.description)
        let left = try FileManager.default.contentsOfDirectory(atPath: locked.path)
        XCTAssertEqual(left, ["talk.srt"])
        #endif
    }

    func testSidecarReservationSurvivesASecondLookup() throws {
        let src = dir.appendingPathComponent("race.srt")
        try Data("x".utf8).write(to: src)
        let first = OutputNamer.destination(for: src, ext: "vtt")
        let second = OutputNamer.destination(for: src, ext: "vtt")
        XCTAssertEqual(first.lastPathComponent, "race.vtt")
        XCTAssertEqual(second.lastPathComponent, "race 2.vtt")
        OutputNamer.release(first)
        OutputNamer.release(second)
    }

    func testArchiveMemberDotDotIsRejected() {
        XCTAssertNotNil(ArchiveSafety.unsafeReason(member: "../outside.txt"))
        XCTAssertNotNil(ArchiveSafety.unsafeReason(member: "/tmp/abs.txt"))
        XCTAssertNotNil(ArchiveSafety.unsafeReason(member: #"C:\Windows\abs.txt"#))
        XCTAssertNotNil(ArchiveSafety.unsafeReason(member: #"..\outside.txt"#))
        XCTAssertNil(ArchiveSafety.unsafeReason(member: "ok.txt"))
        XCTAssertNil(ArchiveSafety.unsafeReason(member: "folder/ok.txt"))
    }

    func testExtractRejectsZipSlip() throws {
        let tools = Tools.detect()
        guard tools.zipReader != nil, tools.zipWriter != nil else { throw XCTSkip("no zip tool installed") }
        guard let python = pythonExecutable() else { throw XCTSkip("python not installed") }
        let zip = dir.appendingPathComponent("slip.zip")
        let maker = """
        import zipfile
        with zipfile.ZipFile(r'''\(zip.path)''', 'w') as z:
            z.writestr('../outside.txt', 'pwned')
            z.writestr('ok.txt', 'ok')
        """
        let py = Process()
        py.executableURL = URL(fileURLWithPath: python)
        py.arguments = ["-c", maker]
        try py.run(); py.waitUntilExit()
        XCTAssertThrowsError(try Runner(tools: tools).convert(zip, to: .extract))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("outside.txt").path))
    }

    func testPackAndExtractAcceptDashNames() throws {
        let tools = Tools.detect()
        guard tools.zipReader != nil, tools.zipWriter != nil else { throw XCTSkip("no zip tool installed") }
        let folder = dir.appendingPathComponent("-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "hi".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let packed = try Runner(tools: tools).convert(folder, to: .zip)
        XCTAssertTrue(packed.lastPathComponent.hasPrefix("-folder"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: packed.path))

        let dashZip = dir.appendingPathComponent("-dash.zip")
        try FileManager.default.copyItem(at: packed, to: dashZip)
        let extracted = try Runner(tools: tools).convert(dashZip, to: .extract)
        XCTAssertTrue(FileManager.default.fileExists(atPath: extracted.appendingPathComponent("-folder/a.txt").path)
                      || FileManager.default.fileExists(atPath: extracted.appendingPathComponent("a.txt").path))
    }

    func testAvifConversionFailsOrWritesRealAvif() throws {
        let tools = Tools.detect()
        guard let im = tools.imageMagick else { throw XCTSkip("imagemagick not installed") }
        let src = dir.appendingPathComponent("photo.png")
        let make = Process()
        make.executableURL = URL(fileURLWithPath: im)
        make.arguments = ["-size", "8x8", "xc:blue", src.path]
        try make.run(); make.waitUntilExit()
        do {
            let out = try Runner(tools: tools).convert(src, to: .avif)
            XCTAssertTrue(FormatCheck.matches(out, target: .avif), FormatCheck.describe(out))
        } catch {
            let leftover = dir.appendingPathComponent("photo.avif")
            if FileManager.default.fileExists(atPath: leftover.path) {
                XCTAssertFalse(FormatCheck.describe(leftover) == "png", "mislabeled png left behind")
            }
        }
    }

    func testDoctorTreatsConvertAsImageMagick() {
        #if os(Windows)
        let systemConvert = #"C:\Windows\System32\convert.exe"#
        XCTAssertNil(Tools(paths: ["convert": systemConvert]).imageMagick)
        let detected = Tools.detect()
        if let convert = detected.path("convert") {
            XCTAssertFalse(convert.lowercased().contains(#"\windows\system32\convert.exe"#), convert)
        }
        #else
        let tools = Tools(paths: ["convert": "/usr/bin/convert"])
        XCTAssertEqual(tools.imageMagick, "/usr/bin/convert")
        XCTAssertNil(tools.path("magick"))
        #endif
    }

    func testSvgConversionWritesPng() throws {
        let tools = Tools.detect()
        guard tools.path("rsvg-convert") != nil, tools.imageMagick != nil else { throw XCTSkip("rsvg-convert or imagemagick not installed") }
        let src = dir.appendingPathComponent("drawing.svg")
        try """
        <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><rect width="16" height="16" fill="#dc5028"/></svg>
        """.write(to: src, atomically: true, encoding: .utf8)
        let png = try Runner(tools: tools).convert(src, to: .png)
        XCTAssertTrue(FormatCheck.matches(png, target: .png), FormatCheck.describe(png))
        let jpg = try Runner(tools: tools).convert(src, to: .jpg)
        XCTAssertTrue(FormatCheck.matches(jpg, target: .jpg), FormatCheck.describe(jpg))
    }
}

func pythonExecutable() -> String? {
    let dirs = Tools.searchDirectories(env: ProcessInfo.processInfo.environment)
    return Tools.find("python3", in: dirs) ?? Tools.find("python", in: dirs)
}

private final class OutcomeBox: @unchecked Sendable {
    var value: Result<URL, Error>?
}
