import Foundation
import XCTest
@testable import YuzuLinuxCore

/// Tests for file-conversion helpers shared with the mac app (Yuzu/Jobs)
/// via linux/Sources/YuzuLinuxCore/Shared, plus the Linux-side mirrors of
/// SubtitleEngine and SheetEngine CSV logic.
final class MarkdownConversionTests: XCTestCase {
    func testMarkdownListStart() {
        XCTAssertEqual(Markdown.toHTML("7. seven\n8. eight"), "<ol start=\"7\"><li>seven</li><li>eight</li></ol>")
    }

    func testMarkdownFences() {
        XCTAssertEqual(Markdown.toHTML("~~~~swift\n~~~\n<x>\n~~~~"), "<pre><code>~~~\n&lt;x&gt;</code></pre>")
        XCTAssertEqual(Markdown.toHTML("````\n```\n````"), "<pre><code>```</code></pre>")
    }

    func testHeadingsListsAndQuotes() {
        let html = Markdown.toHTML("""
        # Title

        ## Section

        - alpha
        - beta

        1. one
        2. two

        > a quiet note
        """)
        XCTAssertTrue(html.contains("<h1>Title</h1>"))
        XCTAssertTrue(html.contains("<h2>Section</h2>"))
        XCTAssertTrue(html.contains("<ul><li>alpha</li><li>beta</li></ul>"))
        XCTAssertTrue(html.contains("<ol><li>one</li><li>two</li></ol>"))
        XCTAssertTrue(html.contains("<blockquote><p>a quiet note</p></blockquote>"))
    }

    func testFencedCodeAndRule() {
        let html = Markdown.toHTML("""
        before

        ```
        let x = 1 < 2
        ```

        ---

        after
        """)
        XCTAssertTrue(html.contains("<pre><code>let x = 1 &lt; 2</code></pre>"))
        XCTAssertTrue(html.contains("<hr/>"))
        XCTAssertTrue(html.contains("<p>after</p>"))
    }

    func testInlineEmphasisLinksAndEscape() {
        XCTAssertEqual(
            Markdown.inline("see [docs](https://example.com) and **bold** plus `a<b>`"),
            "see <a href=\"https://example.com\">docs</a> and <strong>bold</strong> plus <code>a&lt;b&gt;</code>"
        )
        XCTAssertEqual(Markdown.escape("a&b<c>\"d\""), "a&amp;b&lt;c&gt;&quot;d&quot;")
    }

    func testUnsafeLinkSchemesAreDropped() {
        XCTAssertEqual(Markdown.inline("[x](javascript:alert)"), "<a href=\"#\">x</a>")
        XCTAssertEqual(Markdown.inline("[x](data:text/html,hi)"), "<a href=\"#\">x</a>")
        XCTAssertEqual(Markdown.inline("[docs](https://example.com/a?b=1&c=2)"),
                       "<a href=\"https://example.com/a?b=1&amp;c=2\">docs</a>")
        XCTAssertEqual(Markdown.inline("[rel](../notes.md)"), "<a href=\"../notes.md\">rel</a>")
    }

    func testLinkDestinationsKeepBalancedParentheses() {
        XCTAssertEqual(Markdown.inline("[Swift](https://en.wikipedia.org/wiki/Swift_(programming_language))"),
                       "<a href=\"https://en.wikipedia.org/wiki/Swift_(programming_language)\">Swift</a>")
        XCTAssertEqual(Markdown.inline("[a](https://x.org/a_(b) \"title\") end"),
                       "<a href=\"https://x.org/a_(b)\">a</a> end")
        XCTAssertEqual(Markdown.inline("[x](javascript:alert(1))"), "<a href=\"#\">x</a>")
        XCTAssertEqual(Markdown.inline("![chart](img/a_(1).png) done"), "chart done")
        XCTAssertEqual(Markdown.inline("([note](https://x.org/n))"), "(<a href=\"https://x.org/n\">note</a>)")
    }

    func testHeadingPreservesLiteralHashes() {
        XCTAssertEqual(Markdown.toHTML("# C#\n## F# ##"), "<h1>C#</h1>\n<h2>F#</h2>")
    }

