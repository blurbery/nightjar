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
    /// Set when replying, so Gmail keeps the conversation together.
    var threadID: String?
    var inReplyTo: String?
    var references: String?

    var fullBody: String { quoted.isEmpty ? body : "\(body)\n\n\(quoted)" }
    var isReply: Bool { threadID != nil }
    var isValid: Bool { !recipients(to).isEmpty && (recipients(to) + recipients(cc)).allSatisfy(Self.looksLikeAddress) }

    func recipients(_ field: String) -> [String] {
        field.split(whereSeparator: { ",;\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func looksLikeAddress(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Za-z0-9.!#$%&'*+\/=?^_`{|}~-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+/) != nil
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

    static func reply(to message: MailMessage, subject: String, threadID: String, ownAddress: String, all: Bool) -> Draft {
        let own = ownAddress.lowercased()
        func addresses(_ header: String) -> [String] {
            header.matches(of: /[A-Za-z0-9.!#$%&'*+\/=?^_`{|}~-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+/).map { String($0.0) }
        }
        let fromSelf = message.senderAddress.lowercased() == own
        let to = fromSelf ? addresses(message.recipients) : addresses(message.replyTo ?? message.senderAddress)
        var seen = Set(to.map { $0.lowercased() } + [own])
        let others = (fromSelf ? addresses(message.copied) : addresses(message.recipients + " " + message.copied)).filter { seen.insert($0.lowercased()).inserted }
        var draft = Draft(to: to.joined(separator: ", "), cc: all ? others.joined(separator: ", ") : "")
        draft.subject = subject.lowercased().hasPrefix("re:") ? subject : "Re: \(subject)"
        draft.threadID = threadID
        draft.inReplyTo = message.messageID
        draft.references = [message.references, message.messageID].compactMap { $0 }.joined(separator: " ")
        if let text = message.text {
            let quoted = text.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
            draft.quoted = "On \(message.date.formatted(date: .long, time: .shortened)), \(message.sender) wrote:\n\(quoted)"
        }
        return draft
    }
}
