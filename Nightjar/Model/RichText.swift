import Foundation

/// The formatted text of an email being written, and its HTML both ways.
struct RichText: Hashable, Codable, Sendable {
    struct Style: Hashable, Codable, Sendable {
        var isBold = false, isItalic = false, isUnderlined = false, isStruck = false
        /// In points, where ordinary text is 17. Sent in proportion, so it follows the reader's own text size.
        var size = RichText.bodySize
        /// Red, green and blue. Nil is the ordinary colour, which changes with dark mode.
        var color: Int?
        var font: String?
    }
    struct Run: Hashable, Codable, Sendable { var text: String, style = Style() }
    enum List: String, Codable, Sendable { case disc, hyphen, decimal }
    enum Alignment: String, Codable, Sendable { case natural, left, center, right, justify }
    struct Paragraph: Hashable, Codable, Sendable {
        var runs: [Run] = [], alignment = Alignment.natural, indent = 0, list: List?
        var text: String { runs.map(\.text).joined() }
    }
    static let bodySize = 17.0
    static let deepestIndent = 8
    var paragraphs: [Paragraph]

    init(paragraphs: [Paragraph]) { self.paragraphs = paragraphs }
    init(_ text: String) { paragraphs = text.components(separatedBy: "\n").map { Paragraph(runs: $0.isEmpty ? [] : [Run(text: $0)]) } }

    var isPlain: Bool { paragraphs.allSatisfy { $0.alignment == .natural && $0.indent == 0 && $0.list == nil && $0.runs.allSatisfy { $0.style == Style() } } }

    /// For readers that don't show formatting, with lists still looking like lists.
    var plain: String {
        var number = 0
        return paragraphs.enumerated().map { index, paragraph in
            number = paragraph.list == .decimal && index > 0 && Self.continues(paragraphs[index - 1], paragraph) ? number + 1 : 1
            let mark = switch paragraph.list { case .disc: "• "; case .hyphen: "- "; case .decimal: "\(number). "; case nil: "" }
            return String(repeating: "    ", count: paragraph.indent) + mark + paragraph.text
        }.joined(separator: "\n")
    }

    private static func continues(_ first: Paragraph, _ second: Paragraph) -> Bool { first.list == second.list && first.indent == second.indent }

    // MARK: HTML

    var html: String {
        var result = "", index = 0
        while index < paragraphs.count {
            let paragraph = paragraphs[index]
            guard let list = paragraph.list else {
                result += "<div\(Self.attribute(Self.styles(paragraph)))>\(Self.html(paragraph.runs))</div>"
                index += 1
                continue
            }
            let tag = list == .decimal ? "ol" : "ul"
            let looks = (list == .hyphen ? ["list-style-type:'- '"] : []) + (paragraph.indent > 0 ? ["margin-left:\(paragraph.indent * 2)em"] : [])
            result += "<\(tag)\(Self.attribute(looks))>"
            repeat {
                let item = paragraphs[index]
                result += "<li\(Self.attribute(item.alignment == .natural ? [] : ["text-align:\(item.alignment.rawValue)"]))>\(Self.html(item.runs))</li>"
                index += 1
            } while index < paragraphs.count && Self.continues(paragraph, paragraphs[index])
            result += "</\(tag)>"
        }
        return result
    }

    private static func styles(_ paragraph: Paragraph) -> [String] {
        (paragraph.alignment == .natural ? [] : ["text-align:\(paragraph.alignment.rawValue)"]) + (paragraph.indent > 0 ? ["margin-left:\(paragraph.indent * 2)em"] : [])
    }

    private static func attribute(_ styles: [String]) -> String { styles.isEmpty ? "" : " style=\"\(styles.joined(separator: ";"))\"" }

