import Foundation

/// An email's HTML, checked and cleaned once when it arrives, away from the main thread.
struct HTMLBody: Hashable, Sendable {
    let cleaned: String
    let hasRemoteImages: Bool
    /// Emails that choose their own colours were designed on white, so they stay on white. The rest follow light or dark mode.
    let followsDarkMode: Bool

    init(_ html: String) {
        // These tags can contact a server, or redirect the page, without counting as loading an image.
        let safe = html.replacing(/<\/?(?:link|meta|base|iframe|object|embed)\b[^>]*>/.ignoresCase(), with: "")
        // The original is kept too, for forwarding, and this way the two can share memory.
        cleaned = safe == html ? html : safe
        hasRemoteImages = html.firstMatch(of: /<(?:img|source)[^>]+srcset\s*=[^>]*(?:https?:)?\/\/|<(?:img|source)[^>]+src(?:set)?\s*=\s*["']?\s*(?:https?:)?\/\/|background\s*=\s*["']?\s*(?:https?:)?\/\/|url\(\s*["']?\s*(?:https?:)?\/\//.ignoresCase()) != nil
        followsDarkMode = html.firstMatch(of: /<style|<[^>]+(?:bgcolor|color|background)(?:-color)?\s*[:=]/.ignoresCase()) == nil
    }

    func page(loadsImages: Bool) -> String {
        let colors = followsDarkMode ? "color-scheme:light dark;background:transparent" : "color-scheme:light;background:#fff;color:#111"
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:\(loadsImages ? " https:; upgrade-insecure-requests" : ""); form-action 'none'; base-uri 'none'">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>html,body{\(colors);margin:0;font:17px/1.45 -apple-system,sans-serif;overflow-wrap:break-word}body{padding:8px;box-sizing:border-box}img{max-width:100%;height:auto}</style>
        </head><body>\(cleaned)<style>html,body{height:auto!important;min-height:0!important}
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
