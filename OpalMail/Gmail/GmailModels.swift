import Foundation

/// The parts of Gmail's replies that Opal Mail uses.
struct GmailThread: Decodable {
    let id: String
    let messages: [GmailMessage]?
}

struct GmailMessage: Decodable {
    let id: String
    let labelIds: [String]?
    let snippet: String?
    let internalDate: String?
    let payload: GmailPart?

    var date: Date { Date(timeIntervalSince1970: (Double(internalDate ?? "") ?? 0) / 1000) }
    func header(_ name: String) -> String? { payload?.header(name) }
}

struct GmailPart: Decodable {
    struct Header: Decodable { let name: String, value: String }
    struct Body: Decodable { let size: Int?, data: String?, attachmentId: String? }
    let mimeType: String?
    let filename: String?
    let headers: [Header]?
    let body: Body?
    let parts: [GmailPart]?

    func header(_ name: String) -> String? { headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value }

    var all: [GmailPart] { [self] + (parts ?? []).flatMap(\.all) }

    /// The first body of this type that isn't an attached file.
    func text(_ type: String) -> String? {
        all.lazy.filter { $0.mimeType?.lowercased() == type && ($0.filename ?? "").isEmpty }.compactMap(\.decoded).first
    }

    private var decoded: String? {
        guard let data = body?.data.flatMap(Data.init(base64URL:)), !data.isEmpty else { return nil }
        if let text = String(data: data, encoding: .utf8) { return text }
        let charset = header("Content-Type")?.firstMatch(of: /charset="?([^";\s]+)/.ignoresCase()).map { String($0.1) }
        if let charset {
            let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if encoding != kCFStringEncodingInvalidId, let text = String(data: data, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))) { return text }
        }
        return String(data: data, encoding: .isoLatin1)
    }

    var attachments: [MailAttachment] {
        all.filter { !($0.filename ?? "").isEmpty }.map { MailAttachment(name: $0.filename ?? "", size: $0.body?.size ?? 0) }
    }
}

/// Splits `"Maya Fernandes" <maya@example.com>` into a name and an address.
struct MailContact: Equatable {
    let name: String
    let address: String

    init(_ header: String?) {
        let header = header ?? ""
        guard let open = header.lastIndex(of: "<"), let close = header[open...].firstIndex(of: ">") else {
            name = header.isEmpty ? "(Unknown sender)" : header
            address = header
            return
        }
        address = String(header[header.index(after: open)..<close])
        let display = header[..<open].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: .init(charactersIn: "\""))
        name = display.isEmpty ? address : display.replacing("\\\"", with: "\"")
    }
}

extension String {
    /// Gmail escapes a few characters in message previews.
    var unescapingHTML: String {
        replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&quot;", with: "\"").replacing("&#39;", with: "'").replacing("&nbsp;", with: " ").replacing("&amp;", with: "&")
    }
}

extension MailThread {
    init?(_ thread: GmailThread) {
        guard let messages = thread.messages, let first = messages.first, let last = messages.last else { return nil }
        let sentOnly = messages.allSatisfy { $0.labelIds?.contains(GmailLabel.sent) == true }
        let latest = messages.last { $0.labelIds?.contains(GmailLabel.sent) != true } ?? last
        let name = sentOnly ? "To: " + MailContact(last.header("To")).name : MailContact(latest.header("From")).name
        self.init(id: thread.id, sender: messages.count > 1 ? "\(name)  \(messages.count)" : name,
                  subject: first.header("Subject").flatMap { $0.isEmpty ? nil : $0 } ?? "(No subject)",
                  snippet: (last.snippet ?? "").unescapingHTML, date: last.date,
                  messages: messages.map { MessageRef(id: $0.id, labels: Set($0.labelIds ?? [])) })
    }
}

extension MailMessage {
    init(_ message: GmailMessage) {
        let from = MailContact(message.header("From"))
        self.init(id: message.id, sender: from.name, senderAddress: from.address, recipients: message.header("To") ?? "", date: message.date,
                  text: message.payload?.text("text/plain"), html: message.payload?.text("text/html"), attachments: message.payload?.attachments ?? [],
                  copied: message.header("Cc") ?? "", replyTo: message.header("Reply-To"), messageID: message.header("Message-ID"), references: message.header("References"))
    }
}
