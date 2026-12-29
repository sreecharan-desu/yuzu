import Foundation

/// SRT, WebVTT and plain text transcripts.
enum SubtitleEngine {
    struct Cue { var start: Double; var end: Double; var text: String }

    static func convert(_ src: URL, to t: Target, ctx: JobContext) throws -> URL {
        let cues = parse(try SheetEngine.readText(src))
        guard !cues.isEmpty else { throw YuzuError.unreadable(src.lastPathComponent) }
        let out: String
        switch t {
        case .srt:
            out = cues.enumerated().map { i, c in "\(i + 1)\n\(stamp(c.start, ",")) --> \(stamp(c.end, ","))\n\(c.text)\n" }
                .joined(separator: "\n")
        case .vtt:
            out = "WEBVTT\n\n" + cues.map { c in "\(stamp(c.start, ".")) --> \(stamp(c.end, "."))\n\(c.text)\n" }.joined(separator: "\n")
        case .txt:
            out = cues.map { transcript($0.text) }.joined(separator: "\n") + "\n"
        default: throw YuzuError.unsupported("\(t.title) is not available for subtitles.")
        }
        let dest = OutputNamer.destination(for: src, ext: t.ext)
        try out.write(to: dest, atomically: true, encoding: .utf8)
        return dest
    }

    private static func transcript(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)</?(?:b|i|u|s|font|ruby|rt|c|v|lang)(?:[.\s][^>]*)?>|<[\d:.]+:[\d:.]+>"#,
                                  with: "", options: .regularExpression)
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    static func parse(_ text: String) -> [Cue] {
        let input = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let normalized = input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var cues: [Cue] = []
        let linesByBlock = normalized.components(separatedBy: "\n").split {
            $0.trimmingCharacters(in: .whitespaces).isEmpty
        }
        for lines in linesByBlock {
            if input.hasPrefix("WEBVTT"), let first = lines.first,
               first == "NOTE" || first.hasPrefix("NOTE ") || first.hasPrefix("NOTE\t") { continue }
            guard let idx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[idx].components(separatedBy: "-->")
            guard parts.count == 2, let a = seconds(parts[0]),
                  let b = seconds(parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: .whitespaces).first ?? "") else { continue }
            let body = lines[(idx + 1)...].joined(separator: "\n")
            if b > a && !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { cues.append(Cue(start: a, end: b, text: body)) }
        }
        return cues
    }

    static func seconds(_ s: String) -> Double? {
        let parts = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        var total = 0.0
        for (index, part) in parts.enumerated() {
            let fields = part.split(separator: ".", omittingEmptySubsequences: false)
            guard fields.count == 1 || (index == parts.count - 1 && fields.count == 2),
                  fields.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
                  let value = Double(part), index == 0 || value < 60 else { return nil }
            total = total * 60 + value
        }
        guard Int(exactly: (total * 1000).rounded()) != nil else { return nil }
        return total
    }

    static func stamp(_ t: Double, _ sep: String) -> String {
        let ms = Int(exactly: (t * 1000).rounded()) ?? 0
        return String(format: "%02d:%02d:%02d\(sep)%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
    }
}
