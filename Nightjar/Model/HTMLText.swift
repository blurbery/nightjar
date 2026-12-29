import Foundation

/// The words in an email's HTML, laid out so they can be read without it. Used when an email came with no plain text of its own.
enum HTMLText {
    private static let lines: Set<Substring> = ["div", "tr", "li", "section", "article", "header", "footer", "center", "dt", "dd", "hr", "address"]
    private static let blocks: Set<Substring> = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "table", "ul", "ol", "blockquote", "pre", "dl"]
    /// Their contents aren't meant to be read.
    private static let hidden: Set<Substring> = ["style", "script", "title", "template"]

    static func plain(_ html: String) -> String {
        var result = "", breaks = 0, hasSpace = false, link: (address: String, start: Int)?
        var rest = html[...]

        func add(_ words: some StringProtocol) {
            guard !words.isEmpty else { return }
            if !result.isEmpty { result += breaks > 0 ? String(repeating: "\n", count: min(breaks, 2)) : hasSpace ? " " : "" }
            (breaks, hasSpace) = (0, false)
            result += words
        }
        func read(_ text: Substring) {
            guard !text.isEmpty else { return }
            // Runs of spaces and line breaks in HTML mean one space.
            let words = String(text).unescapingHTML.replacing(/[\s\u{a0}]+/, with: " ")
            if words.hasPrefix(" ") { hasSpace = true }
            add(words.trimmingCharacters(in: .whitespaces))
            if words.hasSuffix(" ") { hasSpace = true }
        }
        func newline(_ count: Int) { breaks = max(breaks, count) }

        while let open = rest.firstIndex(of: "<") {
            read(rest[..<open])
            rest = rest[open...]
            if rest.hasPrefix("<!--") {
                guard let end = rest.range(of: "-->") else { rest = ""; break }
                rest = rest[end.upperBound...]
                continue
            }
            let isTag = rest.dropFirst().first.map { $0.isLetter || $0 == "/" || $0 == "!" || $0 == "?" } ?? false
            guard !isTag || rest.utf8.contains(UInt8(ascii: ">")) else {
                // Cut off in the middle of a tag, so there are no more words.
                rest = ""
                break
            }
            guard isTag, let close = end(of: rest) else {
                // Only a "less than" sign.
                read("&lt;")
                rest = rest.dropFirst()
                continue
            }
            let tag = rest[rest.index(after: open)..<close]
            rest = rest[rest.index(after: close)...]
            let isEnd = tag.hasPrefix("/"), name = Substring(tag.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }.lowercased())
            if hidden.contains(name), !isEnd {
                guard let end = rest.range(of: "</\(name)", options: .caseInsensitive) else { rest = ""; break }
                rest = rest[end.lowerBound...]
                continue
            }
            switch name {
            case "br": breaks += 1
            case "td", "th": hasSpace = true
            case "img": if let words = attribute("alt", of: tag) { read(words[...]) }
            case "a":
                if isEnd {
                    // Long addresses are only for tracking, and the design still has them.
                    if let link, link.address.count <= 200, !Substring(result.utf8.dropFirst(link.start)).contains(link.address) { hasSpace = true; add("(\(link.address))") }
                    link = nil
                } else { link = attribute("href", of: tag).flatMap { $0.lowercased().hasPrefix("http") ? ($0.unescapingHTML, result.utf8.count) : nil } }
            case _ where blocks.contains(name): newline(2)
            case _ where lines.contains(name):
                newline(1)
                if name == "li", !isEnd { add("•"); hasSpace = true }
            default: break
            }
        }
        read(rest)
        return result
    }

    /// The end of the tag this starts with, not counting a ">" inside quotes. A quote that never closes doesn't count.
    private static func end(of text: Substring) -> Substring.Index? {
        let bytes = text.utf8, close = UInt8(ascii: ">")
        var from = bytes.startIndex
        // From quote to quote, because a picture written into a tag can be millions of letters long.
        while let next = bytes[from...].firstIndex(where: { $0 == close || $0 == UInt8(ascii: "\"") || $0 == UInt8(ascii: "'") }) {
            if bytes[next] == close { return next }
            guard let other = bytes[bytes.index(after: next)...].firstIndex(of: bytes[next]) else { return bytes[next...].firstIndex(of: close) }
            from = bytes.index(after: other)
        }
        return bytes.firstIndex(of: close)
    }

    private static func attribute(_ name: String, of tag: Substring) -> String? {
        tag.matches(of: /\s([a-zA-Z-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/).first { $0.1.lowercased() == name }.flatMap { $0.2 ?? $0.3 ?? $0.4 }.map(String.init)
    }
}
