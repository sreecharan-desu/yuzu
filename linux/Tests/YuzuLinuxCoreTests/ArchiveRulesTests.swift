import Foundation
import XCTest
@testable import YuzuLinuxCore

final class ArchiveRulesTests: XCTestCase {
    private typealias Entry = ArchiveRules.Entry

    private func file(_ name: String, size: Int64 = 1) -> Entry { Entry(name: name, kind: .file, size: size, linkTarget: nil) }
    private func link(_ name: String, _ target: String) -> Entry { Entry(name: name, kind: .symlink, size: 0, linkTarget: target) }
    private func violation(_ entries: [Entry], _ limits: ArchiveRules.Limits = .init()) -> String? {
        ArchiveRules.violation(in: entries, limits: limits)
    }

    func testAllowsOrdinaryFilesAndInternalLinks() {
        XCTAssertNil(violation([file("a.txt"), file("dir/b.txt")]))
        // The layout macOS frameworks use.
        XCTAssertNil(violation([file("F/Versions/A/F"), link("F/Versions/Current", "A"), link("F/F", "Versions/Current/F")]))
    }

    func testRejectsLinksThatLeaveTheArchive() {
        XCTAssertNotNil(violation([link("key", "/etc/passwd")]))
        XCTAssertNotNil(violation([link("key", "../secret")]))
        XCTAssertNotNil(violation([link("d/key", "../../secret")]))
        // Each target looks fine as text; followed physically the second one escapes.
        XCTAssertNotNil(violation([link("here", "."), link("up", "here/..")]))
        XCTAssertNotNil(violation([link("a", "b"), link("b", "a")]))
    }

    func testRejectsWritingThroughALink() {
        XCTAssertNotNil(violation([file("real/x"), link("d", "real"), file("d/y")]))
        XCTAssertNotNil(violation([link("d", "real"), file("D/y")]))
        XCTAssertNotNil(violation([link("note", "other"), file("note")]))
    }

    func testEnforcesLimits() {
        XCTAssertNotNil(violation([file("a"), file("b")], .init(maxEntries: 1)))
        XCTAssertNotNil(violation([file("a", size: 11)], .init(maxBytes: 10)))
        XCTAssertNotNil(violation([file("a", size: Int64.max), file("b", size: Int64.max)]))
        XCTAssertNotNil(violation([file("a", size: 11)], .init(freeBytes: 10)))
        XCTAssertNil(violation([file("a", size: 10)], .init(maxBytes: 10, freeBytes: 10)))
    }

    func testParsesZipInfoRows() {
        let parsed = ArchiveRules.parseZipInfo(
            names: ["a b.txt", "li nk"],
            verbose: ["Archive:  t.zip", "Zip file size: 596 bytes, number of entries: 2",
                      "-rw-r--r--  3.0 unx        2 tx stor 26-Dec-26 15:59 a b.txt",
                      "lrwxrwxrwx  3.0 unx        4 bx stor 26-Dec-26 15:59 li nk",
                      "2 files, 6 bytes uncompressed, 6 bytes compressed:  0.0%"])
        XCTAssertEqual(parsed?.map(\.kind), [.file, .symlink])
        XCTAssertEqual(parsed?.map(\.size), [2, 4])
        XCTAssertNil(ArchiveRules.parseZipInfo(names: ["a", "b"], verbose: []))
    }

    func testParsesBothTarListings() {
        let gnu = ArchiveRules.parseTar(
            names: ["li nk", "hard"],
            verbose: ["lrwxrwxrwx root/root         0 2026-12-26 15:59 li nk -> ../x",
                      "hrw-r--r-- root/root         0 2026-12-26 15:59 hard link to a b.txt"])
        XCTAssertEqual(gnu?.map(\.linkTarget), ["../x", "a b.txt"])
        let bsd = ArchiveRules.parseTar(names: ["a.txt"], verbose: ["-rw-r--r--  0 me     staff      42 Dec 26 15:59 a.txt"])
        XCTAssertEqual(bsd?.first?.size, 42)
        XCTAssertNil(ArchiveRules.parseTar(names: ["a"], verbose: ["garbage"]))
    }

    func testFailedListingRejectsTheArchive() {
        struct Broken: Error {}
        XCTAssertThrowsError(try ArchiveRules.inspect(archive: "x.zip", unzip: "unzip", tar: "tar", limits: .init()) { _, _ in throw Broken() })
        let noTool = try? ArchiveRules.inspect(archive: "x.tar", unzip: nil, tar: nil, limits: .init()) { _, _ in "" }
        XCTAssertNotNil(noTool)
    }

    #if !os(Windows)
    /// A link to a file outside the archive must not reach the repacked zip, or be extracted.
    func testEscapingLinkIsNeverRepackedOrExtracted() throws {
        let tools = Tools.detect()
        guard let tar = tools.path("tar"), tools.path("zip") != nil else { throw XCTSkip("tar or zip not installed") }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("yuzu-rules-\(UUID().uuidString)", isDirectory: true)
        let input = dir.appendingPathComponent("input", isDirectory: true)
        try fm.createDirectory(at: input, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try Data("private".utf8).write(to: dir.appendingPathComponent("secret.txt"))
        try fm.createSymbolicLink(atPath: input.appendingPathComponent("leak").path,
                                  withDestinationPath: dir.appendingPathComponent("secret.txt").path)
        let archive = dir.appendingPathComponent("evil.tar")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tar)
        p.arguments = ["-cf", archive.path, "-C", input.path, "leak"]
        try p.run(); p.waitUntilExit()

        XCTAssertThrowsError(try Runner(tools: tools).convert(archive, to: .zip))
        XCTAssertThrowsError(try Runner(tools: tools).convert(archive, to: .extract))
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("evil.zip").path))
    }
    #endif
}
