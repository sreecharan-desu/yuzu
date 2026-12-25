import Foundation
import XCTest
@testable import YuzuLinuxCore

final class HelperRobustnessTests: XCTestCase {
    let scratch = URL(fileURLWithPath: "/tmp/scratch")
    let full = Tools(paths: [
        "ffmpeg": "/usr/bin/ffmpeg",
        "magick": "/usr/bin/magick",
        "convert": "/usr/bin/convert",
        "rsvg-convert": "/usr/bin/rsvg-convert",
        "pandoc": "/usr/bin/pandoc",
        "soffice": "/usr/bin/soffice",
        "pdftoppm": "/usr/bin/pdftoppm",
        "pdftotext": "/usr/bin/pdftotext",
        "zip": "/usr/bin/zip",
        "unzip": "/usr/bin/unzip",
        "tar": "/usr/bin/tar",
    ])

    func testMissingLibreOfficeKeepsPandocDocumentTargets() {
        let docx = URL(fileURLWithPath: "/x/letter.docx")
        let noOffice = Tools(paths: ["pandoc": "/usr/bin/pandoc"])
        let ready = Catalog.readyTargets(for: [docx], tools: noOffice)
        XCTAssertTrue(ready.contains(.md))
        XCTAssertTrue(ready.contains(.html))
        XCTAssertFalse(ready.contains(.pdf))
        XCTAssertFalse(ready.contains(.odt))
        XCTAssertTrue(Catalog.targets(for: [docx]).contains(.pdf))
    }

    func testMissingLibreOfficeHidesSlideAndSheetTargets() {
        let noOffice = Tools(paths: [:])
        XCTAssertEqual(Catalog.readyTargets(for: [URL(fileURLWithPath: "/x/deck.pptx")], tools: noOffice), [])
        let csv = Catalog.readyTargets(for: [URL(fileURLWithPath: "/x/sheet.csv")], tools: noOffice)
        XCTAssertEqual(csv, [.tsv])
        XCTAssertFalse(Catalog.readyTargets(for: [URL(fileURLWithPath: "/x/sheet.xlsx")], tools: noOffice).contains(.csv))
    }

    func testPartialLibreOfficeNamesTheMissingModule() {
        var tools = full
        tools.capabilities.writer = false
        XCTAssertEqual(
            Planner.plan(URL(fileURLWithPath: "/x/letter.docx"), to: .pdf, dest: URL(fileURLWithPath: "/x/letter.pdf"), scratch: scratch, tools: tools),
            .missing("libreoffice-writer")
        )
        tools.capabilities.writer = true
        tools.capabilities.calc = false
        XCTAssertEqual(
            Planner.plan(URL(fileURLWithPath: "/x/sheet.xlsx"), to: .csv, dest: URL(fileURLWithPath: "/x/sheet.csv"), scratch: scratch, tools: tools),
            .missing("libreoffice-calc")
        )
        tools.capabilities.calc = true
        tools.capabilities.impress = false
        XCTAssertEqual(
            Planner.plan(URL(fileURLWithPath: "/x/deck.pptx"), to: .pdf, dest: URL(fileURLWithPath: "/x/deck.pdf"), scratch: scratch, tools: tools),
            .missing("libreoffice-impress")
        )
    }

    func testMissingHeicAndAvifPluginsFailBeforeTheHelper() {
        var tools = full
        tools.capabilities.heic = false
        XCTAssertEqual(
            Planner.plan(URL(fileURLWithPath: "/x/photo.heic"), to: .jpg, dest: URL(fileURLWithPath: "/x/photo.jpg"), scratch: scratch, tools: tools),
            .missing("heic")
        )
        XCTAssertFalse(Catalog.readyTargets(for: [URL(fileURLWithPath: "/x/photo.heic")], tools: tools).contains(.jpg))

        tools.capabilities.heic = true
        tools.capabilities.avif = false
        XCTAssertEqual(
            Planner.plan(URL(fileURLWithPath: "/x/photo.png"), to: .avif, dest: URL(fileURLWithPath: "/x/photo.avif"), scratch: scratch, tools: tools),
            .missing("avif")
        )
        let ready = Catalog.readyTargets(for: [URL(fileURLWithPath: "/x/photo.png")], tools: tools)
        XCTAssertTrue(ready.contains(.webp))
        XCTAssertFalse(ready.contains(.avif))
    }

