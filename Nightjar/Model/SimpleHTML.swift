import Foundation

/// Turns the plain HTML that people's own emails use into text iOS can draw at once, without starting the web engine.
/// Anything with a layout, pictures or its own styling returns nil and is shown as a web page.
enum SimpleHTML {
    private static let blocks: Set<String> = ["div", "p", "ul", "ol", "li", "blockquote"]
    private static let inline: Set<String> = ["span", "a", "b", "strong", "i", "em", "u", "br", "wbr", "html", "body", "head"]

    static func text(_ html: String) -> AttributedString? {
        guard html.utf8.count < 60_000 else { return nil }
        var result = AttributedString(), line = "", links: [URL?] = [], lists: [Int?] = [], bold = 0, italic = 0, quote = 0, pendingBreaks = 0
        var rest = html[...]

        func flush() {
            guard !line.isEmpty else { return }
            var piece = AttributedString(line.unescapingHTML)
            line = ""
            if let link = links.last(where: { $0 != nil }) ?? nil { piece.link = link }
            if bold > 0 || italic > 0 {
                piece.inlinePresentationIntent = bold > 0 ? (italic > 0 ? [.stronglyEmphasized, .emphasized] : .stronglyEmphasized) : .emphasized
            }
            result += piece
        }
        func newline(_ count: Int) {
            flush()
            if !result.characters.isEmpty { pendingBreaks = max(pendingBreaks, count) }
        }
        func add(_ text: Substring) {
            // Runs of spaces and line breaks in HTML mean one space.
            var words = String(text.replacing(/\s+/, with: " "))
            if pendingBreaks > 0 || result.characters.isEmpty && line.isEmpty { words = String(words.drop { $0 == " " }) }
            guard !words.isEmpty else { return }
            if pendingBreaks > 0 {
                result += AttributedString(String(repeating: "\n", count: pendingBreaks) + String(repeating: "> ", count: quote))
                pendingBreaks = 0
            }
            line += words
        }

        while let open = rest.firstIndex(of: "<") {
            add(rest[..<open])
            rest = rest[open...]
            if rest.hasPrefix("<!--") {
                guard let end = rest.firstRange(of: "-->") else { return nil }
                rest = rest[end.upperBound...]
                continue
            }
            guard let close = rest.firstIndex(of: ">") else { return nil }
            let tag = rest[rest.index(after: open)..<close]
            rest = rest[rest.index(after: close)...]
            if tag.hasPrefix("!") { continue }
            // A ">" inside quotes would cut the tag short.
            guard tag.count(where: { $0 == "\"" }).isMultiple(of: 2), tag.count(where: { $0 == "'" }).isMultiple(of: 2) else { return nil }
            let isEnd = tag.hasPrefix("/"), name = tag.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }.lowercased()
            guard blocks.contains(name) || inline.contains(name) else { return nil }
            // Colours, sizes and pictures chosen by the sender are kept by showing the web page instead.
            if tag.firstMatch(of: /\s(?:style|background|bgcolor|color|align)\s*=/.ignoresCase()) != nil { return nil }
            switch name {
            case "br": flush(); if !result.characters.isEmpty || pendingBreaks > 0 { pendingBreaks += 1 }
            case "p": newline(2)
            case "blockquote": newline(2); quote = max(0, quote + (isEnd ? -1 : 1))
            case "li":
                newline(1)
                if isEnd { break }
                if tag.firstMatch(of: /\svalue\s*=/.ignoresCase()) != nil { return nil }
                // The number so far, or nil in a list with bullets.
                if let last = lists.last, let number = last { lists[lists.count - 1] = number + 1; add("\(number + 1). ") } else { add("• ") }
            case "ul", "ol":
                newline(1)
                // Numbers that start somewhere else, count down or are letters are left to the web page.
                if name == "ol", tag.firstMatch(of: /\s(?:start|type|reversed)\b/.ignoresCase()) != nil { return nil }
                if isEnd { _ = lists.popLast() } else { lists.append(name == "ol" ? 0 : nil) }
            case "div": newline(1)
            case "a":
                flush()
                if isEnd { _ = links.popLast() } else {
                    guard links.isEmpty else { return nil }
                    // Only links that can be read in one way. The web engine handles the rest.
                    guard tag.wholeMatch(of: /a(?:\s+[a-z][a-z0-9_:-]*\s*=\s*(?:"[^"]*"|'[^']*'))*\s*/.ignoresCase()) != nil else { return nil }
                    let attributes = tag.matches(of: /\s([a-z][a-z0-9_:-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')/.ignoresCase())
                    let address = attributes.first { $0.1.lowercased() == "href" }.flatMap { $0.2 ?? $0.3 }
                    let target = address.map { String($0).unescapingHTML }
                    // A character written in a way this doesn't know would change where the link goes.
                    if target?.firstMatch(of: /&#|&[a-zA-Z0-9]+(?:$|[^=a-zA-Z0-9])/) != nil { return nil }
                    let url = target.flatMap(URL.init)
                    links.append(["https", "http", "mailto", "tel"].contains(url?.scheme?.lowercased() ?? "") ? url : nil)
                }
            case "b", "strong": flush(); bold = max(0, bold + (isEnd ? -1 : 1))
            case "i", "em": flush(); italic = max(0, italic + (isEnd ? -1 : 1))
            default: break
            }
        }
        add(rest)
        flush()
        return result.characters.isEmpty ? nil : result
    }
}
