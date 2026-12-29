import Foundation

/// An email being written.
struct Draft: Identifiable, Codable, Sendable {
    private(set) var id = UUID()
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
    var isForward = false
    /// The email being forwarded, if it had a design to keep. `quoted` has its words either way.
    var original: ForwardedHTML?
    /// Its files, until they have been fetched.
    var incoming: Incoming?
    /// How many files were still being made ready when iOS closed the app, so they have to be chosen again.
    var lostFiles: Int?
    /// Something to check before sending.
    var warning: String?
    /// Brought back after iOS closed the app, so closing it always asks.
    var isRestored = false
    /// The last try got no answer, or was cut off, so sending again could send two.
    var mayHaveSent = false
    /// It began with the person's signature.
    var isSigned = false
    /// Set when replying, so Gmail keeps the conversation together.
    var threadID: String?
    /// Set once it is saved in Gmail's Drafts.
    var savedID: String?
    /// The message that draft held when it was opened. Gmail makes a new one each time a draft is saved.
    var savedMessageID: String?
    /// Who it is from, if a draft begun in another app says. Gmail fills in the account's own address otherwise.
    var from: MailContact?
    var inReplyTo: String?
    var references: String?

    var fullBody: String { quoted.isEmpty ? body : "\(body)\n\n\(quoted)" }
    var isReply: Bool { threadID != nil }
    var isValid: Bool { !recipients(to).isEmpty && (recipients(to) + recipients(cc) + recipients(bcc)).allSatisfy(MailContact.isAddress) }

    /// Typed, but not whole addresses. Gmail's drafts can't keep these.
    var unfinishedRecipients: [String] { [to, cc, bcc].flatMap(recipients).filter { !MailContact.isAddress($0) } }

    /// The same email with only whole addresses.
    var withoutUnfinished: Draft {
        func whole(_ field: String) -> String { recipients(field).filter(MailContact.isAddress).joined(separator: ", ") }
        var draft = self
        (draft.to, draft.cc, draft.bcc) = (whole(to), whole(cc), whole(bcc))
        return draft
    }

