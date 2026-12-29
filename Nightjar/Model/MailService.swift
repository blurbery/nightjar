import Foundation

/// Where mail comes from: Gmail, or the built-in sample mailbox.
protocol MailService: Sendable {
    func address() async throws -> String
    func labels() async throws -> [UserLabel]
    /// Gmail never has two labels with the same name, so asking twice can't make two.
    func createLabel(_ name: String) async throws -> UserLabel
    func renameLabel(_ id: String, to name: String) async throws -> UserLabel
    /// Whether each category's tab is turned off in Gmail, so it shows that email in Primary. Leaves out any that can't be told.
    func foldedCategories() async throws -> [String: Bool]
    /// The account's profile photo, if it has one and allows it.
    func photo() async -> Data?
    func threads(in mailbox: Mailbox, pageToken: String?) async throws -> ThreadPage
    func search(_ text: String, pageToken: String?) async throws -> ThreadPage
    /// One conversation, without its contents. Nil if it has gone.
    func thread(_ id: String) async throws -> MailThread?
    /// The same, handing over the first conversations while the rest are still arriving.
    func threads(in mailbox: Mailbox, pageToken: String?, soFar: @escaping @Sendable ([MailThread]) async -> Void) async throws -> ThreadPage
    /// The newest emails from exactly this address, up to 10, leaving out Spam, Bin and drafts.
    func recentEmails(from address: String) async throws -> [SenderEmail]
    /// Who your latest emails went to, newest first, a page at a time.
    func sentEmails(pageToken: String?) async throws -> (emails: [SentEmail], next: String?)
    /// Every email from exactly this address that had arrived by then, with which of `labels` each one has. Leaves out Spam, Bin and drafts.
    func messages(from address: String, before date: Date, inInbox: Bool, knowing labels: Set<String>) async throws -> [MessageRef]
    /// Whether the person has to allow sender rules first.
    var asksBeforeRules: Bool { get }
    /// Only filters that do no more than a sender rule does.
    func rules() async throws -> [SenderRule]
    /// Never makes two, even if an answer is lost.
    func createRule(_ rule: SenderRule) async throws -> SenderRule
    /// Safe to repeat. One that has already gone counts as deleted.
    func deleteRule(_ id: String) async throws
    /// Every email in the conversation. Long ones may still need `finish`.
    func messages(in threadID: String) async throws -> [MailMessage]
    /// The same before anyone has asked for it, so it waits if Gmail's allowance is needed for something else.
    func messagesAhead(in threadID: String) async throws -> [MailMessage]
    /// Fetches the rest of a long email.
    func finish(_ message: MailMessage) async throws -> MailMessage
    /// An attached file, exactly as it was sent. `progress` hears how much has arrived, from 0 to 1.
    func attachment(_ file: MailAttachment, of messageID: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Data
    func unreadCount(in mailbox: Mailbox) async throws -> UnreadCount
    /// Every unread message in the mailbox that had arrived by then, including those not yet loaded.
    func unreadMessageIDs(in mailbox: Mailbox, before date: Date) async throws -> [String]
    /// Changes at most 1,000 messages in one request. Safe to repeat.
    func modify(messageIDs: [String], change: LabelChange) async throws
    /// Sends an email, and removes its saved draft if it has one.
    func send(_ draft: Draft) async throws
    /// The saved draft with this message, ready to carry on writing. Nil if it has gone or changed since.
    func draft(messageID: String) async throws -> Draft?
    func save(_ draft: Draft) async throws
    /// For good. Drafts don't go to Bin. False if the saved draft with this message has gone or changed since.
    func deleteDraft(messageID: String) async throws -> Bool
}

extension MailService {
    func photo() async -> Data? { nil }
    func thread(_ id: String) async throws -> MailThread? { nil }
    func sentEmails(pageToken: String?) async throws -> (emails: [SentEmail], next: String?) { ([], nil) }
    func foldedCategories() async throws -> [String: Bool] { [:] }
    var asksBeforeRules: Bool { false }
    func draft(messageID: String) async throws -> Draft? { nil }
    func save(_ draft: Draft) async throws {}
    func deleteDraft(messageID: String) async throws -> Bool { false }
    func threads(in mailbox: Mailbox, pageToken: String?, soFar: @escaping @Sendable ([MailThread]) async -> Void) async throws -> ThreadPage { try await threads(in: mailbox, pageToken: pageToken) }
    func finish(_ message: MailMessage) async throws -> MailMessage { message }
    func messagesAhead(in threadID: String) async throws -> [MailMessage] { try await messages(in: threadID) }
}

enum MailError: LocalizedError, Equatable {
    /// Gmail has had too many requests for now. It passes within a minute or so.
    case busy
    case signInExpired, signInRejected, missingPermission, offline, noAnswer, maybeSent, server(Int), badResponse
    /// The saved draft was edited, sent or deleted somewhere else after it was opened here.
    case draftChanged
    /// A draft whose words can't be read, so saving it here would lose them.
    case draftUnreadable
    /// Signed in to a different account while an email from this one was open.
    case otherAccount(String)
    /// Sender rules need a permission of their own, which isn't there. Nothing else is affected.
    case rulesNotAllowed
    case ruleRefused
    /// Different from what was on screen when it was changed.
    case ruleChanged
    /// Gmail may have made it, but hasn't said.
    case ruleUncertain
    /// Gmail said no, but an earlier try at the same thing got no answer and may have worked.
    case refusedAfterTrying(Int)
    /// An attached file that has gone, or that Gmail doesn't hand over.
    case fileUnavailable

