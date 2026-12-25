import AppKit

/// Spreadsheet read/write that uses only the zip and XML formats, so CSV, XLSX, ODS and PDF work without LibreOffice.
enum SheetNative {
    static let maxRows = 20_000
    static let maxCols = 256
    static let nativeExts: Set<String> = ["csv", "tsv", "xlsx", "ods"]

    static func canRead(_ ext: String) -> Bool { nativeExts.contains(ext) }

    static func rows(from src: URL) throws -> [[String]] {
        switch src.pathExtension.lowercased() {
        case "csv": return SheetEngine.parse(try SheetEngine.readText(src), separator: ",")
        case "tsv": return SheetEngine.parse(try SheetEngine.readText(src), separator: "\t")
        case "xlsx": return try readXLSX(src)
        case "ods": return try readODS(src)
        default: throw YuzuError.unsupported("\(src.pathExtension.uppercased()) needs LibreOffice for spreadsheet conversion.")
        }
    }

    static func writeCSV(_ rows: [[String]], to dest: URL, separator: String) throws {
        try SheetEngine.csvText(rows: rows, separator: separator).write(to: dest, atomically: true, encoding: .utf8)
    }

    static func writeXLSX(_ rows: [[String]], to dest: URL) throws {
        let sheet = sheetXML(rows)
        let files: [(String, Data)] = [
            ("[Content_Types].xml", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
              <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
              <Default Extension="xml" ContentType="application/xml"/>
              <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
              <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
            </Types>
            """.utf8)),
            ("_rels/.rels", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
            </Relationships>
            """.utf8)),
            ("xl/workbook.xml", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
              <sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets>
            </workbook>
            """.utf8)),
            ("xl/_rels/workbook.xml.rels", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
            </Relationships>
            """.utf8)),
            ("xl/worksheets/sheet1.xml", Data(sheet.utf8)),
        ]
        try ZipBag.write(at: dest, files: files)
    }

    static func writeODS(_ rows: [[String]], to dest: URL) throws {
        var body = ""
        for row in capped(rows) {
            body += "<table:table-row>"
            for cell in row {
                if cell.range(of: #"^-?\d+(\.\d+)?$"#, options: .regularExpression) != nil {
                    body += "<table:table-cell office:value-type=\"float\" office:value=\"\(ZipBag.escape(cell))\"><text:p>\(ZipBag.escape(cell))</text:p></table:table-cell>"
                } else {
                    let lines = cell.split(separator: "\n", omittingEmptySubsequences: false).map { "<text:p>\(ZipBag.escape(String($0)))</text:p>" }.joined()
                    body += "<table:table-cell office:value-type=\"string\">\(lines.isEmpty ? "<text:p/>" : lines)</table:table-cell>"
                }
            }
            body += "</table:table-row>"
        }
        let content = """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" office:version="1.2">
          <office:body><office:spreadsheet><table:table table:name="Sheet1">\(body)</table:table></office:spreadsheet></office:body>
        </office:document-content>
        """
        let files: [(String, Data)] = [
            ("mimetype", Data("application/vnd.oasis.opendocument.spreadsheet".utf8)),
            ("content.xml", Data(content.utf8)),
            ("META-INF/manifest.xml", Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.2">
              <manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.spreadsheet"/>
              <manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>
            </manifest:manifest>
            """.utf8)),
        ]
        try ZipBag.write(at: dest, files: files, storedFirst: "mimetype")
    }

    /// A simple paginated table PDF. LibreOffice still wins on layout when it is installed.
    static func writePDF(_ rows: [[String]], to dest: URL, title: String) throws {
        let data = capped(rows)
        let cols = max(1, data.map(\.count).max() ?? 1)
        let landscape = cols > 6
        var box = landscape ? CGRect(x: 0, y: 0, width: 841.89, height: 595.28) : CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let info: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextCreator: "Yuzu"]
        guard let ctx = CGContext(dest as CFURL, mediaBox: &box, info as CFDictionary) else {
            throw YuzuError.writeFailed(dest.lastPathComponent)
        }
        let margin: CGFloat = 36
        let table = box.insetBy(dx: margin, dy: margin + 16)
        let colW = table.width / CGFloat(cols)
        let font = NSFont.systemFont(ofSize: 9)
        let headerFont = NSFont.boldSystemFont(ofSize: 9)
        var rowIndex = 0
        var page = 0
        while rowIndex < max(data.count, 1) {
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            page += 1
            (title as NSString).draw(at: NSPoint(x: margin, y: box.height - margin - 4),
                                     withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.darkGray])
            var y = table.maxY
            if data.isEmpty {
                ("(empty sheet)" as NSString).draw(at: NSPoint(x: margin, y: y - 16), withAttributes: [.font: font, .foregroundColor: NSColor.black])
                NSGraphicsContext.restoreGraphicsState()
                ctx.endPDFPage()
                break
            }
            while rowIndex < data.count {
                let row = data[rowIndex]
                let h = rowHeight(row, colW: colW, font: rowIndex == 0 ? headerFont : font)
                if y - h < table.minY { break }
                y -= h
                for c in 0..<cols {
                    let rect = CGRect(x: table.minX + CGFloat(c) * colW, y: y, width: colW, height: h)
                    ctx.setStrokeColor(CGColor(gray: 0.75, alpha: 1))
                    ctx.stroke(rect)
                    if rowIndex == 0 {
                        ctx.setFillColor(CGColor(gray: 0.94, alpha: 1))
                        ctx.fill(rect.insetBy(dx: 0.4, dy: 0.4))
                    }
                    let text = c < row.count ? row[c] : ""
                    let drawn = NSAttributedString(string: text, attributes: [
                        .font: rowIndex == 0 ? headerFont : font,
                        .foregroundColor: NSColor.black,
                    ])
                    drawn.draw(with: rect.insetBy(dx: 3, dy: 2), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                }
                rowIndex += 1
            }
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
            if page > 400 { break }
        }
        ctx.closePDF()
    }

    // MARK: Readers

    private static func readXLSX(_ src: URL) throws -> [[String]] {
        let strings = sharedStrings(src)
        let sheetPath = try firstSheetPath(src)
        let doc = try ZipBag.xml(src, sheetPath)
        var grid: [Int: [Int: String]] = [:]
        var maxRow = 0, maxCol = 0
        for node in ZipBag.nodes(doc, "c") {
            let ref = ZipBag.attr(node, "r") ?? ""
            let (col, row) = splitRef(ref)
            guard row > 0, col >= 0, row <= maxRows, col < maxCols else { continue }
            let value = cellValue(node, strings: strings)
            grid[row, default: [:]][col] = value
            maxRow = max(maxRow, row)
            maxCol = max(maxCol, col)
        }
        guard maxRow > 0 else { return [] }
        return (1...maxRow).map { r in
            (0...maxCol).map { c in grid[r]?[c] ?? "" }
        }.map(trimTrailingEmpty).filter { !$0.allSatisfy(\.isEmpty) }
    }

    private static func readODS(_ src: URL) throws -> [[String]] {
        let doc = try ZipBag.xml(src, "content.xml")
        guard let table = ZipBag.nodes(doc, "table").first else { throw YuzuError.unreadable(src.lastPathComponent) }
        var rows: [[String]] = []
        for rowNode in childElements(table, "table-row") {
            if rows.count >= maxRows { break }
            let rowRepeat = min(Int(ZipBag.attr(rowNode, "number-rows-repeated") ?? "1") ?? 1, maxRows - rows.count)
            var cells: [String] = []
            for cell in childElements(rowNode) where ["table-cell", "covered-table-cell"].contains(cell.localName ?? "") {
                if cells.count >= maxCols { break }
                let text = cellText(cell)
                let rep = min(Int(ZipBag.attr(cell, "number-columns-repeated") ?? "1") ?? 1, maxCols - cells.count)
                if text.isEmpty && rep > 1 {
                    // Trailing empty repeats pad the sheet; keep at most one so CSV stays usable.
                    if cells.isEmpty { cells.append("") }
                } else {
                    cells.append(contentsOf: Array(repeating: text, count: max(rep, 1)))
                }
            }
            let trimmed = trimTrailingEmpty(cells)
            if trimmed.allSatisfy(\.isEmpty) {
                if rowRepeat > 1 { continue }
                if !rows.isEmpty { rows.append([]) }
                continue
            }
            for _ in 0..<rowRepeat { rows.append(trimmed) }
        }
        while rows.last?.allSatisfy(\.isEmpty) == true { rows.removeLast() }
        return rows
    }

    private static func sharedStrings(_ src: URL) -> [String] {
        guard let doc = try? ZipBag.xml(src, "xl/sharedStrings.xml") else { return [] }
        return ZipBag.nodes(doc, "si").map { si in
            ZipBag.nodes(si, "t").compactMap(\.stringValue).joined()
        }
    }

    private static func firstSheetPath(_ src: URL) throws -> String {
        if let book = try? ZipBag.xml(src, "xl/workbook.xml"),
           let rels = try? ZipBag.xml(src, "xl/_rels/workbook.xml.rels"),
           let sheet = ZipBag.nodes(book, "sheet").first,
           let rid = ZipBag.attr(sheet, "id") ?? (sheet as? XMLElement)?.attribute(forName: "r:id")?.stringValue {
            for rel in ZipBag.nodes(rels, "Relationship") {
                if ZipBag.attr(rel, "Id") == rid, let target = ZipBag.attr(rel, "Target") {
                    let cleaned = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target.replacingOccurrences(of: "../", with: "")
                    return cleaned
                }
            }
        }
        if ZipBag.contains(src, "xl/worksheets/sheet1.xml") { return "xl/worksheets/sheet1.xml" }
        throw YuzuError.unreadable(src.lastPathComponent)
    }

    private static func cellValue(_ node: XMLNode, strings: [String]) -> String {
        let type = ZipBag.attr(node, "t") ?? "n"
        if type == "s", let idx = Int(ZipBag.nodes(node, "v").first?.stringValue ?? ""), strings.indices.contains(idx) {
            return strings[idx]
        }
        if type == "inlineStr" {
            return ZipBag.nodes(node, "t").compactMap(\.stringValue).joined()
        }
        if type == "b" { return (ZipBag.nodes(node, "v").first?.stringValue == "1") ? "TRUE" : "FALSE" }
        if let v = ZipBag.nodes(node, "v").first?.stringValue { return v }
        return ZipBag.nodes(node, "t").compactMap(\.stringValue).joined()
    }

    private static func cellText(_ cell: XMLElement) -> String {
        if let v = ZipBag.attr(cell, "value") ?? ZipBag.attr(cell, "date-value") ?? ZipBag.attr(cell, "boolean-value"),
           ZipBag.attr(cell, "value-type") != "string" {
            if ZipBag.attr(cell, "value-type") == "boolean" { return v == "true" ? "TRUE" : "FALSE" }
            if let shown = cell.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !shown.isEmpty { return shown }
            return v
        }
        let paras = childElements(cell, "p").map { paragraphText($0) }
        if !paras.isEmpty { return paras.joined(separator: "\n") }
        return cell.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func paragraphText(_ p: XMLElement) -> String {
        var out = ""
        func walk(_ node: XMLNode) {
            if node.kind == .text { out += node.stringValue ?? ""; return }
            let name = node.localName ?? ""
            if name == "s" {
                let n = Int(ZipBag.attr(node, "c") ?? "1") ?? 1
                out += String(repeating: " ", count: max(n, 1))
                return
            }
            if name == "tab" { out += "\t"; return }
            if name == "line-break" { out += "\n"; return }
            for child in node.children ?? [] { walk(child) }
        }
        walk(p)
        return out
    }

    // MARK: Writers

    private static func sheetXML(_ rows: [[String]]) -> String {
        var xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
        """
        for (r, row) in capped(rows).enumerated() {
            xml += "<row r=\"\(r + 1)\">"
            for (c, cell) in row.enumerated() {
                let ref = "\(colName(c))\(r + 1)"
                if cell.range(of: #"^-?\d+(\.\d+)?$"#, options: .regularExpression) != nil {
                    xml += "<c r=\"\(ref)\"><v>\(ZipBag.escape(cell))</v></c>"
                } else {
                    xml += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(ZipBag.escape(cell))</t></is></c>"
                }
            }
            xml += "</row>"
        }
        xml += "</sheetData></worksheet>"
        return xml
    }

    // MARK: Helpers

    private static func capped(_ rows: [[String]]) -> [[String]] {
        Array(rows.prefix(maxRows).map { Array($0.prefix(maxCols)) })
    }

    private static func trimTrailingEmpty(_ row: [String]) -> [String] {
        var r = row
        while r.last?.isEmpty == true { r.removeLast() }
        return r
    }

    private static func splitRef(_ ref: String) -> (Int, Int) {
        var col = 0, row = 0
        for ch in ref.uppercased() {
            if let v = ch.asciiValue, v >= 65 && v <= 90 { col = col * 26 + Int(v - 64) }
            else if let v = ch.wholeNumberValue { row = row * 10 + v }
        }
        return (max(col - 1, 0), row)
    }

    private static func colName(_ i: Int) -> String {
        var n = i + 1, s = ""
        while n > 0 {
            n -= 1
            s = String(UnicodeScalar(65 + n % 26)!) + s
            n /= 26
        }
        return s
    }

    private static func rowHeight(_ row: [String], colW: CGFloat, font: NSFont) -> CGFloat {
        let charsPerLine = max(Int(colW / 5.4), 6)
        let lines = row.map { cell -> Int in
            cell.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { sum, part in
                sum + max(1, Int(ceil(Double(part.count) / Double(charsPerLine))))
            }
        }.max() ?? 1
        return CGFloat(min(max(lines, 1), 6)) * (font.pointSize + 3) + 6
    }

    private static func childElements(_ node: XMLNode, _ local: String? = nil) -> [XMLElement] {
        (node.children ?? []).compactMap { child in
            guard let el = child as? XMLElement else { return nil }
            if let local, el.localName != local { return nil }
            return el
        }
    }
}
