import Foundation

/// A made-up mailbox held in memory, for trying the app without signing in.
actor SampleMailService: MailService {
    private var threads: [MailThread]
    private var bodies: [String: String] = [:]
    private var drafts: [String: Draft] = [:]
    private var senderRules: [SenderRule] = []
    private var userLabels = [UserLabel(id: "L_home", name: "Home"), UserLabel(id: "L_travel", name: "Travel"), UserLabel(id: "L_work", name: "Work")]
    /// Emails you wrote here, sent or not.
    private var written: [String: Draft] = [:]

    private static let rows: [(String, String, String, String, String)] = [
        ("Maya Fernandes", "Saturday dinner?", "PERSONAL", "uis", "We finally got a table at the little place by the harbour. Seven thirty for six of us.\n\nCan you let me know tonight if you and Sam are in? They hold it until tomorrow lunchtime."),
        ("Oakfield Dental", "Your check-up is on 6 January", "PERSONAL", "ui", "This is a reminder of your appointment on Wednesday 6 January at 10:20.\n\nReply to this email if you need another time."),
        ("Tom Reyes", "Photos from the hike", "PERSONAL", "u", "I sorted through them last night and kept the good ones. The ridge shots came out better than I expected."),
        ("Priya Shah", "Re: Flat keys", "PERSONAL", "is", "Spare set is with the neighbour at number 12. They are in most evenings after six."),
        ("Harbour Lettings", "Boiler service booked", "PERSONAL", "i", "The engineer will visit on Tuesday 5 January between 9 and 11."),
        ("Leo Marsh", "That book I mentioned", "PERSONAL", "", "Found it. I will drop it round this week, no rush getting it back."),
        ("Nina Cole", "Quiz team name", "PERSONAL", "", "Votes so far are three for the pun and one for literally anything else."),
        ("Climbing Club", "Three people replied to your post", "SOCIAL", "u", "Your question about beginner routes has three new replies."),
        ("Photo Circle", "Jules shared an album with you", "SOCIAL", "u", "Jules added 24 photos to Winter Market."),
        ("Running Group", "Sunday route is up", "SOCIAL", "", "Eight kilometres, mostly flat, coffee afterwards."),
        ("Fern & Field", "Winter sale starts today", "PROMOTIONS", "u", "Up to 40% off coats and knitwear until Sunday."),
        ("Bean Street Coffee", "Your free bag is waiting", "PROMOTIONS", "u", "Order any two bags this week and the third is on us."),
        ("Paper Lantern", "New notebooks are here", "PROMOTIONS", "u", "Four covers, dotted or plain."),
        ("Loop Audio", "Last day for free delivery", "PROMOTIONS", "", "Order before midnight."),
        ("Parcelway", "Your parcel arrives today", "UPDATES", "ui", "Your driver expects to reach you between 13:10 and 14:10."),
        ("City Water", "Your December bill is ready", "UPDATES", "u", "Your bill is ready to view. Payment is collected automatically on 4 January."),
        ("Rail Tickets", "Booking confirmed", "UPDATES", "is", "Two adults, 30 December, coach C, seats 41 and 42."),
        // Archived, so only in All mail and on their sender's profile.
        ("Maya Fernandes", "Harbour walk on Sunday", "PERSONAL", "a", "Meet by the ferry steps at ten. Bring a coat, it was windy last time."),
        ("Maya Fernandes", "Sam's birthday present", "PERSONAL", "a", "I found the record we talked about. Shall we split it?"),
        ("Fern & Field", "Your autumn receipt", "UPDATES", "a", "Thank you for your order. One scarf, dark green."),
    ]

    /// The second made-up account, for trying to change between them.
    private static let otherRows: [(String, String, String, String, String)] = [
        ("Ines Duarte", "Draft agenda for Thursday", "PERSONAL", "ui", "Here is what I have so far. Add anything I missed before tomorrow.\n\nWe have the big room until noon."),
        ("Marcus Webb", "Re: Poster proofs", "PERSONAL", "us", "The second version reads much better. Shall we send it to print?"),
        ("Studio Bookings", "Your room is confirmed", "UPDATES", "", "Room 4, Thursday from 09:30 to 12:00."),
        ("Print Works", "Your quote is ready", "UPDATES", "u", "Two hundred posters, delivered by Friday."),
        ("Design Evenings", "This month's talk", "SOCIAL", "", "Doors open at half past six, and the talk starts at seven."),
        ("Ines Duarte", "Notes from last week", "PERSONAL", "a", "I tidied these up. Tell me if something looks wrong."),
    ]
    static let addresses = ["you@example.com", "studio@example.com"]
    private let ownAddress: String
    private var isFirst: Bool { ownAddress == Self.addresses[0] }

    private static let newsletter = """
    <table width="600" style="background:#23344d;color:#fff"><tr><td style="padding:28px"><h1 style="margin:0">Winter sale</h1><p>Up to 40% off coats and knitwear until Sunday.</p>
    <a href="https://example.com/sale" style="color:#ffb199">See the sale</a></td></tr></table><p>Wool coats, scarves and boots are all included.</p>
    <img src="https://example.com/coat.png" width="560" alt="A wool coat"><script>document.body.innerHTML = "Scripts must not run"</script>
    """

    init(now: Date = .now, address: String = addresses[0]) {
        ownAddress = address
        var bodies: [String: String] = [:]
        threads = (address == Self.addresses[0] ? Self.rows : Self.otherRows).enumerated().map { index, row in
            var labels: Set<String> = ["CATEGORY_\(row.2)"]
            if !row.3.contains("a") { labels.insert(GmailLabel.inbox) }
            if row.3.contains("u") { labels.insert(GmailLabel.unread) }
            if row.3.contains("i") { labels.insert(GmailLabel.important) }
            if row.3.contains("s") { labels.insert(GmailLabel.starred) }
            if row.0 == "Harbour Lettings" { labels.insert("L_home") }
            if row.0 == "Rail Tickets" { labels.formUnion(["L_travel", "L_home"]) }
            let id = "sample-\(index)"
            bodies[id] = row.4
            return MailThread(id: id, sender: row.0, subject: row.1, snippet: row.4.replacing("\n\n", with: " "),
                              date: now.addingTimeInterval(Double(-index) * 9_000 - 600), messages: [MessageRef(id: id, labels: labels)], from: MailContact(name: row.0, address: Self.address(of: row.0)))
        }
        self.bodies = bodies
        if address != Self.addresses[0] { userLabels = [UserLabel(id: "L_clients", name: "Clients")] }
    }

    private static func address(of name: String) -> String { name.lowercased().split { !$0.isLetter }.joined(separator: ".") + "@example.com" }

    func address() -> String { ownAddress }
    func labels() -> [UserLabel] { UserLabel.sorted(userLabels) }

    func createLabel(_ name: String) throws -> UserLabel {
        let label = UserLabel(id: "L_\(UUID().uuidString)", name: try UserLabel.name(from: name, among: userLabels))
        userLabels.append(label)
        return label
    }

    func renameLabel(_ id: String, to name: String) throws -> UserLabel {
        guard let index = userLabels.firstIndex(where: { $0.id == id }) else { throw LabelProblem.gone }
        userLabels[index] = UserLabel(id: id, name: try UserLabel.name(from: name, among: userLabels.filter { $0.id != id }))
        return userLabels[index]
    }

    func threads(in mailbox: Mailbox, pageToken: String?) -> ThreadPage {
        ThreadPage(threads: mailbox == .snoozed ? [] : threads.filter { mailbox.contains($0) })
    }

    func thread(_ id: String) -> MailThread? { threads.first { $0.id == id } }

    func search(_ text: String, pageToken: String?) -> ThreadPage {
        ThreadPage(threads: threads.filter { "\($0.sender) \($0.subject) \($0.snippet)".localizedStandardContains(text) })
    }

    func messages(from address: String, before date: Date, inInbox: Bool, knowing labels: Set<String>) -> [MessageRef] {
        threads.filter { $0.from?.isAt(address) == true && $0.date <= date }.flatMap(\.messages)
            .filter { !$0.has(GmailLabel.spam) && !$0.has(GmailLabel.trash) && (!inInbox || $0.has(GmailLabel.inbox)) }
    }

    func rules() -> [SenderRule] { senderRules }

    func createRule(_ rule: SenderRule) -> SenderRule {
        var made = rule
        made.id = UUID().uuidString
        senderRules.append(made)
        return made
    }

    func deleteRule(_ id: String) { senderRules.removeAll { $0.id == id } }

    func recentEmails(from address: String) -> [SenderEmail] {
        threads.filter { $0.from?.isAt(address) == true && !$0.has(GmailLabel.spam) && !$0.has(GmailLabel.trash) }.sorted { $0.date > $1.date }.prefix(10)
            .map { SenderEmail(id: $0.id, subject: $0.subject, date: $0.date, thread: $0) }
    }

    func sentEmails(pageToken: String?) -> (emails: [SentEmail], next: String?) {
        let names = isFirst ? ["Maya Fernandes", "Sam Okafor", "Tom Reyes", "Maya Fernandes", "Priya Shah", "Leo Marsh", "Nina Cole"] : ["Ines Duarte", "Marcus Webb"]
        return (names.enumerated().map { SentEmail(people: [MailContact(name: $1, address: Self.address(of: $1))], date: .now.addingTimeInterval(Double(-$0) * 86_400)) }, nil)
    }

    func messages(in threadID: String) throws -> [MailMessage] {
        guard let thread = threads.first(where: { $0.id == threadID }) else { throw MailError.badResponse }
        if let draft = written[threadID] {
            let page = draft.original == nil ? nil : draft.html
            let files = draft.files.enumerated().map { MailAttachment(name: $1.name, size: $1.data.count, type: $1.type, position: $0, attachmentID: "sample") }
            return [MailMessage(id: thread.id, from: MailContact(name: "You", address: address()), to: draft.recipients(draft.to).map { MailContact(name: $0, address: $0) }, date: thread.date, snippet: thread.snippet,
                                text: bodies[threadID], linkedText: bodies[threadID].map(HTMLBody.linked), html: page.map(HTMLBody.init), source: page, attachments: files)]
        }
        return [MailMessage(id: thread.id, from: thread.from ?? MailContact(name: "You", address: address()), to: [MailContact(name: "You", address: address())] + (thread.sender == "Maya Fernandes" ? [MailContact(name: "Sam", address: "sam@example.com")] : []),
                            date: thread.date, snippet: thread.snippet, text: bodies[threadID],
                            linkedText: bodies[threadID].map(HTMLBody.linked), html: thread.sender == "Fern & Field" ? HTMLBody(Self.newsletter) : nil, source: thread.sender == "Fern & Field" ? Self.newsletter : nil,
                            attachments: SampleFiles.attachments(of: thread.sender))]
    }

    /// Takes a moment, so its progress can be seen.
    func attachment(_ file: MailAttachment, of messageID: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        if let files = written[messageID]?.files, files.indices.contains(file.position) { return files[file.position].data }
        guard let sender = threads.first(where: { $0.id == messageID })?.sender, let files = SampleFiles.all[sender], files.indices.contains(file.position) else { throw MailError.fileUnavailable }
        for step in 1...5 {
            try await Task.sleep(for: .milliseconds(100))
            progress(Double(step) / 5)
        }
        return files[file.position].data
    }

    func unreadCount(in mailbox: Mailbox) -> UnreadCount { UnreadCount(value: unreadMessageIDs(in: mailbox, before: .distantFuture).count) }

    func unreadMessageIDs(in mailbox: Mailbox, before date: Date) -> [String] {
        threads(in: mailbox, pageToken: nil).threads.filter { $0.date <= date }.flatMap(\.messages).filter { $0.labels.contains(GmailLabel.unread) }.map(\.id)
    }

    func modify(messageIDs: [String], change: LabelChange) {
        let ids = Set(messageIDs)
        for index in threads.indices { _ = threads[index].apply([LabelEdit(messageIDs: ids, change: change)]) }
    }

    /// Nothing leaves the device: the email just appears in the sample Sent folder.
    func send(_ draft: Draft) {
        remove(draft.savedID)
        add(draft, id: draft.id.uuidString, as: GmailLabel.sent)
    }

    func save(_ draft: Draft) {
        remove(draft.savedID)
        var saved = draft
        let id = draft.savedID ?? draft.id.uuidString
        saved.savedID = id
        // As Gmail gives them back: a design is kept apart, and plain words become one text.
        if draft.original == nil {
            saved.body = draft.fullBody
            saved.quoted = ""
            saved.isForward = false
        }
        saved.incoming = nil
        saved.isSigned = false
        drafts[id] = saved
        add(draft, id: id, as: GmailLabel.draft)
    }

    func draft(messageID: String) -> Draft? { drafts[messageID] }

    func deleteDraft(messageID: String) -> Bool {
        defer { remove(messageID) }
        return drafts[messageID] != nil
    }

    private func remove(_ id: String?) {
        guard let id else { return }
        drafts[id] = nil
        written[id] = nil
        threads.removeAll { $0.id == id }
    }

    private func add(_ draft: Draft, id: String, as label: String) {
        bodies[id] = draft.fullBody
        written[id] = draft
        threads.insert(MailThread(id: id, sender: "To: \(draft.to)", subject: draft.subject.isEmpty ? MailThread.noSubject : draft.subject, snippet: draft.body, date: .now,
                                  messages: [MessageRef(id: id, labels: [label])], drafts: label == GmailLabel.draft ? [id] : []), at: 0)
    }
}
