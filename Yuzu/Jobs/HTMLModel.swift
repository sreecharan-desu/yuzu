import Foundation

/// Builds a document model from HTML so quotes, lists and links survive without a round trip through AppKit.
enum HTMLModel {
    static func model(from html: String, title: String) throws -> DocModel {
        let doc = try XMLDocument(xmlString: html, options: [.documentTidyHTML])
        let body = (try? doc.nodes(forXPath: "//*[local-name()='body']").first) ?? doc.rootElement()
        var blocks: [DocBlock] = []
        if let body { walk(body, into: &blocks, list: nil) }
        if blocks.isEmpty {
            let text = body?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty { blocks.append(DocBlock(kind: .p, runs: [DocRun(text: text)])) }
        }
        return DocModel(title: title, blocks: blocks)
    }

    static func model(fromMarkdown md: String, title: String) throws -> DocModel {
        try model(from: DocEngine.wrapHTML(Markdown.toHTML(md), title: title), title: title)
    }

    private static func walk(_ node: XMLNode, into blocks: inout [DocBlock], list: DocBlock.Kind?) {
        let name = (node.localName ?? "").lowercased()
        switch name {
        case "h1": blocks.append(DocBlock(kind: .h1, runs: runs(node))); return
        case "h2": blocks.append(DocBlock(kind: .h2, runs: runs(node))); return
        case "h3", "h4", "h5", "h6": blocks.append(DocBlock(kind: .h3, runs: runs(node))); return
        case "p":
            let r = runs(node)
            if !plain(r).isEmpty { blocks.append(DocBlock(kind: list ?? .p, runs: r)) }
            return
        case "blockquote":
            var inner: [DocBlock] = []
            for child in node.children ?? [] { walk(child, into: &inner, list: nil) }
            if inner.isEmpty {
                let r = runs(node)
                if !plain(r).isEmpty { blocks.append(DocBlock(kind: .quote, runs: r)) }
            } else {
                for b in inner { blocks.append(DocBlock(kind: .quote, runs: b.runs)) }
            }
            return
        case "pre":
            let text = node.stringValue ?? ""
            if !text.isEmpty { blocks.append(DocBlock(kind: .pre, runs: [DocRun(text: text, code: true)])) }
            return
        case "ul":
            for child in node.children ?? [] { walk(child, into: &blocks, list: .li) }
            return
        case "ol":
            for child in node.children ?? [] { walk(child, into: &blocks, list: .oli) }
            return
        case "li":
            let r = runs(node)
            if !plain(r).isEmpty { blocks.append(DocBlock(kind: list ?? .li, runs: r)) }
            return
        case "hr":
            return
        default:
            break
        }
        let children = node.children ?? []
        if children.isEmpty { return }
        let hasBlock = children.contains { child in
            ["p", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "blockquote", "pre", "div", "article", "section", "table"].contains((child.localName ?? "").lowercased())
        }
        if hasBlock || name == "body" || name == "article" || name == "div" || name == "section" || name == "html" || name.isEmpty {
            for child in children { walk(child, into: &blocks, list: list) }
        } else {
            let r = runs(node)
            if !plain(r).isEmpty { blocks.append(DocBlock(kind: list ?? .p, runs: r)) }
        }
    }

    private static func runs(_ node: XMLNode) -> [DocRun] {
        var out: [DocRun] = []
        collect(node, bold: false, italic: false, code: false, link: nil, into: &out)
        return merge(out)
    }

    private static func collect(_ node: XMLNode, bold: Bool, italic: Bool, code: Bool, link: String?, into out: inout [DocRun]) {
        if node.kind == .text {
            let text = node.stringValue ?? ""
            if !text.isEmpty { out.append(DocRun(text: text, bold: bold, italic: italic, code: code, link: link)) }
            return
        }
        let name = (node.localName ?? "").lowercased()
        if name == "br" { out.append(DocRun(text: "\n", bold: bold, italic: italic, code: code, link: link)); return }
        var b = bold, i = italic, c = code, l = link
        if name == "strong" || name == "b" { b = true }
        if name == "em" || name == "i" { i = true }
        if name == "code" { c = true }
        if name == "a", let href = (node as? XMLElement)?.attribute(forName: "href")?.stringValue {
            let safe = Markdown.safeHref(Markdown.escape(href))
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&quot;", with: "\"")
            l = safe == "#" ? nil : safe
        }
        for child in node.children ?? [] { collect(child, bold: b, italic: i, code: c, link: l, into: &out) }
    }

    private static func merge(_ runs: [DocRun]) -> [DocRun] {
        var out: [DocRun] = []
        for r in runs {
            if var last = out.last, last.bold == r.bold, last.italic == r.italic, last.code == r.code, last.link == r.link {
                last.text += r.text
                out[out.count - 1] = last
            } else {
                out.append(r)
            }
        }
        return out
    }

    private static func plain(_ runs: [DocRun]) -> String {
        runs.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
