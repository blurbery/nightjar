import Foundation

/// Where mail comes from: Gmail, or the built-in sample mailbox.
protocol MailService: Sendable {
    func address() async throws -> String
    func labels() async throws -> [UserLabel]
    func threads(in mailbox: Mailbox, pageToken: String?) async throws -> ThreadPage
    func search(_ text: String, pageToken: String?) async throws -> ThreadPage
    func messages(in threadID: String) async throws -> [MailMessage]
    func unreadCount(in mailbox: Mailbox) async throws -> UnreadCount
    /// Every unread message in the mailbox, including those not yet loaded.
    func unreadMessageIDs(in mailbox: Mailbox) async throws -> [String]
    /// Changes at most 1,000 messages in one request.
    func modify(messageIDs: [String], change: LabelChange) async throws
    func send(_ draft: Draft) async throws
}

enum MailError: LocalizedError, Equatable {
    case signInExpired, signInRejected, missingPermission, offline, maybeSent, server(Int), badResponse

    var errorDescription: String? {
        switch self {
        case .signInExpired: "Your Google sign-in has expired. Please sign in again."
        case .signInRejected: "Google didn't accept this sign-in. Check that the client ID and bundle ID match your Google project."
        case .missingPermission: "Opal Mail needs permission to read and organise your email. Sign in again and tick the Gmail box."
        case .maybeSent: "The connection dropped while sending. Look in Sent before trying again, so it doesn't go twice."
        case .offline: "You appear to be offline."
        case .server(let code): "Gmail had a problem (error \(code)). Try again shortly."
        case .badResponse: "Gmail sent something Opal Mail couldn't read."
        }
    }

    var needsSignIn: Bool { self == .signInExpired || self == .missingPermission }
}