    func testMissingHintsNameTheAptPackage() {
        #if os(Windows)
        XCTAssertEqual(PlanError.missingTool("soffice").description.contains("LibreOffice"), true)
        XCTAssertEqual(PlanError.missingTool("pdftotext").description, "needs pdftotext (winget install oschwartz10612.Poppler). Run yuzu doctor to see what is installed.")
        XCTAssertEqual(PlanError.missingTool("unzip").description, "needs unzip (Windows tar can pack and unpack zip and tar). Run yuzu doctor to see what is installed.")
        #else
        XCTAssertEqual(PlanError.missingTool("soffice").description.contains("libreoffice-writer"), true)
        XCTAssertEqual(PlanError.missingTool("pdftotext").description, "needs pdftotext (sudo apt install poppler-utils). Run yuzu doctor to see what is installed.")
        XCTAssertEqual(PlanError.missingTool("unzip").description, "needs unzip (sudo apt install unzip). Run yuzu doctor to see what is installed.")
        XCTAssertEqual(PlanError.missingTool("heic").description, "needs heic (sudo apt install libheif-plugin-libde265). Run yuzu doctor to see what is installed.")
        #endif
    }

    func testDoctorFailsWhenAConversionEngineIsMissing() {
        let tools = Tools(paths: ["magick": "/usr/bin/magick", "convert": "/usr/bin/convert", "tar": "/bin/tar"], capabilities: .none)
        let items = Doctor.items(tools: tools)
        XCTAssertFalse(Doctor.complete(items))
        let text = Doctor.render(items)
        XCTAssertTrue(text.contains("imagemagick"))
        XCTAssertTrue(text.contains("missing"))
        XCTAssertTrue(text.contains("libreoffice-writer") || text.contains("soffice"))
        XCTAssertTrue(text.contains("yuzu still converts formats whose engines are installed"))
    }

    func testDoctorTreatsConvertAsImageMagick() {
        var paths = [
            "convert": "/usr/bin/convert",
            "rsvg-convert": "/usr/bin/rsvg-convert",
            "ffmpeg": "/usr/bin/ffmpeg",
            "pandoc": "/usr/bin/pandoc",
            "soffice": "/usr/bin/soffice",
            "pdftoppm": "/usr/bin/pdftoppm",
            "pdftotext": "/usr/bin/pdftotext",
            "zip": "/usr/bin/zip",
            "unzip": "/usr/bin/unzip",
            "tar": "/bin/tar",
        ]
        #if os(Windows)
        paths["magick"] = "/usr/bin/magick"
        #endif
        let items = Doctor.items(tools: Tools(paths: paths))
        #if os(Windows)
        XCTAssertEqual(items.first { $0.name == "imagemagick" }?.found, "/usr/bin/magick")
        #else
        XCTAssertEqual(items.first { $0.name == "imagemagick" }?.found, "/usr/bin/convert")
        #endif
        XCTAssertTrue(Doctor.complete(items))
    }

    func testMarkdownPdfNeedsWriterAndPandocTargetsStay() {
        let md = URL(fileURLWithPath: "/x/notes.md")
        let tools = Tools(paths: ["pandoc": "/usr/bin/pandoc"])
        let ready = Catalog.readyTargets(for: [md], tools: tools)
        XCTAssertTrue(ready.contains(.html))
        XCTAssertTrue(ready.contains(.txt))
        XCTAssertTrue(ready.contains(.docx))
        XCTAssertFalse(ready.contains(.pdf))
    }
}
