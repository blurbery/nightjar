import Foundation

/// An email being written. Plain text only for now.
struct Draft: Identifiable, Sendable {
    let id = UUID()
    var to = ""
    var cc = ""
    var subject = ""
    var body = ""
    /// The email being answered, added below the reply when it is sent.
    var quoted = ""
    /// Something to check before sending.
    var warning: String?
    /// Set when replying, so Gmail keeps the conversation together.
    var threadID: String?
    var inReplyTo: String?
    var references: String?

    var fullBody: String { quoted.isEmpty ? body : "\(body)\n\n\(quoted)" }
    var isReply: Bool { threadID != nil }
    var isValid: Bool { !recipients(to).isEmpty && (recipients(to) + recipients(cc)).allSatisfy(MailContact.isAddress) }

    func recipients(_ field: String) -> [String] {
        field.split(whereSeparator: { ",;\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The finished email in the standard internet format. Gmail adds the sender and date.
    var encoded: String {
        var lines = ["To: \(recipients(to).joined(separator: ", "))"]
        if !recipients(cc).isEmpty { lines.append("Cc: \(recipients(cc).joined(separator: ", "))") }
        lines.append("Subject: \(Self.header(subject))")
        if let inReplyTo { lines.append("In-Reply-To: \(Self.oneLine(inReplyTo))") }
        if let references { lines.append("References: \(Self.oneLine(references))") }
        lines += ["MIME-Version: 1.0", "Content-Type: text/plain; charset=utf-8", "Content-Transfer-Encoding: base64", "",
                  Data(fullBody.utf8).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])]
        return lines.joined(separator: "\r\n")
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