    func testInlineMarkersAndLinkFormatting() {
        XCTAssertEqual(Markdown.inline("\u{1}99\u{2} `ok`"), "�99� <code>ok</code>")
        XCTAssertEqual(Markdown.inline("[**docs**](https://example.org/a__b__c)"),
                       "<a href=\"https://example.org/a__b__c\"><strong>docs</strong></a>")
    }

    func testDocumentToHTMLWrapper() {
        let body = Markdown.toHTML("# hi")
        let page = Native.html(title: "Report <1>", body: body)
        XCTAssertTrue(page.contains("<title>Report &lt;1&gt;</title>"))
        XCTAssertTrue(page.contains("<h1>hi</h1>"))
    }
}

final class OutputNamerConversionTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("yuzu-namer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testDestinationUsesSuffixAndSkipsExisting() throws {
        let src = dir.appendingPathComponent("report.pdf")
        try Data().write(to: src)
        let first = OutputNamer.destination(for: src, ext: "txt", suffix: "plain")
        XCTAssertEqual(first.lastPathComponent, "report plain.txt")
        try Data().write(to: first)
        let second = OutputNamer.destination(for: src, ext: "txt", suffix: "plain")
        XCTAssertEqual(second.lastPathComponent, "report plain 2.txt")
    }

    func testFolderAvoidsCollision() throws {
        let src = dir.appendingPathComponent("deck.pptx")
        try Data().write(to: src)
        let a = OutputNamer.folder(for: src, suffix: "slides")
        XCTAssertEqual(a.lastPathComponent, "deck slides")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        let b = OutputNamer.folder(for: src, suffix: "slides")
        XCTAssertEqual(b.lastPathComponent, "deck slides 2")
    }

    func testDeliverMovesScratchNextToSource() throws {
        let src = dir.appendingPathComponent("photo.png")
        try Data([0x01]).write(to: src)
        let scratch = dir.appendingPathComponent("scratch-out.webp")
        try Data([0x02]).write(to: scratch)
        let dest = try OutputNamer.deliver(scratch, for: src, ext: "webp")
        XCTAssertEqual(dest.lastPathComponent, "photo.webp")
        OutputNamer.release(dest)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.path))
        XCTAssertEqual(try Data(contentsOf: dest), Data([0x02]))
    }

    func testDottedStemAndTarGzStem() throws {
        let dotted = dir.appendingPathComponent("my.report.pdf")
        try Data().write(to: dotted)
        XCTAssertEqual(OutputNamer.stem(for: dotted), "my.report")
        XCTAssertEqual(OutputNamer.folder(for: dotted, suffix: "pages").lastPathComponent, "my.report pages")

        let archive = dir.appendingPathComponent("photos.tar.gz")
        try Data().write(to: archive)
        XCTAssertEqual(OutputNamer.stem(for: archive), "photos")
        XCTAssertEqual(OutputNamer.destination(for: archive, ext: "zip").lastPathComponent, "photos.zip")
    }

    func testFolderReservationAvoidsParallelCollision() throws {
        let src = dir.appendingPathComponent("deck.pptx")
        try Data().write(to: src)
        let a = OutputNamer.folder(for: src, suffix: "slides")
        let b = OutputNamer.folder(for: src, suffix: "slides")
        XCTAssertEqual(a.lastPathComponent, "deck slides")
        XCTAssertEqual(b.lastPathComponent, "deck slides 2")
    }
}

final class SubtitleConversionTests: XCTestCase {
    func testSubtitleTranscript() {
        let cue = Subtitles.Cue(start: 0, end: 2, text: "<v Sue>1 < 2 &amp; 3 > 2 <i>&lt;yes&gt;</i>")
        XCTAssertEqual(Subtitles.render([cue], as: .txt), "1 < 2 & 3 > 2 <yes>\n")
    }

    func testSubtitleNotes() {
        let cues = Subtitles.parse("WEBVTT\n\nNOTE draft\n00:00 --> 00:01\nomit\n\n00:03 --> 00:05\nkeep")
        XCTAssertEqual(cues.map(\.text), ["keep"])
    }

    func testSubtitleWhitespace() {
        let cues = Subtitles.parse("\u{FEFF}00:01 --> 00:02\talign:start\r\nfirst\r\n \t\r\n00:03 --> 00:04\r\nsecond")
        XCTAssertEqual(cues.map(\.text), ["first", "second"])
    }

