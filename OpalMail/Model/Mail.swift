import Foundation

/// Gmail's own label IDs.
enum GmailLabel {
    static let inbox = "INBOX", unread = "UNREAD", starred = "STARRED", important = "IMPORTANT"
    static let sent = "SENT", draft = "DRAFT", spam = "SPAM", trash = "TRASH"
    /// The rest of Gmail's own, none of which email can be sent to by a rule.
    static let others: Set = [inbox, unread, starred, important, sent, draft, spam, trash, "CHAT"]
    static let categories = ["CATEGORY_PERSONAL", "CATEGORY_SOCIAL", "CATEGORY_PROMOTIONS", "CATEGORY_UPDATES", "CATEGORY_FORUMS"]
    static let otherCategories = Set(categories.dropFirst())
}

struct UserLabel: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

struct MessageRef: Hashable, Sendable {
    let id: String
    var labels: Set<String>

    func has(_ label: String) -> Bool { labels.contains(label) }
}

/// A conversation as shown in a list. Drafts are left out, because Gmail refuses label changes on them.
struct MailThread: Identifiable, Hashable, Sendable {
    static let noSubject = "(No subject)"

    let id: String
    var sender: String
    var subject: String
    var snippet: String
    var date: Date
    var messages: [MessageRef]
    /// The messages in it that are still being written, oldest first.
    var drafts: [String] = []
    /// How many emails the conversation has, whichever of them this view covers.
    var count = 1
    /// Who sent the newest email that came to you. Nil if you only sent some.
    var from: MailContact?

    func has(_ label: String) -> Bool { messages.contains { $0.has(label) } }
    var isUnread: Bool { has(GmailLabel.unread) }
    var isStarred: Bool { has(GmailLabel.starred) }
    var isImportant: Bool { has(GmailLabel.important) }

    /// Applies edits and says whether any of them concerned this conversation.
    mutating func apply(_ edits: [LabelEdit]) -> Bool {
        var changed = false
        for edit in edits {
            for index in messages.indices where edit.messageIDs.contains(messages[index].id) {
                messages[index].labels = edit.change.applied(to: messages[index].labels)
                changed = true
            }
        }
        return changed
    }
}

struct LabelChange: Hashable, Sendable {
    var add: Set<String> = []
    var remove: Set<String> = []

    static let read = LabelChange(remove: [GmailLabel.unread])

    /// Leaves out anything already true of these labels, so undo restores only what really changed.
    func effective(on labels: Set<String>) -> LabelChange { LabelChange(add: add.subtracting(labels), remove: remove.intersection(labels)) }
    func applied(to labels: Set<String>) -> Set<String> { labels.subtracting(remove).union(add) }
    var inverse: LabelChange { LabelChange(add: remove, remove: add) }
    var isEmpty: Bool { add.isEmpty && remove.isEmpty }
    /// Whether this can change which lists an email is in. Reading one never does.
    var movesMail: Bool { !add.union(remove).subtracting([GmailLabel.unread]).isEmpty }
}

/// One change to make to a set of messages.
struct LabelEdit: Hashable, Sendable {
    var messageIDs: Set<String>
    let change: LabelChange

    /// Groups messages by the change each one really needs.
    static func edits(for messages: [MessageRef], _ change: LabelChange) -> [LabelEdit] {
        Dictionary(grouping: messages) { change.effective(on: $0.labels) }
            .filter { !$0.key.isEmpty }
            .map { LabelEdit(messageIDs: Set($0.value.map(\.id)), change: $0.key) }
    }

    var inverse: LabelEdit { LabelEdit(messageIDs: messageIDs, change: change.inverse) }
}

/// One line of someone's recent emails, with the conversation it is in, so opening it is instant.
struct SenderEmail: Identifiable, Hashable, Sendable {
    let id: String
    let subject: String
    let date: Date
    var thread: MailThread

    var isUnread: Bool { labels.contains(GmailLabel.unread) }
    var labels: Set<String> { thread.messages.first { $0.id == id }?.labels ?? [] }
}

/// A single message with its body, loaded when a conversation opens.
struct MailMessage: Identifiable, Hashable, Sendable {
    let id: String
    let from: MailContact
    var to: [MailContact] = []
    var cc: [MailContact] = []
    var replyTo: [MailContact] = []
    let date: Date
    var snippet = ""
    var text: String?
    /// The text with its links found, ready to show.
    var linkedText: AttributedString?
    var html: HTMLBody?
    /// The HTML exactly as it was sent, for forwarding it. Never shown: `html` is the safe version.
    var source: String?
    var attachments: [MailAttachment] = []
    /// Files that aren't listed with the email, such as pictures inside it that have no name.
    var embedded: [MailAttachment] = []
    /// This email's own subject. The conversation shows the first one's.
    var subject: String?
    var messageID: String?
    var references: String?
    var isDraft = false
    /// The labels it had when it was loaded, if known.
    var labels: Set<String>?
    /// The sender asked for replies somewhere Opal Mail can't read, so a reply mustn't guess.
    var unreadableReplyTo: String?
    /// Someone in To or Cc couldn't be read, so "Reply all" would miss them.
    var hasUnreadableRecipients = false
    /// Gmail stores long bodies separately. Set until this one has been fetched.
    var unfinished: GmailMessage?

    /// Who it went to, in a few words: "To you and 2 others". Never a number if some couldn't be read. Nil if it doesn't say.
    func sentTo(_ ownAddress: String) -> String? {
        let everyone = to + cc
        guard let first = everyone.first(where: { $0.isAt(ownAddress) }) ?? everyone.first else { return hasUnreadableRecipients ? "To someone whose address can't be read" : nil }
        let name = first.isAt(ownAddress) ? "you" : first.name, others = everyone.count - 1
        if hasUnreadableRecipients { return "To \(name) and others" }
        return "To \(name)" + (others == 0 ? "" : others == 1 ? " and 1 other" : " and \(others) others")
    }
}

struct ThreadPage: Sendable {
    var threads: [MailThread]
    var nextPageToken: String?
}

/// An unread total. Gmail pages results, so large totals are shown as "99+".
struct UnreadCount: Hashable, Sendable {
    var value: Int
    var hasMore = false
    var text: String { hasMore ? "\(value)+" : "\(value)" }
}
