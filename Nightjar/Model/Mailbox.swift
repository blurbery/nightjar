import Foundation

enum Mailbox: Hashable, Codable, Sendable {
    case primary, social, promotions, updates, starred, important
    case inbox, forums, snoozed, sent, drafts, allMail, spam, bin
    /// Only the ID, because a label can be renamed while its view is open or saved. `MailStore.title(of:)` has its name.
    case label(id: String)

    static let main: [Mailbox] = [.primary, .social, .promotions, .updates, .starred, .important]
    /// How the menu sets them apart: tabs, marks, what you write, and everything else.
    static let groups: [[Mailbox]] = [[.primary, .social, .promotions, .updates], [.starred, .important, .snoozed], [.sent, .drafts], [.inbox, .allMail, .forums], [.spam, .bin]]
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
        // Which emails count as Primary depends on the tabs someone has in Gmail, so it isn't only a label.
        if self == .primary { return [GmailLabel.inbox] }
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

    /// What to search Gmail for, where labels aren't enough.
    var query: String? { switch self { case .snoozed: "in:snoozed"; case .primary: "category:primary"; default: nil } }
    /// Nothing about an email itself says that it belongs here.
    var isKnownOnlyToGmail: Bool { self == .snoozed }
    /// The labels that decide whether an email belongs here. A change to any other leaves it where Gmail listed it.
    var decidingLabels: Set<String> { Set(labelIDs).union([GmailLabel.spam, GmailLabel.trash]).union(self == .primary ? GmailLabel.otherCategories : []) }
    /// Gmail finds these by searching, which can take a while to notice a change.
    var isFoundBySearch: Bool { self == .primary }
    /// Whether everything in `box` is here too.
    func covers(_ box: Mailbox) -> Bool { self == .primary ? box == .primary : Set(labelIDs).isSubset(of: box.labelIDs) }
    var includesSpamAndBin: Bool { self == .spam || self == .bin }

    /// `folded` are the categories whose tabs are turned off in Gmail, which puts their email in Primary.
    func contains(_ message: MessageRef, folded: Set<String> = []) -> Bool {
        if self == .primary, !message.labels.isDisjoint(with: GmailLabel.otherCategories.subtracting(folded)) { return false }
        return Set(labelIDs).isSubset(of: message.labels) && (includesSpamAndBin || message.labels.isDisjoint(with: [GmailLabel.spam, GmailLabel.trash]))
    }

    func contains(_ thread: MailThread, folded: Set<String> = []) -> Bool { thread.messages.contains { contains($0, folded: folded) } }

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
