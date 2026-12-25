import Foundation

/// Spreadsheets and presentations. Common formats convert natively; LibreOffice is used when present for layout.
enum SheetEngine {
    static func convert(_ src: URL, to t: Target, ctx: JobContext) throws -> URL {
        let ext = src.pathExtension.lowercased()
        let isText = ext == "csv" || ext == "tsv"
        let infilter: String? = isText ? (ext == "tsv" ? "CSV:9,34,76,1" : "CSV:44,34,76,1") : nil
        switch t {
        case .csv, .tsv:
            let sep = t == .tsv ? "\t" : ","
            if isText {
                let rows = parse(try readText(src), separator: ext == "tsv" ? "\t" : ",")
                let dest = OutputNamer.destination(for: src, ext: t.ext)
                try csvText(rows: rows, separator: sep).write(to: dest, atomically: true, encoding: .utf8)
                return dest
            }
            return try officeOrNative(src, ctx: ctx, native: SheetNative.canRead(ext) || SlideNative.iWorkPreviewPDF(src) != nil, libreOffice: {
                let code = t == .tsv ? 9 : 44
                let out = try OfficeEngine.soffice(src, to: "csv:Text - txt - csv (StarCalc):\(code),34,76,1", ext: "csv", ctx: ctx)
                defer { Scratch.cleanupJob(containing: out) }
                return try OutputNamer.deliver(out, for: src, ext: t.ext)
            }, fallback: {
                let rows = try sheetRows(src)
                let dest = OutputNamer.destination(for: src, ext: t.ext)
                try SheetNative.writeCSV(rows, to: dest, separator: sep)
                return dest
            })
        case .xlsx:
            return try officeOrNative(src, ctx: ctx, native: SheetNative.canRead(ext), libreOffice: {
                try OfficeEngine.sofficeDeliver(src, to: "xlsx:Calc MS Excel 2007 XML", ext: "xlsx", infilter: infilter, ctx: ctx)
            }, fallback: {
                let dest = OutputNamer.destination(for: src, ext: "xlsx")
                try SheetNative.writeXLSX(try sheetRows(src), to: dest)
                return dest
            })
        case .ods:
            return try officeOrNative(src, ctx: ctx, native: SheetNative.canRead(ext), libreOffice: {
                try OfficeEngine.sofficeDeliver(src, to: "ods", ext: "ods", infilter: infilter, ctx: ctx)
            }, fallback: {
                let dest = OutputNamer.destination(for: src, ext: "ods")
                try SheetNative.writeODS(try sheetRows(src), to: dest)
                return dest
            })
        case .pdf:
            return try officeOrNative(src, ctx: ctx, native: SheetNative.canRead(ext), libreOffice: {
                try OfficeEngine.sofficeDeliver(src, to: "pdf:calc_pdf_Export", ext: "pdf", infilter: infilter, ctx: ctx)
            }, fallback: {
                let dest = OutputNamer.destination(for: src, ext: "pdf")
                try SheetNative.writePDF(try sheetRows(src), to: dest, title: src.deletingPathExtension().lastPathComponent)
                return dest
            })
        case .numbers:
            // Numbers opens CSV and Excel directly; other sheets become Excel first.
            return try OfficeEngine.toIWork(src, target: .numbers, ctx: ctx, intermediate: ["csv", "xlsx", "xls", "tsv"].contains(ext) ? nil : { s in
                if ToolLocator.soffice != nil {
                    return try OfficeEngine.soffice(s, to: "xlsx:Calc MS Excel 2007 XML", ext: "xlsx", ctx: ctx)
                }
                let dir = try Scratch.dir("numbers")
                let tmp = dir.appendingPathComponent(s.deletingPathExtension().lastPathComponent).appendingPathExtension("xlsx")
                try SheetNative.writeXLSX(try sheetRows(s), to: tmp)
                return tmp
            })
        default: throw YuzuError.unsupported("\(t.title) is not available for spreadsheets.")
        }
    }