    private static func html(_ runs: [Run]) -> String {
        guard runs.contains(where: { !$0.text.isEmpty }) else { return "<br>" }
        return runs.map { run in
            let style = run.style
            var looks: [String] = []
            if style.size != bodySize { looks.append("font-size:\((style.size / bodySize).formatted(.number.precision(.fractionLength(0...3)).grouping(.never).locale(Locale(identifier: "en_US_POSIX"))))em") }
            if let color = style.color { looks.append("color:#" + String(format: "%06x", color)) }
            // Font names come from the device's own list, but quotes in one would end the style early.
            if let font = style.font { looks.append("font-family:'\(font.filter { !"'\"\\;<>&".contains($0) })'") }
            var text = escaped(run.text)
            if !looks.isEmpty { text = "<span\(attribute(looks))>\(text)</span>" }
            for (isOn, tag) in [(style.isStruck, "s"), (style.isUnderlined, "u"), (style.isItalic, "i"), (style.isBold, "b")] where isOn { text = "<\(tag)>\(text)</\(tag)>" }
            return text
        }.joined()
    }

    /// Runs of spaces would become one, so all but the last are made to stay. At the end, every one is.
    private static func escaped(_ text: String) -> String {
        let text = text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;").replacing("\t", with: "    "), end = text.endIndex
        return text.replacing(/\ {2,}|^\ |\ $/) { $0.0.count == 1 || $0.0.endIndex == end ? String(repeating: "&nbsp;", count: $0.0.count) : String(repeating: "&nbsp;", count: $0.0.count - 1) + " " }
    }

    /// Reads back formatting this can keep. Returns nil if there is anything else, so nothing is lost without saying so.
    init?(html: String) {
        guard html.utf8.count < 200_000 else { return nil }
        var paragraphs: [Paragraph] = [], current = Paragraph(), hasText = false
        var styles = [Style()], blocks = [Paragraph()], open: [String] = []
        var rest = html[...]

        func finish(always: Bool = false) {
            if hasText || always {
                if let last = current.runs.last { current.runs[current.runs.count - 1].text = String(last.text.reversed().drop { $0 == " " }.reversed()) }
                current.runs.removeAll { $0.text.isEmpty }
                for index in current.runs.indices { current.runs[index].text = current.runs[index].text.replacing("\u{a0}", with: " ") }
                paragraphs.append(current)
            }
            current = blocks[blocks.count - 1]
            hasText = false
        }
        func add(_ text: Substring) {
            // Spaces that were made to stay are told apart from ordinary ones until the paragraph is finished.
            var words = String(text.replacing(/[ \t\r\n]+/, with: " ").replacing("&nbsp;", with: "\u{a0}")).unescapingHTML
            if !hasText || current.runs.last?.text.hasSuffix(" ") == true { words = String(words.drop { $0 == " " }) }
            guard !words.isEmpty else { return }
            hasText = true
            if current.runs.last?.style == styles[styles.count - 1] { current.runs[current.runs.count - 1].text += words }
            else { current.runs.append(Run(text: words, style: styles[styles.count - 1])) }
        }

        while let start = rest.firstIndex(of: "<") {
            add(rest[..<start])
            guard let end = rest[start...].firstIndex(of: ">") else { return nil }
            let tag = rest[rest.index(after: start)..<end]
            rest = rest[rest.index(after: end)...]
            guard let match = tag.wholeMatch(of: /(\/?)([a-zA-Z0-9]+)((?:\s+[a-zA-Z-]+\s*=\s*"[^"]*")*)\s*\/?/) else { return nil }
            let isEnd = !match.1.isEmpty, name = match.2.lowercased()
            if name == "br" {
                if isEnd { return nil }
                finish(always: true)
                continue
            }
            if isEnd {
                guard open.popLast() == name else { return nil }
                switch name {
                case "div", "p", "li", "ul", "ol":
                    finish()
                    blocks.removeLast()
                    current = blocks[blocks.count - 1]
                case "html", "head", "body": break
                default: styles.removeLast()
                }
                continue
            }
            open.append(name)
            var style = styles[styles.count - 1], block = blocks[blocks.count - 1], looks: [(String, String)] = []
            for attribute in match.3.matches(of: /([a-zA-Z-]+)\s*=\s*"([^"]*)"/) {
                switch attribute.1.lowercased() {
                case "dir" where attribute.2 == "ltr" || attribute.2 == "auto": break
                case "style":
                    for part in String(attribute.2).unescapingHTML.split(separator: ";") {
                        let pair = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                        guard pair.count == 2 else { return nil }
                        looks.append((pair[0].lowercased(), pair[1]))
                    }
                default: return nil
                }
            }
            switch name {
            case "html", "head", "body": guard looks.isEmpty else { return nil }
            case "div", "p", "li", "ul", "ol":
                finish()
                // Only one list deep. Deeper ones are set further in instead.
                if name == "ul" || name == "ol" {
                    guard block.list == nil else { return nil }
                    block.list = name == "ol" ? .decimal : .disc
                } else if name == "li" { guard block.list != nil else { return nil } }
                for (key, value) in looks {
                    switch key {
                    case "text-align": guard let alignment = Alignment(rawValue: value) else { return nil }; block.alignment = alignment
                    case "margin-left": guard let size = Self.ems(value), size <= Double(Self.deepestIndent * 2), size >= 0 else { return nil }; block.indent += Int(size / 2)
                    case "list-style-type": guard name == "ul", value == "'- '" else { return nil }; block.list = .hyphen
                    default: return nil
                    }
                }
                blocks.append(block)
                current = block
            case "span", "b", "strong", "i", "em", "u", "s", "strike", "del":
                switch name {
                case "b", "strong": style.isBold = true
                case "i", "em": style.isItalic = true
                case "u": style.isUnderlined = true
                case "s", "strike", "del": style.isStruck = true
                default: break
                }
                for (key, value) in looks {
                    switch key {
                    case "font-size": guard let size = Self.ems(value) else { return nil }; style.size = (size * Self.bodySize * 2).rounded() / 2
                    case "color": guard value.wholeMatch(of: /#[0-9a-fA-F]{6}/) != nil, let color = Int(value.dropFirst(), radix: 16) else { return nil }; style.color = color
                    case "font-family": guard value.hasPrefix("'"), value.hasSuffix("'"), value.count > 2 else { return nil }; style.font = String(value.dropFirst().dropLast())
                    default: return nil
                    }
                }
                styles.append(style)
            default: return nil
            }
        }
        add(rest)
        finish()
        guard open.isEmpty else { return nil }
        self.paragraphs = paragraphs
    }

    private static func ems(_ value: String) -> Double? { value.hasSuffix("em") && !value.hasSuffix("rem") ? Double(value.dropLast(2)) : nil }
}
