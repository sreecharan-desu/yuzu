import AppKit
import PDFKit
import QuickLookThumbnailing

/// Presentation conversion that reads PPTX/ODP text and writes PDF, images, PPTX or ODP without LibreOffice.
enum SlideNative {
    static let nativeExts: Set<String> = ["pptx", "odp"]
    static let maxSlides = 400

    struct Slide {
        var lines: [String]
        var title: String { lines.first ?? "" }
        var body: [String] { Array(lines.dropFirst()) }
    }

    static func canRead(_ ext: String) -> Bool { nativeExts.contains(ext) }

    static func slides(from src: URL) throws -> [Slide] {
        switch src.pathExtension.lowercased() {
        case "pptx": return try readPPTX(src)
        case "odp": return try readODP(src)
        default: throw YuzuError.unsupported("\(src.pathExtension.uppercased()) needs LibreOffice or the matching iWork app.")
        }
    }

    static func writePDF(from src: URL, to dest: URL, ctx: JobContext) throws {
        let deck = (try? slides(from: src)) ?? []
        if deck.contains(where: { !$0.lines.isEmpty }) {
            try draw(deck, to: dest, title: src.deletingPathExtension().lastPathComponent)
            return
        }
        if let image = thumbnail(src) {
            try drawImages([image], to: dest, title: src.deletingPathExtension().lastPathComponent)
            return
        }
        if let preview = iWorkPreviewPDF(src) {
            try FileManager.default.copyItem(at: preview, to: dest)
            Scratch.cleanupJob(containing: preview)
            return
        }
        throw YuzuError.unreadable(src.lastPathComponent)
    }

    static func writePPTX(_ deck: [Slide], to dest: URL) throws {
        try writePPTX(slides: deck, images: [], to: dest)
    }

