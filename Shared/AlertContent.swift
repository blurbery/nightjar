import UserNotifications

/// What a notification says and carries. The app reads it back when one is tapped or no longer needed.
enum AlertContent {
    static let account = "account", thread = "thread", email = "email", quiet = "quiet", history = "history"

    /// The sender, and the subject under it. `address` is given when there are several accounts, to say which.
    static func fill(_ content: UNMutableNotificationContent, with new: NewEmail, in account: AlertAccount, showsAddress: Bool) {
        content.title = new.sender
        content.subtitle = showsAddress ? account.address : ""
        content.body = new.subject
        content.sound = .default
        content.interruptionLevel = .active
        content.threadIdentifier = account.id
        content.userInfo = [Self.account: account.id, thread: new.threadID, email: new.id]
    }

    /// A relay can predate an app rename. Use the installed name even when Gmail times out.
    static func useInstalledName(_ content: UNMutableNotificationContent) { content.title = AppIdentity.name }

    /// Something changed, but nothing worth interrupting for. iOS insists on showing something, so this makes no sound and
    /// lights nothing up, and the next one takes its place.
    static func makeQuiet(_ content: UNMutableNotificationContent) {
        content.title = ""
        content.subtitle = ""
        content.body = "No new email"
        content.sound = nil
        content.interruptionLevel = .passive
        content.relevanceScore = 0
        content.userInfo = [quiet: true]
    }

    static func sayEnded(_ content: UNMutableNotificationContent, _ account: AlertAccount) {
        content.title = "Sign in again"
        content.subtitle = ""
        content.body = "Google needs you to sign in to \(account.address) again before \(AppIdentity.name) can tell you about new email."
        content.sound = .default
        content.userInfo = [Self.account: account.id]
    }

    /// The number on the app's icon: how many emails still have a notification waiting, apart from those being taken away.
    static func waiting(_ shown: [(identifier: String, info: [AnyHashable: Any])], without gone: [String]) -> Int {
        Set(shown.filter { !gone.contains($0.identifier) }.compactMap { $0.info[email] as? String }).count
    }

    /// Which notifications on screen to take away: earlier quiet ones, and those for emails that need no telling any more.
    static func outdated(_ shown: [(identifier: String, info: [AnyHashable: Any])], gone: Set<String>, in account: String) -> [String] {
        shown.filter { $0.info[quiet] != nil || $0.info[Self.account] as? String == account && ($0.info[email] as? String).map(gone.contains) == true }.map(\.identifier)
    }
}
