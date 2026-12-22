import Foundation

/// Where mail comes from: Gmail, or the built-in sample mailbox.
protocol MailService: Sendable {
    func address() async throws -> String
    func labels() async throws -> [UserLabel]
    /// The account's profile photo, if it has one and allows it.
    func photo() async -> Data?
    func threads(in mailbox: Mailbox, pageToken: String?) async throws -> ThreadPage
    func search(_ text: String, pageToken: String?) async throws -> ThreadPage
    /// The same, handing over the first conversations while the rest are still arriving.
    func threads(in mailbox: Mailbox, pageToken: String?, soFar: @escaping @Sendable ([MailThread]) async -> Void) async throws -> ThreadPage
    /// Every email in the conversation. Long ones may still need `finish`.
    func messages(in threadID: String) async throws -> [MailMessage]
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
    func draft(messageID: String) async throws -> Draft? { nil }
    func save(_ draft: Draft) async throws {}
    func deleteDraft(messageID: String) async throws -> Bool { false }
    func threads(in mailbox: Mailbox, pageToken: String?, soFar: @escaping @Sendable ([MailThread]) async -> Void) async throws -> ThreadPage { try await threads(in: mailbox, pageToken: pageToken) }
    func finish(_ message: MailMessage) async throws -> MailMessage { message }
}

enum MailError: LocalizedError, Equatable {
    case signInExpired, signInRejected, missingPermission, offline, noAnswer, maybeSent, server(Int), badResponse
    /// The saved draft was edited, sent or deleted somewhere else after it was opened here.
    case draftChanged
    /// A draft whose words can't be read, so saving it here would lose them.
    case draftUnreadable
    /// Signed in to a different account while an email from this one was open.
    case otherAccount(String)
    /// Gmail said no, but an earlier try at the same thing got no answer and may have worked.
    case refusedAfterTrying(Int)
    /// An attached file that has gone, or that Gmail doesn't hand over.
    case fileUnavailable

    var errorDescription: String? {
        switch self {
        case .signInExpired: "Your Google sign-in has expired. Please sign in again."
        case .signInRejected: "Google didn't accept this sign-in. Check that the client ID and bundle ID match your Google project."
        case .missingPermission: "Opal Mail needs permission to read and organise your email. Sign in again and tick the Gmail box."
        case .maybeSent: "The connection dropped while sending. Look in Sent before trying again, so it doesn't go twice."
        case .noAnswer: "Gmail didn't answer. Try again shortly."
        case .offline: "You appear to be offline."
        case .server(let code), .refusedAfterTrying(let code): "Gmail had a problem (error \(code)). Try again shortly."
        case .badResponse: "Gmail sent something Opal Mail couldn't read."
        case .fileUnavailable: "Gmail no longer has this file, or doesn't give it to Opal Mail. Try opening the email in Gmail."
        case .draftChanged: "This draft was changed, sent or deleted somewhere else."
        case .draftUnreadable: "This draft has a layout Opal Mail can't edit. Open it in Gmail instead."
        case .otherAccount(let address): "That's a different account. Sign in as \(address) to finish this email."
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
        case .badResponse, .signInRejected, .maybeSent, .refusedAfterTrying, .draftChanged, .draftUnreadable, .otherAccount, .fileUnavailable: true
        case .signInExpired, .missingPermission, .offline, .noAnswer: false
        }
    }
}
