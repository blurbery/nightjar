import Foundation

/// The parts of Gmail's replies that Opal Mail uses.
struct GmailThread: Decodable {
    let id: String
    let messages: [GmailMessage]?
}

struct GmailMessage: Decodable, Hashable, Sendable {
    let id: String
    let labelIds: [String]?
    let snippet: String?
    let internalDate: String?
    let payload: GmailPart?
    var threadId: String?

    var isDraft: Bool { labelIds?.contains(GmailLabel.draft) == true }
    func header(_ name: String) -> String? { payload?.header(name) }

    /// Gmail's own time, or the email's `Date` header if that is missing.
    var date: Date {
        if let milliseconds = internalDate.flatMap(Double.init) { return Date(timeIntervalSince1970: milliseconds / 1000) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z"] {
            formatter.dateFormat = format
            if let date = header("Date").flatMap(formatter.date) { return date }
        }
        return .distantPast
    }
}

struct GmailPart: Decodable, Hashable, Sendable {
    struct Header: Decodable, Hashable, Sendable { let name: String, value: String }
    struct Body: Decodable, Hashable, Sendable { let size: Int?, data: String?, attachmentId: String? }
    let mimeType: String?
    let filename: String?
    let headers: [Header]?
    let body: Body?
    let parts: [GmailPart]?

    func header(_ name: String) -> String? { headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value }

    private var type: String { mimeType?.lowercased() ?? "" }
    private var isMultipart: Bool { type.hasPrefix("multipart/") }
    private var isFile: Bool {
        !(filename ?? "").isEmpty || type == "message/rfc822" || header("Content-Disposition")?.lowercased().hasPrefix("attachment") == true
    }
    private var isBody: Bool { !isMultipart && !isFile && (type == "text/plain" || type == "text/html") }

    /// Every part of this message, without looking inside emails attached to it.
    private var all: [GmailPart] { [self] + (isMultipart && !isFile ? parts ?? [] : []).flatMap(\.all) }

    /// Long bodies that Gmail stores separately and must be asked for.
    var missingBodyIDs: [String] { all.filter { $0.isBody && ($0.body?.data ?? "").isEmpty }.compactMap { $0.body?.attachmentId } }

    /// Everything that isn't the text, including pictures inside it that have no name. Their order never changes.
    var filesOfDraft: [GmailPart] { all.filter { $0.isFile || !$0.isMultipart && !$0.isBody } }

    /// Whether all of the text arrived and can be read.
    func hasWholeBody(fetched: [String: Data]) -> Bool {
        all.filter(\.isBody).allSatisfy { (($0.body?.data ?? "").isEmpty && ($0.body?.size ?? 0) == 0) || $0.decoded(fetched) != nil }
    }

    /// The files to list with the email.
    var attachments: [MailAttachment] { filesOfDraft.enumerated().filter(\.element.isFile).map { $1.attachment(at: $0) } }

    /// The rest, such as pictures that only its design refers to.
    var embedded: [MailAttachment] { filesOfDraft.enumerated().filter { !$1.isFile }.map { $1.attachment(at: $0) } }

    private func attachment(at position: Int) -> MailAttachment {
        MailAttachment(name: (filename ?? "").isEmpty ? (type == "message/rfc822" ? "Attached email" : "Attachment") : filename ?? "", size: body?.size ?? 0,
                       type: type.isEmpty ? "application/octet-stream" : type, position: position, attachmentID: body?.attachmentId, data: body?.data, contentID: header("Content-ID"))
    }

    /// The message itself as plain text and, if it has any, HTML. `fetched` holds bodies that had to be asked for.
    func content(fetched: [String: Data] = [:]) -> (text: String?, html: String?) {
        Self.join(segments(fetched))
    }

    private static func join(_ segments: [(text: String?, html: String?)]) -> (text: String?, html: String?) {
        // A piece that is only HTML still has words, which the plain version would be missing.
        let texts = segments.contains { $0.text != nil } ? segments.compactMap { $0.text ?? $0.html.map(HTMLText.plain) }.filter { !$0.isEmpty } : []
        let html = segments.contains { $0.html != nil } ? segments.map { $0.html ?? paragraph($0.text ?? "") }.joined() : nil
        return (texts.isEmpty ? nil : texts.joined(separator: "\n\n"), html)
    }

    /// The readable pieces in order. Alternatives are one piece in two formats; anything else is several pieces.
    private func segments(_ fetched: [String: Data]) -> [(text: String?, html: String?)] {
        if isMultipart {
            guard !isFile else { return [] }
            guard type == "multipart/alternative" else { return (parts ?? []).flatMap { $0.segments(fetched) } }
            // The same message in several formats, simplest first. Use one of each, never all of them.
            let choices = (parts ?? []).map { Self.join($0.segments(fetched)) }
            let html = choices.last { $0.html != nil }?.html, text = choices.first { $0.text != nil }?.text
            return html == nil && text == nil ? [] : [(text, html)]
        }
        guard isBody, let text = decoded(fetched) else { return [] }
        return [type == "text/html" ? (nil, text) : (text, nil)]
    }