    var errorDescription: String? {
        switch self {
        case .signInExpired: "Your Google sign-in has expired. Please sign in again."
        case .signInRejected: "Google didn't accept this sign-in. Check that the client ID and bundle ID match your Google project."
        case .missingPermission: "\(AppIdentity.name) needs permission to read and organise your email. Sign in again and tick the Gmail box."
        case .maybeSent: "The connection dropped while sending. Look in Sent before trying again, so it doesn't go twice."
        case .noAnswer: "Gmail didn't answer. Try again shortly."
        case .offline: "You appear to be offline."
        case .busy: "Gmail is limiting how much \(AppIdentity.name) can ask for. Try again in a minute."
        case .server(let code), .refusedAfterTrying(let code): "Gmail had a problem (error \(code)). Try again shortly."
        case .badResponse: "Gmail sent something \(AppIdentity.name) couldn't read."
        case .fileUnavailable: "Gmail no longer has this file, or doesn't give it to \(AppIdentity.name). Try opening the email in Gmail."
        case .draftChanged: "This draft was changed, sent or deleted somewhere else."
        case .draftUnreadable: "This draft has a layout \(AppIdentity.name) can't edit. Open it in Gmail instead."
        case .otherAccount(let address): "That's a different account. Sign in as \(address) to carry on, or sign out in Settings to change account."
        case .rulesNotAllowed: "Google hasn't allowed \(AppIdentity.name) to set rules. Try again, and tick the box about settings and filters when Google asks."
        case .ruleChanged: "The rules for this sender have changed in Gmail, so nothing was done. Look at them again first."
        case .ruleUncertain: "Gmail didn't say whether it made this rule. Look here again in a minute before trying again."
        case .ruleRefused: "Gmail didn't accept this rule. The label has to still exist, and Gmail allows 1,000 filters."
        }
    }

    var needsSignIn: Bool { self == .signInExpired || self == .missingPermission }

    /// The request got as far as Gmail, but the outcome isn't known.
    var mayHaveWorked: Bool {
        switch self {
        case .server(let code): code >= 500
        case .noAnswer, .refusedAfterTrying: true
        default: false
        }
    }

    /// Gmail said no, so trying the same thing again won't help. Anything else may still go through, or already have.
    var isRefusal: Bool {
        switch self {
        case .server(let code): code < 500 && code != 429 && code != 403
        case .badResponse, .signInRejected, .maybeSent, .refusedAfterTrying, .draftChanged, .draftUnreadable, .otherAccount, .rulesNotAllowed, .ruleRefused, .ruleChanged, .ruleUncertain, .fileUnavailable: true
        case .signInExpired, .missingPermission, .offline, .noAnswer, .busy: false
        }
    }
}
