import Foundation

enum Mailbox: Hashable, Sendable {
    case primary, social, promotions, updates, starred, important
    case inbox, forums, snoozed, sent, drafts, allMail, spam, bin
    /// Only the ID, because a label can be renamed while its view is open or saved. `MailStore.title(of:)` has its name.
    case label(id: String)

    static let main: [Mailbox] = [.primary, .social, .promotions, .updates, .starred, .important]
    static let folders: [Mailbox] = [.sent, .drafts, .spam, .bin, .allMail, .inbox, .snoozed, .forums]
    static let movable: [Mailbox] = [.primary, .social, .promotions, .updates, .forums]

    /// What a built-in view is called. For any view, including labels, use `MailStore.title(of:)`.
    var title: String {
        switch self {
        case .primary: "Primary"
        case .social: "Social"
        case .promotions: "Promotions"
        case .updates: "Updates"
        case .starred: "Starred"
        case .important: "Important"
        case .inbox: "Whole inbox"
        case .forums: "Forums"
        case .snoozed: "Snoozed"
        case .sent: "Sent"
        case .drafts: "Drafts"
        case .allMail: "All mail"
        case .spam: "Spam"
        case .bin: "Bin"
        case .label: "Label"
        }
    }

    var symbol: String {
        switch self {
        case .primary: "tray"
        case .social: "person.2"
        case .promotions: "tag"
        case .updates: "info.circle"
        case .starred: "star"
        case .important: "chevron.right.2"
        case .inbox: "tray.2"
        case .forums: "bubble.left.and.bubble.right"
        case .snoozed: "clock"
        case .sent: "paperplane"
        case .drafts: "doc"
        case .allMail: "archivebox"
        case .spam: "exclamationmark.triangle"
        case .bin: "trash"
        case .label: "circle.fill"
        }
    }

    /// The category label that places mail in this view, if it is a category.
    var category: String? {
        switch self {
        case .primary: "CATEGORY_PERSONAL"
        case .social: "CATEGORY_SOCIAL"
        case .promotions: "CATEGORY_PROMOTIONS"
        case .updates: "CATEGORY_UPDATES"
        case .forums: "CATEGORY_FORUMS"
        default: nil
        }
    }

    /// Labels a message must have to appear here.
    var labelIDs: [String] {
        if let category { return [GmailLabel.inbox, category] }
        switch self {
        case .starred: return [GmailLabel.starred]
        case .important: return [GmailLabel.inbox, GmailLabel.important]
        case .inbox: return [GmailLabel.inbox]
        case .sent: return [GmailLabel.sent]
        case .drafts: return [GmailLabel.draft]
        case .spam: return [GmailLabel.spam]
        case .bin: return [GmailLabel.trash]
        case .label(let id): return [id]
        default: return []
        }
    }

    var query: String? { self == .snoozed ? "in:snoozed" : nil }
    var includesSpamAndBin: Bool { self == .spam || self == .bin }

    func contains(_ message: MessageRef) -> Bool {
        Set(labelIDs).isSubset(of: message.labels) && (includesSpamAndBin || message.labels.isDisjoint(with: [GmailLabel.spam, GmailLabel.trash]))
    }

    func contains(_ thread: MailThread) -> Bool { thread.messages.contains(where: contains) }

    /// The conversation as this view should treat it: the binned messages in Bin, the spam in Spam, and neither
    /// anywhere else. What a row shows and what its actions touch both come from here, so they always agree.
    func scoped(_ thread: MailThread) -> MailThread {
        var thread = thread
        thread.messages.removeAll { message in
            switch self {
            case .bin: !message.has(GmailLabel.trash)
            case .spam: !message.has(GmailLabel.spam) || message.has(GmailLabel.trash)
            // Gmail refuses label changes on drafts, and the emails around a draft aren't what was asked for.
            case .drafts: true
            default: message.has(GmailLabel.trash) || message.has(GmailLabel.spam)
            }
        }
        return thread
    }
}
