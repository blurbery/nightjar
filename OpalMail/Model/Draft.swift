import Foundation

/// An email being written.
struct Draft: Identifiable, Sendable {
    let id = UUID()
    var to = ""
    var cc = ""
    /// Only from a draft begun in another app, so nobody on it is dropped or shown to the others.
    var bcc = ""
    var subject = ""
    var body = ""
    /// The same words with their formatting, if there is any.
    var rich: RichText?
    var files: [DraftFile] = []
    /// The email being answered, added below the reply when it is sent.
    var quoted = ""
    /// Something to check before sending.
    var warning: String?
    /// Set when replying, so Gmail keeps the conversation together.
    var threadID: String?
    /// Set once it is saved in Gmail's Drafts.
    var savedID: String?
    var inReplyTo: String?
    var references: String?

    var fullBody: String { quoted.isEmpty ? body : "\(body)\n\n\(quoted)" }
    var isReply: Bool { threadID != nil }
    var isValid: Bool { !recipients(to).isEmpty && (recipients(to) + recipients(cc) + recipients(bcc)).allSatisfy(MailContact.isAddress) }

    func recipients(_ field: String) -> [String] {
        field.split(whereSeparator: { ",;\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The finished email in the standard internet format. Gmail adds the sender and date.
    var encoded: String {
        var lines = recipients(to).isEmpty ? [] : ["To: \(recipients(to).joined(separator: ", "))"]
        if !recipients(cc).isEmpty { lines.append("Cc: \(recipients(cc).joined(separator: ", "))") }
        if !recipients(bcc).isEmpty { lines.append("Bcc: \(recipients(bcc).joined(separator: ", "))") }
        lines.append("Subject: \(Self.header(subject))")
        if let inReplyTo { lines.append("In-Reply-To: \(Self.oneLine(inReplyTo))") }
        if let references { lines.append("References: \(Self.oneLine(references))") }
        lines.append("MIME-Version: 1.0")
        func part(_ type: String, _ text: String) -> [String] { ["Content-Type: \(type); charset=utf-8", "Content-Transfer-Encoding: base64", "", Self.base64(Data(text.utf8))] }
        var text = part("text/plain", fullBody)
        if let rich {
            // Both, so an app that can't show formatting still has the words.
            let choice = "opal-text-\(id.uuidString)", quote = quoted.isEmpty ? [] : RichText("\n" + quoted).paragraphs
            text = ["Content-Type: multipart/alternative; boundary=\"\(choice)\"", "", "--\(choice)"] + text + ["--\(choice)"]
                + part("text/html", RichText(paragraphs: rich.paragraphs + quote).html) + ["--\(choice)--"]
        }
        guard !files.isEmpty else { return (lines + text).joined(separator: "\r\n") }
        let edge = "opal-\(id.uuidString)"
        lines += ["Content-Type: multipart/mixed; boundary=\"\(edge)\"", "", "--\(edge)"] + text
        for file in files {
            lines += ["--\(edge)", "Content-Type: \(file.type)", "Content-Disposition: attachment; \(Self.fileName(file.name))", "Content-Transfer-Encoding: base64", "", Self.base64(file.data)]
        }
        return (lines + ["--\(edge)--", ""]).joined(separator: "\r\n")
    }

    private static func base64(_ data: Data) -> String { data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]) }

    /// The name twice: simply for older apps, and in full for any language.
    private static func fileName(_ name: String) -> String {
        let name = oneLine(name), simple = String(name.map { $0.isASCII && !"\"\\".contains($0) ? $0 : "_" })
        let full = name.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._")) ?? simple
        return "filename=\"\(simple)\"" + (simple == name ? "" : "; filename*=UTF-8''\(full)")
    }

    /// Line breaks in a header could smuggle in extra headers.
    private static func oneLine(_ text: String) -> String { text.split(whereSeparator: \.isNewline).joined(separator: " ") }

    private static func header(_ text: String) -> String {
        let text = oneLine(text)
        guard !text.allSatisfy(\.isASCII) else { return text }
        // Each encoded word must stay under 75 characters, so long subjects are split between characters.
        var words: [String] = [], current = ""
        for character in text {
            if (current + String(character)).utf8.count > 42 { words.append(current); current = "" }
            current.append(character)
        }
        return (words + [current]).map { "=?utf-8?B?\(Data($0.utf8).base64EncodedString())?=" }.joined(separator: "\r\n ")
    }

    /// Who a reply goes to, and who else "Reply all" would add.
    static func recipients(replyingTo message: MailMessage, ownAddress: String) -> (to: [String], others: [String]) {
        let own = ownAddress.lowercased()
        let fromSelf = !own.isEmpty && message.from.address.lowercased() == own
        let main = fromSelf ? message.to : message.replyTo.isEmpty ? [message.from] : message.replyTo
        var seen: Set<String> = []
        func unique(_ contacts: [MailContact]) -> [String] { contacts.map(\.address).filter { seen.insert($0.lowercased()).inserted } }
        var to = unique(main)
        // Leave yourself out, unless this was only ever a note to yourself.
        if to.contains(where: { $0.lowercased() != own }) { to.removeAll { $0.lowercased() == own } }
        seen.insert(own)
        return (to, unique(fromSelf ? message.cc : message.to + message.cc))
    }

    static func reply(to message: MailMessage, subject: String, threadID: String, ownAddress: String, all: Bool) -> Draft {
        let (to, others) = recipients(replyingTo: message, ownAddress: ownAddress)
        let fromSelf = !ownAddress.isEmpty && message.from.address.lowercased() == ownAddress.lowercased()
        var draft = Draft(to: to.joined(separator: ", "), cc: all ? others.joined(separator: ", ") : "")
        if !fromSelf, let unreadable = message.unreadableReplyTo {
            draft.to = ""
            draft.warning = "This sender wants replies at an address Opal Mail can't read: \(oneLine(unreadable)). Fill in To yourself."
        } else if all, message.hasUnreadableRecipients {
            draft.warning = "Some people on this email couldn't be read. Check To and Cc before sending."
        }
        let subject = subject == MailThread.noSubject ? "" : subject
        draft.subject = subject.lowercased().hasPrefix("re:") ? subject : "Re: \(subject)"
        draft.threadID = threadID
        draft.inReplyTo = message.messageID
        let references = [message.references, message.messageID].compactMap { $0 }.joined(separator: " ")
        draft.references = references.isEmpty ? nil : references
        if let text = message.text {
            let quoted = text.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
            draft.quoted = "On \(message.date.formatted(date: .long, time: .shortened)), \(message.from.name) wrote:\n\(quoted)"
        }
        return draft
    }
}

extension Draft {
    /// A draft saved earlier, here or in another app.
    init(_ message: GmailMessage, savedID: String, files: [DraftFile], fetched: [String: Data]) {
        let to = MailContact.parse(message.header("To")), cc = MailContact.parse(message.header("Cc")), bcc = MailContact.parse(message.header("Bcc"))
        let content = message.payload?.content(fetched: fetched)
        self.init(to: Self.list(to.contacts), cc: Self.list(cc.contacts), bcc: Self.list(bcc.contacts), subject: message.header("Subject") ?? "")
        let text = content?.text ?? content?.html.flatMap(SimpleHTML.text).map { String($0.characters) } ?? ""
        body = text.replacing("\r\n", with: "\n").trimmingCharacters(in: .newlines)
        self.files = files
        self.savedID = savedID
        inReplyTo = message.header("In-Reply-To")
        references = message.header("References")
        if inReplyTo != nil { threadID = message.threadId }
        if !to.isComplete || !cc.isComplete || !bcc.isComplete { warning = "Some people on this draft couldn't be read. Check who it is going to." }
        else if let html = content?.html {
            if let formatted = RichText(html: html) {
                if !formatted.isPlain { rich = formatted; body = formatted.plain }
            } else { warning = "This draft has formatting that Opal Mail can't keep. Sending or saving it here makes it plain text." }
        }
    }

    private static func list(_ people: [MailContact]) -> String { people.map(\.address).joined(separator: ", ") }
}
