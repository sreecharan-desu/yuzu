import Foundation

/// Writes a Word document from Yuzu's document model, including hyperlinks that AppKit drops.
enum DocxWriter {
    static func write(_ model: DocModel, to dest: URL) throws {
        var links: [String] = []
        func linkId(_ href: String) -> String {
            if let i = links.firstIndex(of: href) { return "rId\(i + 2)" }
            links.append(href)
            return "rId\(links.count + 1)"
        }
        var body = ""
        for block in model.blocks {
            switch block.kind {
            case .h1: body += para(block.runs, style: "Heading1", linkId: linkId)
            case .h2: body += para(block.runs, style: "Heading2", linkId: linkId)
            case .h3: body += para(block.runs, style: "Heading3", linkId: linkId)
            case .quote: body += para(block.runs, style: "Quote", linkId: linkId)
            case .pre: body += para([DocRun(text: block.plain, code: true)], style: "Code", linkId: linkId)
            case .li, .oli:
                let mark = block.kind == .oli ? "1. " : "• "
                var runs = block.runs
                if var first = runs.first { first.text = mark + first.text; runs[0] = first }
                else { runs = [DocRun(text: mark)] }
                body += para(runs, style: "ListParagraph", linkId: linkId)
            case .p: body += para(block.runs, style: nil, linkId: linkId)
            }
        }
        if body.isEmpty { body = para([DocRun(text: "")], style: nil, linkId: linkId) }
        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <w:body>\(body)<w:sectPr/></w:body>
        </w:document>
        """
        var rels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        """
        for (i, href) in links.enumerated() {
            rels += "<Relationship Id=\"rId\(i + 2)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink\" Target=\"\(ZipBag.escape(href))\" TargetMode=\"External\"/>"
        }
        rels += "</Relationships>"
        try ZipBag.write(at: dest, files: [
            ("[Content_Types].xml", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
              <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
              <Default Extension="xml" ContentType="application/xml"/>
              <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
              <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
            </Types>
            """.utf8)),
            ("_rels/.rels", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
            </Relationships>
            """.utf8)),
            ("word/document.xml", Data(document.utf8)),
            ("word/_rels/document.xml.rels", Data(rels.utf8)),
            ("word/styles.xml", Data(styles.utf8)),
        ])
    }

    private static func para(_ runs: [DocRun], style: String?, linkId: (String) -> String) -> String {
        var inner = ""
        for run in runs {
            let text = "<w:t xml:space=\"preserve\">\(ZipBag.escape(run.text))</w:t>"
            var rPr = ""
            if run.bold { rPr += "<w:b/>" }
            if run.italic { rPr += "<w:i/>" }
            if run.code { rPr += "<w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\"/>" }
            let r = "<w:r>\(rPr.isEmpty ? "" : "<w:rPr>\(rPr)</w:rPr>")\(text)</w:r>"
            if let href = run.link, !href.isEmpty, href != "#" {
                inner += "<w:hyperlink r:id=\"\(linkId(href))\">\(r)</w:hyperlink>"
            } else {
                inner += r
            }
        }
        let pPr = style.map { "<w:pPr><w:pStyle w:val=\"\($0)\"/></w:pPr>" } ?? ""
        return "<w:p>\(pPr)\(inner)</w:p>"
    }

    private static let styles = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
      <w:style w:type="paragraph" w:styleId="Normal" w:default="1"><w:name w:val="Normal"/><w:qFormat/></w:style>
      <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:qFormat/><w:rPr><w:b/><w:sz w:val="36"/></w:rPr></w:style>
      <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:qFormat/><w:rPr><w:b/><w:sz w:val="28"/></w:rPr></w:style>
      <w:style w:type="paragraph" w:styleId="Heading3"><w:name w:val="heading 3"/><w:basedOn w:val="Normal"/><w:qFormat/><w:rPr><w:b/><w:sz w:val="24"/></w:rPr></w:style>
      <w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:rPr><w:i/></w:rPr></w:style>
      <w:style w:type="paragraph" w:styleId="Code"><w:name w:val="Code"/><w:basedOn w:val="Normal"/><w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo"/></w:rPr></w:style>
      <w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/><w:basedOn w:val="Normal"/></w:style>
      <w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/><w:rPr><w:color w:val="0563C1"/><w:u w:val="single"/></w:rPr></w:style>
    </w:styles>
    """
}
