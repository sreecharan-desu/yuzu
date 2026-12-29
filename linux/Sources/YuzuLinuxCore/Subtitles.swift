import Foundation

/// SRT, WebVTT and plain text transcripts. same parsing rules as SubtitleEngine in the mac app.
public enum Subtitles {
    public struct Cue: Equatable, Sendable {
        public var start: Double, end: Double, text: String
        public init(start: Double, end: Double, text: String) { self.start = start; self.end = end; self.text = text }
    }

    private static func transcript(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)</?(?:b|i|u|s|font|ruby|rt|c|v|lang)(?:[.\s][^>]*)?>|<[\d:.]+:[\d:.]+>"#,
                                  with: "", options: .regularExpression)
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    public static func parse(_ text: String) -> [Cue] {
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

    public static func seconds(_ s: String) -> Double? {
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

    public static func stamp(_ t: Double, _ sep: String) -> String {
        let ms = Int(exactly: (t * 1000).rounded()) ?? 0
        func pad(_ n: Int, _ w: Int) -> String { let s = String(n); return String(repeating: "0", count: max(0, w - s.count)) + s }
        return "\(pad(ms / 3_600_000, 2)):\(pad((ms / 60_000) % 60, 2)):\(pad((ms / 1000) % 60, 2))\(sep)\(pad(ms % 1000, 3))"
    }

    public static func render(_ cues: [Cue], as t: Target) -> String? {
        switch t {
        case .srt:
            return cues.enumerated().map { i, c in "\(i + 1)\n\(stamp(c.start, ",")) --> \(stamp(c.end, ","))\n\(c.text)\n" }
                .joined(separator: "\n")
        case .vtt:
            return "WEBVTT\n\n" + cues.map { c in "\(stamp(c.start, ".")) --> \(stamp(c.end, "."))\n\(c.text)\n" }.joined(separator: "\n")
        case .txt:
            return cues.map { transcript($0.text) }
                .joined(separator: "\n") + "\n"
        default: return nil
        }
    }
}