    func recipients(_ field: String) -> [String] {
        field.split(whereSeparator: { ",;\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The formatted version of the whole email. Nil if plain text says it all.
    var html: String? {
        if let original { return original.page(after: rich ?? RichText(body)) }
        return rich.map { RichText(paragraphs: $0.paragraphs + (quoted.isEmpty ? [] : RichText("\n" + quoted).paragraphs)).html }
    }

    /// The finished email in the standard internet format. Gmail adds the sender and date.
    var encoded: String {
        var lines = from.map { ["From: \(Self.sender($0))"] } ?? []
        for (name, field) in [("To", to), ("Cc", cc), ("Bcc", bcc)] {
            // Only whole addresses, so nothing pasted here can become another header.
            let people = recipients(field).filter(MailContact.isAddress)
            if !people.isEmpty { lines.append("\(name): \(people.joined(separator: ", "))") }
        }
        lines.append("Subject: \(Self.header(subject))")
        if let inReplyTo { lines.append("In-Reply-To: \(Self.oneLine(inReplyTo))") }
        if let references { lines.append("References: \(Self.oneLine(references))") }
        lines.append("MIME-Version: 1.0")
        func part(_ type: String, _ text: String) -> [String] { ["Content-Type: \(type); charset=utf-8", "Content-Transfer-Encoding: quoted-printable", "", Self.quotedPrintable(text)] }
        var text = part("text/plain", fullBody)
        if let html {
            // Both, so an app that can't show formatting still has the words.
            let choice = "nightjar-text-\(id.uuidString)"
            text = ["Content-Type: multipart/alternative; boundary=\"\(choice)\"", "", "--\(choice)"] + text + ["--\(choice)"]
                + part("text/html", html) + ["--\(choice)--"]
        }
        if let pictures = original?.pictures, !pictures.isEmpty {
            // Kept with the design, under the names it knows them by.
            let set = "nightjar-set-\(id.uuidString)"
            text = ["Content-Type: multipart/related; type=\"multipart/alternative\"; boundary=\"\(set)\"", "", "--\(set)"] + text + pictures.flatMap { file in
                ["--\(set)", "Content-Type: \(Self.type(file))", "Content-ID: <\(Self.contentID(file.contentID ?? ""))>", "Content-Disposition: inline; \(Self.fileName(file.name))", "Content-Transfer-Encoding: base64", "", Self.base64(file.data)]
            } + ["--\(set)--"]
        }
        guard !files.isEmpty else { return (lines + text).joined(separator: "\r\n") }
        let edge = "nightjar-\(id.uuidString)"
        lines += ["Content-Type: multipart/mixed; boundary=\"\(edge)\"", "", "--\(edge)"] + text
        for file in files {
            lines += ["--\(edge)", "Content-Type: \(Self.type(file))", "Content-Disposition: attachment; \(Self.fileName(file.name))", "Content-Transfer-Encoding: base64", "", Self.base64(file.data)]
        }
        return (lines + ["--\(edge)--", ""]).joined(separator: "\r\n")
    }

    /// Words stay readable, as in most email. Base64 would carry them too, but hiding plain words in it is what junk mail
    /// does, so spam filters count it against an email.
    static func quotedPrintable(_ text: String) -> String {
        let bytes = Array(text.utf8), hex = Array("0123456789ABCDEF".utf8)
        var result: [UInt8] = [], width = 0, index = 0
        result.reserveCapacity(bytes.count + bytes.count / 8)
        /// How long the line break here is, if there is one.
        func lineBreak(at index: Int) -> Int { index >= bytes.count ? 0 : bytes[index] == 10 ? 1 : bytes[index] == 13 && index + 1 < bytes.count && bytes[index + 1] == 10 ? 2 : 0 }
        while index < bytes.count {
            let end = lineBreak(at: index), byte = bytes[index]
            if end > 0 {
                result += [13, 10]
                (width, index) = (0, index + end)
                continue
            }
            // Spaces that end a line can be lost on the way.
            let endsLine = index + 1 == bytes.count || lineBreak(at: index + 1) > 0
            let isPlain = (33...126).contains(byte) && byte != UInt8(ascii: "=") || (byte == 32 || byte == 9) && !endsLine
            // No line may pass 76, with the "=" that says it carries on.
            if width + (isPlain ? 1 : 3) > 75 {
                result += [UInt8(ascii: "="), 13, 10]
                width = 0
            }
            if isPlain { result.append(byte) } else { result += [UInt8(ascii: "="), hex[Int(byte >> 4)], hex[Int(byte & 15)]] }
            width += isPlain ? 1 : 3
            index += 1
        }
        return String(decoding: result, as: UTF8.self)
    }

    private static func base64(_ data: Data) -> String { data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]) }

    /// A received file's type is whatever its sender wrote, so only a plain one goes in a header. An attached email can't
    /// be sent encoded under its own type, and any other way could change it.
    private static func type(_ file: DraftFile) -> String {
        file.type.wholeMatch(of: /[A-Za-z0-9!#$&^_.+-]+\/[A-Za-z0-9!#$&^_.+-]+/) != nil && !["message/", "multipart/"].contains(where: file.type.lowercased().hasPrefix) ? file.type : "application/octet-stream"
    }

    private static func contentID(_ id: String) -> String { oneLine(id).filter { $0.isASCII && !"<> ".contains($0) } }

    /// The name twice: simply for older apps, and in full for any language.
    private static func fileName(_ name: String) -> String {
        let name = oneLine(name), simple = String(name.map { $0.isASCII && !"\"\\".contains($0) ? $0 : "_" })
        let full = name.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._")) ?? simple
        return "filename=\"\(simple)\"" + (simple == name ? "" : "; filename*=UTF-8''\(full)")
    }

    /// Line breaks in a header could smuggle in extra headers.
    private static func oneLine(_ text: String) -> String { text.split(whereSeparator: \.isNewline).joined(separator: " ") }

    private static func sender(_ person: MailContact) -> String {
        let name = oneLine(person.name)
        guard !name.isEmpty, name != person.address else { return person.address }
        return (name.allSatisfy(\.isASCII) ? "\"\(name.filter { !"\"\\".contains($0) })\"" : header(name)) + " <\(person.address)>"
    }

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
            draft.warning = "This sender wants replies at an address \(AppIdentity.name) can't read: \(oneLine(unreadable)). Fill in To yourself."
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
            // Email ends its lines with two characters, which Swift counts as one that isn't "\n".
            let quoted = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { "> \($0)" }.joined(separator: "\n")
            draft.quoted = "On \(message.date.formatted(date: .long, time: .shortened)), \(message.from.name) wrote:\n\(quoted)"
        }
        return draft
    }
}

