import Foundation

/// Gmail's own label IDs.
enum GmailLabel {
    static let inbox = "INBOX", unread = "UNREAD", starred = "STARRED", important = "IMPORTANT"
    static let sent = "SENT", draft = "DRAFT", spam = "SPAM", trash = "TRASH"
    static let categories = ["CATEGORY_PERSONAL", "CATEGORY_SOCIAL", "CATEGORY_PROMOTIONS", "CATEGORY_UPDATES", "CATEGORY_FORUMS"]
}

struct UserLabel: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

struct MessageRef: Hashable, Sendable {
    let id: String
    var labels: Set<String>
}

/// A conversation as shown in a list.
struct MailThread: Identifiable, Hashable, Sendable {
    let id: String
    var sender: String
    var subject: String
    var snippet: String
    var date: Date
    var messages: [MessageRef]

    func has(_ label: String) -> Bool { messages.contains { $0.labels.contains(label) } }
    var isUnread: Bool { has(GmailLabel.unread) }
    var isStarred: Bool { has(GmailLabel.starred) }
    var isImportant: Bool { has(GmailLabel.important) }

    mutating func apply(_ change: LabelChange) {
        for index in messages.indices {
            messages[index].labels.subtract(change.remove)
            messages[index].labels.formUnion(change.add)
        }
    }
}

struct LabelChange: Hashable, Sendable {
    var add: Set<String> = []
    var remove: Set<String> = []
}

/// One request that restores labels on specific messages.
struct LabelRestore: Hashable, Sendable {
    let messageIDs: [String]
    let change: LabelChange
}

extension Collection where Element == MailThread {
    var messageIDs: [String] { flatMap { $0.messages.map(\.id) } }

    /// The exact requests that undo `change`, given how these threads looked before it.
    func restores(undoing change: LabelChange) -> [LabelRestore] {
        let messages = flatMap(\.messages)
        let readd = change.remove.sorted().map { label in
            LabelRestore(messageIDs: messages.filter { $0.labels.contains(label) }.map(\.id), change: LabelChange(add: [label]))
        }
        let removeAgain = change.add.sorted().map { label in
            LabelRestore(messageIDs: messages.filter { !$0.labels.contains(label) }.map(\.id), change: LabelChange(remove: [label]))
        }
        return (readd + removeAgain).filter { !$0.messageIDs.isEmpty }
    }
}

struct MailAttachment: Hashable, Sendable {
    let name: String
    let size: Int
}

/// A single message with its body, loaded when a conversation opens.
struct MailMessage: Identifiable, Hashable, Sendable {
    let id: String
    let sender: String
    let senderAddress: String
    let recipients: String
    let date: Date
    let text: String?
    let html: String?
    let attachments: [MailAttachment]
    var copied = ""
    var replyTo: String?
    var messageID: String?
    var references: String?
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