    static func writeODP(_ deck: [Slide], to dest: URL) throws {
        var pages = ""
        for (i, slide) in deck.prefix(maxSlides).enumerated() {
            let texts = slide.lines.isEmpty ? [""] : slide.lines
            let frames = texts.enumerated().map { idx, line in
                let y = idx == 0 ? "1.2cm" : "\(2.4 + Double(idx - 1) * 0.8)cm"
                return """
                <draw:frame draw:name="t\(idx)" svg:x="1.2cm" svg:y="\(y)" svg:width="22cm" svg:height="1.4cm"><draw:text-box><text:p><text:span text:style-name="\(idx == 0 ? "Title" : "Text")">\(ZipBag.escape(line))</text:span></text:p></draw:text-box></draw:frame>
                """
            }.joined()
            pages += "<draw:page draw:name=\"page\(i + 1)\" draw:master-page-name=\"Default\">\(frames)</draw:page>"
        }
        let content = """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" office:version="1.2">
          <office:automatic-styles>
            <style:style xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" style:name="Title" style:family="text"><style:text-properties fo:font-size="28pt" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0"/></style:style>
            <style:style xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" style:name="Text" style:family="text"><style:text-properties fo:font-size="16pt" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0"/></style:style>
          </office:automatic-styles>
          <office:body><office:presentation>\(pages)</office:presentation></office:body>
        </office:document-content>
        """
        try ZipBag.write(at: dest, files: [
            ("mimetype", Data("application/vnd.oasis.opendocument.presentation".utf8)),
            ("content.xml", Data(content.utf8)),
            ("META-INF/manifest.xml", Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.2">
              <manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.presentation"/>
              <manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>
            </manifest:manifest>
            """.utf8)),
        ], storedFirst: "mimetype")
    }

    /// One full-bleed image per PDF page, so a PDF can become a PowerPoint deck without LibreOffice.
    static func pptxFromPDF(_ src: URL, to dest: URL, ctx: JobContext) throws {
        guard let doc = PDFDocument(url: src), doc.pageCount > 0 else { throw YuzuError.unreadable(src.lastPathComponent) }
        if doc.isLocked { throw YuzuError.unsupported("This PDF is password protected.") }
        let dir = try Scratch.dir("pdf-pptx")
        defer { Scratch.cleanup(dir) }
        var images: [URL] = []
        for i in 0..<min(doc.pageCount, maxSlides) {
            try ctx.checkCancelled()
            guard let page = doc.page(at: i) else { continue }
            let image = page.thumbnail(of: NSSize(width: 1920, height: 1080), for: .mediaBox)
            guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { continue }
            let url = dir.appendingPathComponent("slide-\(i + 1).png")
            try png.write(to: url)
            images.append(url)
            ctx.report(Double(i + 1) / Double(doc.pageCount) * 0.8)
        }
        guard !images.isEmpty else { throw YuzuError.unreadable(src.lastPathComponent) }
        try writePPTX(slides: [], images: images, to: dest)
    }

    static func iWorkPreviewPDF(_ src: URL) -> URL? {
        let names = ["QuickLook/Preview.pdf", "preview.pdf", "Preview.pdf"]
        for name in names {
            guard let data = ZipBag.readIfPresent(src, name) else { continue }
            guard let dir = try? Scratch.dir("iwork-preview") else { return nil }
            let url = dir.appendingPathComponent("Preview.pdf")
            try? data.write(to: url)
            return url
        }
        return nil
    }

    // MARK: Readers

    private static func readPPTX(_ src: URL) throws -> [Slide] {
        let paths = try slidePaths(src)
        var deck: [Slide] = []
        for path in paths.prefix(maxSlides) {
            guard let doc = try? ZipBag.xml(src, path) else { continue }
            let lines = ZipBag.nodes(doc, "t").compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            deck.append(Slide(lines: lines))
        }
        guard !deck.isEmpty else { throw YuzuError.unreadable(src.lastPathComponent) }
        return deck
    }

    private static func readODP(_ src: URL) throws -> [Slide] {
        let doc = try ZipBag.xml(src, "content.xml")
        var deck: [Slide] = []
        for page in ZipBag.nodes(doc, "page") {
            let lines = ZipBag.nodes(page, "p").compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            deck.append(Slide(lines: lines))
            if deck.count >= maxSlides { break }
        }
        guard !deck.isEmpty else { throw YuzuError.unreadable(src.lastPathComponent) }
        return deck
    }

    private static func slidePaths(_ src: URL) throws -> [String] {
        if let pres = try? ZipBag.xml(src, "ppt/presentation.xml"),
           let rels = try? ZipBag.xml(src, "ppt/_rels/presentation.xml.rels") {
            var map: [String: String] = [:]
            for rel in ZipBag.nodes(rels, "Relationship") {
                if let id = ZipBag.attr(rel, "Id"), let target = ZipBag.attr(rel, "Target") {
                    map[id] = target.hasPrefix("ppt/") ? target : "ppt/" + target.replacingOccurrences(of: "../", with: "")
                }
            }
            var ordered: [String] = []
            for sld in ZipBag.nodes(pres, "sldId") {
                let rid = ZipBag.attr(sld, "id") ?? (sld as? XMLElement)?.attribute(forName: "r:id")?.stringValue
                if let rid, let path = map[rid] { ordered.append(path) }
            }
            if !ordered.isEmpty { return ordered }
        }
        let names = try ZipBag.entries(src).filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") && !$0.contains("_rels") }
        return names.sorted { a, b in
            slideNumber(a) < slideNumber(b)
        }
    }

    private static func slideNumber(_ path: String) -> Int {
        Int(path.replacingOccurrences(of: "ppt/slides/slide", with: "").replacingOccurrences(of: ".xml", with: "")) ?? 0
    }

    // MARK: Writers

    private static func writePPTX(slides: [Slide], images: [URL], to dest: URL) throws {
        let count = max(slides.count, images.count)
        guard count > 0 else { throw YuzuError.unsupported("The presentation has no slides.") }
        var files: [(String, Data)] = []
        var overrides = ""
        var presRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        """
        var sldIds = ""
        for i in 1...count {
            overrides += "<Override PartName=\"/ppt/slides/slide\(i).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slide+xml\"/>"
            presRels += "<Relationship Id=\"rId\(i)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide\" Target=\"slides/slide\(i).xml\"/>"
            sldIds += "<p:sldId id=\"\(255 + i)\" r:id=\"rId\(i)\"/>"
            if i <= images.count {
                let data = try Data(contentsOf: images[i - 1])
                files.append(("ppt/media/image\(i).png", data))
                files.append(("ppt/slides/_rels/slide\(i).xml.rels", Data("""
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="../media/image\(i).png"/>
                  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>
                </Relationships>
                """.utf8)))
                files.append(("ppt/slides/slide\(i).xml", Data(imageSlideXML().utf8)))
            } else {
                files.append(("ppt/slides/_rels/slide\(i).xml.rels", Data("""
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>
                </Relationships>
                """.utf8)))
                files.append(("ppt/slides/slide\(i).xml", Data(textSlideXML(slides[i - 1]).utf8)))
            }
        }
        let masterId = count + 1
        presRels += "<Relationship Id=\"rId\(masterId)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster\" Target=\"slideMasters/slideMaster1.xml\"/>"
        presRels += "</Relationships>"
        files.append(("[Content_Types].xml", Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Default Extension="png" ContentType="image/png"/>
          <Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>
          <Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/>
          <Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>
          <Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>
          \(overrides)
        </Types>
        """.utf8)))
        files.append(("_rels/.rels", Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/>
        </Relationships>
        """.utf8)))
        files.append(("ppt/presentation.xml", Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:presentation xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
          <p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId\(masterId)"/></p:sldMasterIdLst>
          <p:sldIdLst>\(sldIds)</p:sldIdLst>
          <p:sldSz cx="12192000" cy="6858000"/>
        </p:presentation>
        """.utf8)))
        files.append(("ppt/_rels/presentation.xml.rels", Data(presRels.utf8)))
        files.append(contentsOf: masterParts())
        try ZipBag.write(at: dest, files: files)
    }

    private static func masterParts() -> [(String, Data)] {
        [
            ("ppt/slideMasters/slideMaster1.xml", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <p:sldMaster xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
              <p:cSld><p:spTree>
                <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
                <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>
              </p:spTree></p:cSld>
              <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>
              <p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst>
            </p:sldMaster>
            """.utf8)),
            ("ppt/slideMasters/_rels/slideMaster1.xml.rels", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>
              <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="../theme/theme1.xml"/>
            </Relationships>
            """.utf8)),
            ("ppt/slideLayouts/slideLayout1.xml", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <p:sldLayout xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" type="blank" preserve="1">
              <p:cSld name="Blank"><p:spTree>
                <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
                <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>
              </p:spTree></p:cSld>
            </p:sldLayout>
            """.utf8)),
            ("ppt/slideLayouts/_rels/slideLayout1.xml.rels", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="../slideMasters/slideMaster1.xml"/>
            </Relationships>
            """.utf8)),
            ("ppt/theme/theme1.xml", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Yuzu">
              <a:themeElements>
                <a:clrScheme name="Yuzu">
                  <a:dk1><a:srgbClr val="000000"/></a:dk1><a:lt1><a:srgbClr val="FFFFFF"/></a:lt1>
                  <a:dk2><a:srgbClr val="1F1F1F"/></a:dk2><a:lt2><a:srgbClr val="F2F2F2"/></a:lt2>
                  <a:accent1><a:srgbClr val="C45C26"/></a:accent1><a:accent2><a:srgbClr val="2F6F4E"/></a:accent2>
                  <a:accent3><a:srgbClr val="3D5A80"/></a:accent3><a:accent4><a:srgbClr val="E9C46A"/></a:accent4>
                  <a:accent5><a:srgbClr val="9B2226"/></a:accent5><a:accent6><a:srgbClr val="6D597A"/></a:accent6>
                  <a:hlink><a:srgbClr val="0563C1"/></a:hlink><a:folHlink><a:srgbClr val="954F72"/></a:folHlink>
                </a:clrScheme>
                <a:fontScheme name="Yuzu"><a:majorFont><a:latin typeface="Helvetica"/></a:majorFont><a:minorFont><a:latin typeface="Helvetica"/></a:minorFont></a:fontScheme>
                <a:fmtScheme name="Yuzu">
                  <a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:fillStyleLst>
                  <a:lnStyleLst><a:ln w="12700"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="12700"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="12700"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln></a:lnStyleLst>
                  <a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst>
                  <a:bgFillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:bgFillStyleLst>
                </a:fmtScheme>
              </a:themeElements>
            </a:theme>
            """.utf8)),
        ]
    }

    private static func textSlideXML(_ slide: Slide) -> String {
        var shapes = ""
        let lines = slide.lines.isEmpty ? [""] : slide.lines
        for (i, line) in lines.prefix(18).enumerated() {
            let y = 400000 + i * 420000
            let sz = i == 0 ? 2800 : 1600
            shapes += """
            <p:sp>
              <p:nvSpPr><p:cNvPr id="\(i + 2)" name="t\(i)"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr>
              <p:spPr><a:xfrm><a:off x="500000" y="\(y)"/><a:ext cx="11000000" cy="400000"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr>
              <p:txBody><a:bodyPr wrap="square"/><a:lstStyle/><a:p><a:r><a:rPr lang="en-US" sz="\(sz)" b="\(i == 0 ? 1 : 0)"/><a:t>\(ZipBag.escape(line))</a:t></a:r></a:p></p:txBody>
            </p:sp>
            """
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
          <p:cSld><p:spTree>
            <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
            <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>
            \(shapes)
          </p:spTree></p:cSld>
        </p:sld>
        """
    }

    private static func imageSlideXML() -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
          <p:cSld><p:spTree>
            <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
            <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>
            <p:pic>
              <p:nvPicPr><p:cNvPr id="2" name="page"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr>
              <p:blipFill><a:blip r:embed="rId1"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>
              <p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="12192000" cy="6858000"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr>
            </p:pic>
          </p:spTree></p:cSld>
        </p:sld>
        """
    }

    private static func draw(_ deck: [Slide], to dest: URL, title: String) throws {
        var box = CGRect(x: 0, y: 0, width: 960, height: 540)
        let info: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextCreator: "Yuzu"]
        guard let ctx = CGContext(dest as CFURL, mediaBox: &box, info as CFDictionary) else {
            throw YuzuError.writeFailed(dest.lastPathComponent)
        }
        for slide in deck.prefix(maxSlides) {
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(box)
            var y: CGFloat = box.height - 56
            let lines = slide.lines.isEmpty ? [" "] : slide.lines
            for (i, line) in lines.prefix(16).enumerated() {
                let font = i == 0 ? NSFont.boldSystemFont(ofSize: 26) : NSFont.systemFont(ofSize: 15)
                let rect = CGRect(x: 48, y: y - (i == 0 ? 36 : 22), width: box.width - 96, height: i == 0 ? 36 : 22)
                (line as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                        attributes: [.font: font, .foregroundColor: NSColor.black])
                y -= i == 0 ? 48 : 24
                if y < 36 { break }
            }
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private static func drawImages(_ images: [NSImage], to dest: URL, title: String) throws {
        var box = CGRect(x: 0, y: 0, width: 960, height: 540)
        guard let ctx = CGContext(dest as CFURL, mediaBox: &box, [kCGPDFContextTitle: title] as CFDictionary) else {
            throw YuzuError.writeFailed(dest.lastPathComponent)
        }
        for image in images {
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            image.draw(in: box)
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private static func thumbnail(_ src: URL) -> NSImage? {
        let request = QLThumbnailGenerator.Request(fileAt: src, size: CGSize(width: 1280, height: 720), scale: 2, representationTypes: .thumbnail)
        let sem = DispatchSemaphore(value: 0)
        var image: NSImage?
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
            if let cg = rep?.cgImage { image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)) }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 8)
        return image
    }
}