extension Draft {
    /// The same new email with a signature under an empty line to write on, above any quoted text.
    func signed(_ signature: String?) -> Draft {
        guard let signature, !isSigned, savedID == nil else { return self }
        var draft = self
        draft.body = "\(body)\n\n\(signature)"
        draft.isSigned = true
        return draft
    }

    /// Everything the person can change.
    private var contents: String { ([to, cc, bcc, subject, rich?.html ?? body] + files.map(\.id.uuidString)).joined(separator: "\u{0}") }

    /// Whether closing would lose anything written since `start`. Only taking out the signature leaves nothing to lose.
    func hasChanges(since start: Draft) -> Bool {
        if start.isRestored { return true }
        guard contents != start.contents else { return false }
        guard start.isSigned, body.allSatisfy(\.isWhitespace) else { return true }
        var unsigned = self
        (unsigned.body, unsigned.rich) = (start.body, start.rich)
        return unsigned.contents != start.contents
    }

    /// A draft saved earlier, here or in another app. Throws if its words can't be read, because saving it would lose them.
    init(_ message: GmailMessage, savedID: String, files: [DraftFile], fetched: [String: Data]) throws {
        guard let payload = message.payload, payload.hasWholeBody(fetched: fetched) else { throw MailError.badResponse }
        let to = MailContact.parse(message.header("To")), cc = MailContact.parse(message.header("Cc")), bcc = MailContact.parse(message.header("Bcc"))
        let content = payload.content(fetched: fetched), forwarded = content.html.flatMap(ForwardedHTML.read).flatMap { found in content.text.map { found.rest(of: $0) != nil } ?? true ? found : nil }
        let formatted = forwarded?.own ?? content.html.flatMap { RichText(html: $0) }
        self.init(to: Self.list(to.contacts), cc: Self.list(cc.contacts), bcc: Self.list(bcc.contacts), subject: message.header("Subject") ?? "")
        let text = content.text ?? content.html.flatMap(SimpleHTML.text).map { String($0.characters) } ?? ""
        body = text.replacing("\r\n", with: "\n").trimmingCharacters(in: .newlines)
        if let forwarded {
            // Only your own words can be changed. The rest goes back where it was.
            let names = ForwardedHTML.pictures(in: forwarded.original.html)
            body = forwarded.own.plain
            quoted = content.text.flatMap(forwarded.rest)?.replacing("\r\n", with: "\n") ?? forwarded.original.header + "\n\n" + HTMLText.plain(forwarded.original.html)
            isForward = true
            original = forwarded.original
            original?.pictures = files.filter { ForwardedHTML.shows($0.contentID, type: $0.type, name: $0.name, in: names) }
            self.files = files.filter { !ForwardedHTML.shows($0.contentID, type: $0.type, name: $0.name, in: names) }
        } else if body.allSatisfy(\.isWhitespace), content.html != nil {
            guard let formatted else { throw MailError.draftUnreadable }
            body = formatted.plain
        }
        from = MailContact.list(message.header("From")).first
        savedMessageID = message.id
        if forwarded == nil { self.files = files }
        self.savedID = savedID
        inReplyTo = message.header("In-Reply-To")
        references = message.header("References")
        if inReplyTo != nil { threadID = message.threadId }
        var warnings: [String] = []
        if !to.isComplete || !cc.isComplete || !bcc.isComplete { warnings.append("Some people on this draft couldn't be read. Check who it is going to.") }
        if let formatted {
            if !formatted.isPlain { rich = formatted; body = formatted.plain }
        } else if content.html != nil { warnings.append("This draft has formatting that \(AppIdentity.name) can't keep. Sending or saving it here makes it plain text, with any pictures attached.") }
        warning = warnings.isEmpty ? nil : warnings.joined(separator: " ")
    }

    private static func list(_ people: [MailContact]) -> String { people.map(\.address).joined(separator: ", ") }
}