    static func slides(_ src: URL, to t: Target, ctx: JobContext) throws -> URL {
        let ext = src.pathExtension.lowercased()
        switch t {
        case .pdf:
            return try officeOrNative(src, ctx: ctx, native: canReadSlides(src), libreOffice: {
                try OfficeEngine.sofficeDeliver(src, to: "pdf:impress_pdf_Export", ext: "pdf", ctx: ctx)
            }, fallback: {
                let dest = OutputNamer.destination(for: src, ext: "pdf")
                try slidesPDF(src, to: dest, ctx: ctx)
                return dest
            })
        case .pptx:
            return try officeOrNative(src, ctx: ctx, native: canReadSlides(src), libreOffice: {
                try OfficeEngine.sofficeDeliver(src, to: "pptx:Impress MS PowerPoint 2007 XML", ext: "pptx", ctx: ctx)
            }, fallback: {
                let dest = OutputNamer.destination(for: src, ext: "pptx")
                try SlideNative.writePPTX(try slideDeck(src), to: dest)
                return dest
            })
        case .odp:
            return try officeOrNative(src, ctx: ctx, native: canReadSlides(src), libreOffice: {
                try OfficeEngine.sofficeDeliver(src, to: "odp", ext: "odp", ctx: ctx)
            }, fallback: {
                let dest = OutputNamer.destination(for: src, ext: "odp")
                try SlideNative.writeODP(try slideDeck(src), to: dest)
                return dest
            })
        case .pngPages, .jpgPages:
            let pdf: URL
            var cleanupPDF: URL?
            if ToolLocator.soffice != nil, ["ppt", "pptx", "odp", "key"].contains(ext) {
                do {
                    pdf = try OfficeEngine.soffice(src, to: "pdf:impress_pdf_Export", ext: "pdf", ctx: ctx)
                    cleanupPDF = pdf
                } catch YuzuError.cancelled {
                    throw YuzuError.cancelled
                } catch {
                    let dir = try Scratch.dir("slides-pdf")
                    pdf = dir.appendingPathComponent(src.deletingPathExtension().lastPathComponent).appendingPathExtension("pdf")
                    try slidesPDF(src, to: pdf, ctx: ctx)
                    cleanupPDF = dir
                }
            } else {
                let dir = try Scratch.dir("slides-pdf")
                pdf = dir.appendingPathComponent(src.deletingPathExtension().lastPathComponent).appendingPathExtension("pdf")
                try slidesPDF(src, to: pdf, ctx: ctx)
                cleanupPDF = dir
            }
            defer { if let cleanupPDF { Scratch.cleanupJob(containing: cleanupPDF) } }
            let out = try PDFEngine.renderPages(pdf, png: t == .pngPages, ctx: ctx)
            let isDir = (try? out.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let final = isDir ? OutputNamer.folder(for: src, suffix: "slides")
                              : OutputNamer.destination(for: src, ext: out.pathExtension)
            try FileManager.default.moveItem(at: out, to: final)
            return final
        case .key:
            return try OfficeEngine.toIWork(src, target: .key, ctx: ctx, intermediate: ["pptx", "ppt"].contains(ext) ? nil : { s in
                if ToolLocator.soffice != nil {
                    return try OfficeEngine.soffice(s, to: "pptx:Impress MS PowerPoint 2007 XML", ext: "pptx", ctx: ctx)
                }
                let dir = try Scratch.dir("key")
                let tmp = dir.appendingPathComponent(s.deletingPathExtension().lastPathComponent).appendingPathExtension("pptx")
                try SlideNative.writePPTX(try slideDeck(s), to: tmp)
                return tmp
            })
        default: throw YuzuError.unsupported("\(t.title) is not available for presentations.")
        }
    }

    private static func sheetRows(_ src: URL) throws -> [[String]] {
        if SheetNative.canRead(src.pathExtension.lowercased()) { return try SheetNative.rows(from: src) }
        if let pdf = SlideNative.iWorkPreviewPDF(src) {
            defer { Scratch.cleanupJob(containing: pdf) }
            return PDFEngine.tableRows(try DocEngine.pdfText(pdf).string)
        }
        throw YuzuError.missingTool("soffice")
    }

    private static func canReadSlides(_ src: URL) -> Bool {
        let ext = src.pathExtension.lowercased()
        return SlideNative.canRead(ext) || SlideNative.iWorkPreviewPDF(src) != nil || ext == "key"
    }

    private static func slideDeck(_ src: URL) throws -> [SlideNative.Slide] {
        if SlideNative.canRead(src.pathExtension.lowercased()) { return try SlideNative.slides(from: src) }
        if let pdf = SlideNative.iWorkPreviewPDF(src) {
            defer { Scratch.cleanupJob(containing: pdf) }
            let text = try DocEngine.pdfText(pdf).string
            let pages = text.components(separatedBy: "\u{0C}").map { page in
                SlideNative.Slide(lines: page.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            }.filter { !$0.lines.isEmpty }
            if !pages.isEmpty { return pages }
        }
        throw YuzuError.missingTool("soffice")
    }

    private static func slidesPDF(_ src: URL, to dest: URL, ctx: JobContext) throws {
        if src.pathExtension.lowercased() == "key", let pdf = SlideNative.iWorkPreviewPDF(src) {
            defer { Scratch.cleanupJob(containing: pdf) }
            try FileManager.default.copyItem(at: pdf, to: dest)
            return
        }
        try SlideNative.writePDF(from: src, to: dest, ctx: ctx)
    }

    /// Uses LibreOffice when it is installed, then falls back to the built-in converter.
    private static func officeOrNative(_ src: URL, ctx: JobContext, native: Bool,
                                       libreOffice: () throws -> URL, fallback: () throws -> URL) throws -> URL {
        if ToolLocator.soffice != nil {
            do { return try libreOffice() }
            catch YuzuError.cancelled { throw YuzuError.cancelled }
            catch {
                if native { return try fallback() }
                throw error
            }
        }
        if native { return try fallback() }
        throw YuzuError.missingTool("soffice")
    }

    // MARK: CSV

    static func readText(_ url: URL) throws -> String {
        if let s = try? String(contentsOf: url, encoding: .utf8) { return s }
        return try String(contentsOf: url, encoding: .isoLatin1)
    }

    /// RFC 4180 parser (quotes, doubled quotes, embedded separators and newlines).
    static func parse(_ text: String, separator: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var chars = text.hasPrefix("\u{FEFF}") ? Substring(text.dropFirst()) : Substring(text)
        while let c = chars.first {
            chars = chars.dropFirst()
            if quoted {
                if c == "\"" {
                    if chars.first == "\"" { field.append("\""); chars = chars.dropFirst() } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"" && field.isEmpty {
                quoted = true
            } else if c == separator {
                row.append(field); field = ""
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                row.append(field); rows.append(row); row = []; field = ""
            } else {
                field.append(c)
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    static func csvText(rows: [[String]], separator: String) -> String {
        rows.map { row in
            row.map { f in
                let needs = f.contains(separator) || f.contains("\"") || f.contains("\n") || f.contains("\r")
                return needs ? "\"" + f.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : f
            }.joined(separator: separator)
        }.joined(separator: "\n") + "\n"
    }
}