    func testSubtitleIntervals() {
        let cues = Subtitles.parse("00:03 --> 00:01\nbad\n\n00:01 --> 00:01\nzero\n\n00:02 --> 00:04\nOK")
        XCTAssertEqual(cues.map(\.text), ["OK"])
    }

    func testSubtitleInvalidTimes() {
        for time in ["00:nan", "00:inf", "00:60", "-1:00", "1::03", "999999999999999999:00"] {
            XCTAssertNil(Subtitles.seconds(time), time)
        }
    }

    func testVttInputParsesAndRendersSrt() {
        let vtt = "WEBVTT\n\n00:00:00.500 --> 00:00:01.000\nfirst\n\n00:00:02.000 --> 00:00:03.500\nsecond line\n"
        let cues = Subtitles.parse(vtt)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].start, 0.5)
        XCTAssertEqual(cues[1].end, 3.5)
        let srt = Subtitles.render(cues, as: .srt)!
        XCTAssertTrue(srt.contains("00:00:00,500 --> 00:00:01,000"))
        XCTAssertTrue(srt.contains("first"))
        XCTAssertEqual(Subtitles.parse(srt).count, 2)
    }

    func testTxtStripsTags() {
        let cues = [Subtitles.Cue(start: 0, end: 1, text: "<i>hello</i> world")]
        XCTAssertEqual(Subtitles.render(cues, as: .txt), "hello world\n")
    }

    func testStampAndSecondsEdgeCases() {
        XCTAssertEqual(Subtitles.stamp(0, "."), "00:00:00.000")
        XCTAssertEqual(Subtitles.seconds("1:02:03.004"), 3723.004)
        XCTAssertEqual(Subtitles.seconds("00:01,250"), 1.25)
        XCTAssertNil(Subtitles.seconds("1"))
        XCTAssertNil(Subtitles.render([], as: .mp3))
    }
}

final class SpreadsheetConversionTests: XCTestCase {
    func testParseRowsHandlesQuotedCommasAndNewlines() {
        let rows = Native.parseRows("name,note\n\"a, b\",\"line1\nline2\"\n", delimiter: ",")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0], ["name", "note"])
        XCTAssertEqual(rows[1], ["a, b", "line1\nline2"])
    }

    func testCsvTsvRoundTripPreservesFields() {
        let csv = "id,label\n1,\"hello, world\"\n2,\"say \"\"hi\"\"\"\n"
        let tsv = Native.swapDelimiter(csv, from: ",", to: "\t")
        XCTAssertTrue(tsv.hasPrefix("id\tlabel\n"))
        XCTAssertEqual(Native.parseRows(tsv, delimiter: "\t")[1], ["1", "hello, world"])
        XCTAssertEqual(Native.parseRows(tsv, delimiter: "\t")[2], ["2", "say \"hi\""])
        let back = Native.swapDelimiter(tsv, from: "\t", to: ",")
        XCTAssertEqual(Native.parseRows(back, delimiter: ",")[1], ["1", "hello, world"])
        XCTAssertEqual(Native.parseRows(back, delimiter: ",")[2], ["2", "say \"hi\""])
    }

    func testNativeSubtitleConversionWritesVtt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yuzu-sub-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("clip.srt")
        try "1\n00:00:01,000 --> 00:00:02,000\nhi\n".write(to: src, atomically: true, encoding: .utf8)
        let dest = dir.appendingPathComponent("clip.vtt")
        try Native.convert(src, to: .vtt, dest: dest)
        let text = try String(contentsOf: dest, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("WEBVTT\n"))
        XCTAssertTrue(text.contains("00:00:01.000 --> 00:00:02.000"))
    }

    func testMarkdownToHTMLWritesSidecar() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yuzu-md-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("notes.md")
        try "# Title\n\nHello **world**.\n".write(to: src, atomically: true, encoding: .utf8)
        let dest = dir.appendingPathComponent("notes.html")
        try Native.convert(src, to: .html, dest: dest)
        let html = try String(contentsOf: dest, encoding: .utf8)
        XCTAssertTrue(html.contains("<title>notes</title>"))
        XCTAssertTrue(html.contains("<h1>Title</h1>"))
        XCTAssertTrue(html.contains("<strong>world</strong>"))
    }
}