    private static func paragraph(_ text: String) -> String {
        "<div style=\"white-space:pre-wrap\">\(text.replacing("&", with: "&amp;").replacing("<", with: "&lt;"))</div>"
    }

    private func decoded(_ fetched: [String: Data]) -> String? {
        let inline = body?.data.flatMap { $0.isEmpty ? nil : Data(base64URL: $0) }
        let data = inline ?? body?.attachmentId.flatMap { fetched[$0] }
        guard let data, !data.isEmpty else { return nil }
        let charset = header("Content-Type")?.firstMatch(of: /charset="?([^";\s]+)/.ignoresCase()).map { String($0.1) }
        func declared() -> String? {
            guard let charset else { return nil }
            let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            return encoding == kCFStringEncodingInvalidId ? nil : String(data: data, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)))
        }
        // Escape-based character sets also look like valid UTF-8, so they have to be tried first.
        let usesEscapes = charset?.lowercased().firstMatch(of: /^(iso-2022|hz|utf-7)/) != nil
        if usesEscapes, let text = declared() { return text }
        return String(data: data, encoding: .utf8) ?? declared() ?? String(data: data, encoding: .isoLatin1)
    }
}

extension String {
    /// Gmail escapes special characters in message previews.
    var unescapingHTML: String {
        let names = ["lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "amp": "&", "hellip": "…", "mdash": "—", "ndash": "–", "rsquo": "’", "lsquo": "‘", "ldquo": "“", "rdquo": "”", "zwnj": "", "copy": "©"]
        return replacing(/&(?:#(\d{1,7})|#[xX]([0-9a-fA-F]{1,6})|([a-zA-Z]{2,8}));/) { match in
            if let name = match.3 { return names[String(name)] ?? String(match.0) }
            let code = match.1.flatMap { UInt32($0) } ?? match.2.flatMap { UInt32($0, radix: 16) }
            return code.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? String(match.0)
        }
    }
}

extension MailThread {
    init?(_ thread: GmailThread) {
        guard let all = thread.messages, let first = all.first, let last = all.last else { return nil }
        let real = all.filter { !$0.isDraft }
        func isSent(_ message: GmailMessage) -> Bool { message.labelIds?.contains(GmailLabel.sent) == true }
        let shown = real.last ?? last
        let name: String
        var from: MailContact?
        if let latest = real.last(where: { !isSent($0) }) {
            from = MailContact.list(latest.header("From")).first
            name = (from ?? .unknown).name
        } else {
            let people = MailContact.list(shown.header("To")).map(\.name)
            name = (real.isEmpty ? "Draft to: " : "To: ") + (people.isEmpty ? "(no one yet)" : people.joined(separator: ", "))
        }
        self.init(id: thread.id, sender: name,
                  subject: first.header("Subject").flatMap { $0.isEmpty ? nil : $0 } ?? Self.noSubject,
                  snippet: (shown.snippet ?? "").unescapingHTML, date: shown.date,
                  messages: real.map { MessageRef(id: $0.id, labels: Set($0.labelIds ?? [])) }, drafts: all.filter(\.isDraft).map(\.id), count: max(1, real.count), from: from)
    }
}

extension MailMessage {
    init(_ message: GmailMessage, fetched: [String: Data] = [:]) {
        let content = message.payload?.content(fetched: fetched)
        // Most emails from people are simple enough to draw as text, which is much quicker than a web page.
        let simple = content?.html.flatMap(SimpleHTML.text)
        let to = MailContact.parse(message.header("To")), cc = MailContact.parse(message.header("Cc")), replyTo = MailContact.parse(message.header("Reply-To"))
        self.init(id: message.id, from: MailContact.list(message.header("From")).first ?? .unknown, to: to.contacts,
                  cc: cc.contacts, replyTo: replyTo.contacts, date: message.date,
                  snippet: (message.snippet ?? "").unescapingHTML, text: content?.text,
                  linkedText: simple ?? (content?.html == nil ? content?.text.map(HTMLBody.linked) : nil), html: simple == nil ? content?.html.map(HTMLBody.init) : nil, source: content?.html,
                  attachments: message.payload?.attachments ?? [], embedded: message.payload?.embedded ?? [], subject: message.header("Subject"),
                  messageID: message.header("Message-ID"), references: message.header("References"), isDraft: message.isDraft, labels: message.labelIds.map(Set.init),
                  unreadableReplyTo: replyTo.isComplete ? nil : message.header("Reply-To"), hasUnreadableRecipients: !to.isComplete || !cc.isComplete,
                  unfinished: (message.payload?.missingBodyIDs ?? []).allSatisfy { fetched[$0] != nil } ? nil : message)
    }
}
