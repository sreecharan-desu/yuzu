import Foundation

/// Readiness report for the engines a conversion may need.
public enum Doctor {
    public struct Item: Equatable, Sendable {
        public var name: String
        public var found: String?
        public var hint: String?
        public var optional: Bool

        public init(name: String, found: String?, hint: String?, optional: Bool = false) {
            self.name = name
            self.found = found
            self.hint = hint
            self.optional = optional
        }
    }

    public static func items(tools: Tools = .detect()) -> [Item] {
        #if os(Windows)
        let zip = tools.path("zip") ?? tools.path("tar")
        let unzip = tools.path("unzip") ?? tools.path("tar")
        #else
        let zip = tools.path("zip")
        let unzip = tools.path("unzip")
        #endif
        var items: [Item] = [
            Item(name: "imagemagick", found: tools.imageMagick, hint: Tools.installHint["magick"], optional: {
                #if os(Windows)
                return true
                #else
                return false
                #endif
            }()),
            Item(name: "rsvg-convert", found: tools.path("rsvg-convert"), hint: Tools.installHint["rsvg-convert"], optional: {
                #if os(Windows)
                return true
                #else
                return false
                #endif
            }()),
            Item(name: "heic", found: tools.capabilities.heic ? (Tools.heicDecoder() ?? "installed") : nil, hint: Tools.installHint["heic"], optional: {
                #if os(Windows)
                return true
                #else
                return false
                #endif
            }()),
            Item(name: "avif", found: tools.capabilities.avif ? (Tools.avifEncoder() ?? "installed") : nil, hint: Tools.installHint["avif"], optional: {
                #if os(Windows)
                return true
                #else
                return false
                #endif
            }()),
            Item(name: "ffmpeg", found: tools.path("ffmpeg"), hint: Tools.installHint["ffmpeg"]),
            Item(name: "pandoc", found: tools.path("pandoc"), hint: Tools.installHint["pandoc"]),
            Item(name: "soffice", found: tools.office, hint: Tools.installHint["soffice"]),
        ]
        if tools.office != nil {
            items.append(Item(name: "libreoffice-writer", found: tools.capabilities.writer ? "installed" : nil, hint: Tools.installHint["libreoffice-writer"]))
            items.append(Item(name: "libreoffice-calc", found: tools.capabilities.calc ? "installed" : nil, hint: Tools.installHint["libreoffice-calc"]))
            items.append(Item(name: "libreoffice-impress", found: tools.capabilities.impress ? "installed" : nil, hint: Tools.installHint["libreoffice-impress"]))
        }
        items += [
            Item(name: "pdftoppm", found: tools.path("pdftoppm"), hint: Tools.installHint["pdftoppm"]),
            Item(name: "pdftotext", found: tools.path("pdftotext"), hint: Tools.installHint["pdftotext"]),
            Item(name: "zip", found: zip, hint: Tools.installHint["zip"]),
            Item(name: "unzip", found: unzip, hint: Tools.installHint["unzip"]),
            Item(name: "tar", found: tools.path("tar"), hint: Tools.installHint["tar"]),
            Item(name: "format picker", found: tools.path("zenity") ?? tools.path("kdialog"), hint: "sudo apt install zenity", optional: true),
            Item(name: "notify-send", found: tools.path("notify-send"), hint: "sudo apt install libnotify-bin", optional: true),
        ]
        return items
    }

    public static func render(_ items: [Item]) -> String {
        var lines: [String] = []
        for item in items {
            if let found = item.found {
                lines.append(pad("ok", item.name) + found)
            } else if item.optional {
                lines.append(pad("optional", item.name) + "missing" + hintSuffix(item.hint))
            } else {
                lines.append(pad("missing", item.name) + hintSuffix(item.hint).trimmingCharacters(in: .whitespaces))
            }
        }
        let missing = items.filter { !$0.optional && $0.found == nil }.map(\.name)
        if missing.isEmpty {
            lines.append("ready    every conversion engine is installed")
        } else {
            lines.append("yuzu still converts formats whose engines are installed")
            lines.append("missing  " + missing.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }

    public static func complete(_ items: [Item]) -> Bool {
        items.allSatisfy { $0.optional || $0.found != nil }
    }

    private static func pad(_ status: String, _ name: String) -> String {
        let left = status.padding(toLength: 9, withPad: " ", startingAt: 0)
        let label = name.padding(toLength: 20, withPad: " ", startingAt: 0)
        return left + label
    }

    private static func hintSuffix(_ hint: String?) -> String {
        hint.map { "  (\($0))" } ?? ""
    }
}
