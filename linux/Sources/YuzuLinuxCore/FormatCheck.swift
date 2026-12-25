import Foundation

/// Confirms a helper wrote the format the file name claims. ImageMagick 6 exits 0 and
/// writes the source codec when it has no encoder, which would otherwise look like success.
enum FormatCheck {
    static func matches(_ url: URL, target: Target) -> Bool {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]), !data.isEmpty else { return false }
        switch target {
        case .png, .pngPages: return data.starts(with: [0x89, 0x50, 0x4E, 0x47])
        case .jpg, .jpgPages: return data.count >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF
        case .gif: return data.starts(with: Array("GIF8".utf8))
        case .bmp: return data.starts(with: Array("BM".utf8))
        case .tiff: return data.starts(with: [0x49, 0x49, 0x2A, 0x00]) || data.starts(with: [0x4D, 0x4D, 0x00, 0x2A])
        case .webp: return data.count >= 12 && data.starts(with: Array("RIFF".utf8)) && data[8..<12].elementsEqual(Array("WEBP".utf8))
        case .avif: return isAVIF(data)
        case .pdf: return data.starts(with: Array("%PDF".utf8))
        case .docx, .xlsx, .pptx, .odt, .ods, .odp, .epub, .zip:
            return data.starts(with: [0x50, 0x4B])
        default:
            return true
        }
    }

    static func isAVIF(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let brand = data[4..<8]
        guard brand.elementsEqual(Array("ftyp".utf8)) else { return false }
        let major = String(decoding: data[8..<12], as: UTF8.self)
        return ["avif", "avis", "avio"].contains(major)
    }

    static func describe(_ url: URL) -> String {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]), data.count >= 4 else { return "empty or unreadable" }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if data[0] == 0xFF && data[1] == 0xD8 { return "jpeg" }
        if data.starts(with: Array("GIF8".utf8)) { return "gif" }
        if data.starts(with: Array("BM".utf8)) { return "bmp" }
        if data.starts(with: Array("%PDF".utf8)) { return "pdf" }
        if data.starts(with: [0x50, 0x4B]) { return "zip" }
        if isAVIF(data) { return "avif" }
        return "unrecognized"
    }
}
