import Foundation

/// Reads an email's tags the way a browser does, so a ">" or an example inside a quoted description isn't taken for the
/// real thing. Goes through once, so a broken or hostile email can't take for ever.
enum HTMLTags {
    struct Tag {
        /// In small letters, as are the names of its attributes.
        let name: String
        var attributes: [(name: String, value: String)] = []
        /// What a style sheet says. Only `<style>` has one.
        var styles = ""
    }

    /// Hands over each opening tag in turn, until `body` returns false.
    static func read(_ html: String, _ body: (Tag) -> Bool) {
        let bytes = Array(html.utf8)
        var at = 0
        func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }
        func isLetter(_ byte: UInt8) -> Bool { (97...122).contains(byte | 0x20) }
        func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        func starts(_ words: String, at index: Int) -> Bool { index + words.utf8.count <= bytes.count && zip(bytes[index...], words.utf8).allSatisfy { $0 == $1 || isLetter($0) && $0 | 0x20 == $1 } }
        /// Where these words, in small letters, come next.
        func find(_ words: String, from start: Int) -> Int? {
            let first = words.utf8.first
            var index = start
            while index < bytes.count {
                if bytes[index] == first, starts(words, at: index) { return index }
                index += 1
            }
            return nil
        }

        while at < bytes.count {
            guard bytes[at] == UInt8(ascii: "<"), at + 1 < bytes.count else { at += 1; continue }
            if starts("<!--", at: at) {
                guard let end = find("-->", from: at + 2) else { return }
                at = end + 3
                continue
            }
            let isEnd = bytes[at + 1] == UInt8(ascii: "/"), start = at + (isEnd ? 2 : 1)
            guard start < bytes.count, isLetter(bytes[start]) else { at += 1; continue }
            at = start
            while at < bytes.count, !isSpace(bytes[at]), bytes[at] != UInt8(ascii: ">"), bytes[at] != UInt8(ascii: "/") { at += 1 }
            var tag = Tag(name: text(start..<at).lowercased())
            while at < bytes.count, bytes[at] != UInt8(ascii: ">") {
                if isSpace(bytes[at]) || bytes[at] == UInt8(ascii: "/") { at += 1; continue }
                let name = at
                at += 1
                while at < bytes.count, !isSpace(bytes[at]), ![UInt8(ascii: "="), UInt8(ascii: ">"), UInt8(ascii: "/")].contains(bytes[at]) { at += 1 }
                let nameEnd = at
                while at < bytes.count, isSpace(bytes[at]) { at += 1 }
                guard at < bytes.count, bytes[at] == UInt8(ascii: "=") else { continue }
                at += 1
                while at < bytes.count, isSpace(bytes[at]) { at += 1 }
                guard at < bytes.count else { break }
                let quote = bytes[at], isQuoted = quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'")
                if isQuoted { at += 1 }
                let value = at
                while at < bytes.count, isQuoted ? bytes[at] != quote : !isSpace(bytes[at]) && bytes[at] != UInt8(ascii: ">") { at += 1 }
                if !isEnd { tag.attributes.append((text(name..<nameEnd).lowercased(), text(value..<at).unescapingHTML)) }
                if isQuoted, at < bytes.count { at += 1 }
            }
            // One that never closes is never drawn.
            guard at < bytes.count else { return }
            guard !isEnd else { continue }
            // Inside these, a "<" is only a letter.
            if ["style", "script", "title", "textarea"].contains(tag.name) {
                let inside = min(at + 1, bytes.count), close = "</\(tag.name)"
                var end = find(close, from: inside) ?? bytes.count
                // Only its own name ends it, not a longer one that starts the same, such as "</stylesheet>".
                while end + close.utf8.count < bytes.count, case let next = bytes[end + close.utf8.count], !isSpace(next), next != UInt8(ascii: ">"), next != UInt8(ascii: "/") { end = find(close, from: end + 1) ?? bytes.count }
                if tag.name == "style" { tag.styles = text(inside..<end) }
                at = end
            }
            guard body(tag) else { return }
        }
    }
}
