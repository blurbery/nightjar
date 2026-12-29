import Foundation

/// An email's HTML, checked and cleaned once when it arrives, away from the main thread.
struct HTMLBody: Hashable, Sendable {
    let cleaned: String
    let hasRemoteImages: Bool
    /// Emails that choose their own colours were designed on white, so they stay on white. The rest follow light or dark mode.
    let followsDarkMode: Bool

    init(_ html: String) {
        var safe = "", from = html.startIndex, isRemote = false, isColoured = false
        Self.read(html) { words in
            let name = Self.name(words)
            if !isRemote, Self.pictures.contains(name) {
                isRemote = words.firstMatch(of: /\bsrc\s*=\s*(?:["']\s*)?(?:https?:)?\/\//.ignoresCase()) != nil
                    || words.range(of: "srcset", options: .caseInsensitive).map { words[$0.upperBound...].contains("//") } == true
            }
            if !isColoured { isColoured = name == "style" || words.firstMatch(of: /(?:bgcolor|color|background)(?:-color)?\s*[:=]/.ignoresCase()) != nil }
        } unsafe: { range in
            // A space takes its place, so what was on either side can't join up into another tag.
            safe += html[from..<range.lowerBound] + " "
            from = range.upperBound
        }
        // The original is kept too, for forwarding, and this way the two can share memory.
        cleaned = from == html.startIndex ? html : safe + html[from...]
        // The pass above ends a tag at the first ">", to be sure of removing the unsafe ones. That can be inside a description,
        // with the picture's address still to come, so these are read as a browser would.
        if !isRemote {
            HTMLTags.read(html) { tag in
                guard Self.pictures.contains(tag.name) else { return true }
                isRemote = tag.attributes.contains { name, value in
                    name == "src" && value.prefixMatch(of: /\s*(?:https?:)?\/\//.ignoresCase()) != nil || name == "srcset" && value.contains("//")
                }
                return !isRemote
            }
        }
        // These can be in a style sheet as well as in a tag.
        hasRemoteImages = isRemote || html.firstMatch(of: /(?:background\s*=|url\()\s*(?:["']\s*)?(?:https?:)?\/\//.ignoresCase()) != nil
        followsDarkMode = !isColoured
    }

    /// Tags that can contact a server, or redirect the page, without counting as loading an image.
    private static let unsafe: Set<String> = ["link", "meta", "base", "iframe", "object", "embed"]
    private static let pictures: Set<String> = ["img", "source"]
    private static func name(_ words: Substring) -> String { words.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }.lowercased() }

    /// Goes through the email once, however it is written, so a broken or hostile one can't take for ever. `tag` hears what
    /// is inside each tag. `unsafe` hears where each unsafe one is, even one written inside another tag, where browsers may
    /// not all agree. One that never closes reaches to the end, or it would swallow the start of whatever follows.
    private static func read(_ html: String, tag: (Substring) -> Void, unsafe: (Range<String.Index>) -> Void) {
        let text = html.utf8
        var open: String.Index?, bad: String.Index?
        for index in text.indices {
            if text[index] == UInt8(ascii: "<") {
                let next = text.index(after: index)
                guard bad == nil, next < text.endIndex, text[next] == UInt8(ascii: "/") || (text[next] | 0x20 >= 97 && text[next] | 0x20 <= 122) else { continue }
                if open == nil { open = next }
                // The longest of them has six letters.
                let start = html[next...].prefix(8)
                if Self.unsafe.contains(name(start)) { bad = index }
            } else if text[index] == UInt8(ascii: ">") {
                if let start = open { tag(html[start..<index]) }
                if let start = bad { unsafe(start..<text.index(after: index)) }
                (open, bad) = (nil, nil)
            }
        }
        if let start = open { tag(html[start...]) }
        if let start = bad { unsafe(start..<html.endIndex) }
    }

    /// Only emails designed on white are ever darkened. The rest follow dark mode by themselves.
    func page(loadsImages: Bool, isDarkened: Bool = false) -> String {
        let colors = followsDarkMode ? "color-scheme:light dark;background:transparent" : "color-scheme:light;background:#fff;color:#111"
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:\(loadsImages ? " https:; upgrade-insecure-requests" : ""); form-action 'none'; base-uri 'none'">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>html,body{\(colors);margin:0;font:17px/1.45 -apple-system,sans-serif;overflow-wrap:break-word}body{padding:8px;box-sizing:border-box}img{max-width:100%;height:auto}</style>
        \(isDarkened && !followsDarkMode ? DarkEmail.waiting : "")</head><body>\(cleaned)<style>html,body{height:auto!important;min-height:0!important}
        html.narrow table{width:100%!important;min-width:0!important;max-width:100%!important}
        html.narrow td,html.narrow th{width:auto!important;min-width:0!important}
        html.narrow div{min-width:0!important;max-width:100%!important}
        html.narrow img{max-width:100%!important;height:auto!important}</style></body></html>
        """
    }

    /// Finds web and email addresses in plain text, so they can be tapped.
    static func linked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        for match in detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [] {
            if let url = match.url, let range = Range(match.range, in: result) { result[range].link = url }
        }
        return result
    }
}
