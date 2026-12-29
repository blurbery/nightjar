import UserNotifications

/// iOS runs this for a moment when the relay wakes the device, even when the app is closed. It finds out what is new and
/// writes the notification.
///
/// Everything it keeps is only touched on the main thread, which is what makes it safe to share.
final class AlertService: UNNotificationServiceExtension, @unchecked Sendable {
    private struct Pending: @unchecked Sendable { let content: UNMutableNotificationContent, finish: (UNNotificationContent) -> Void }
    private var pending: Pending?
    private var work: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler finish: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return finish(request.content) }
        AlertContent.useInstalledName(content)
        let new = Pending(content: content, finish: finish)
        let id = content.userInfo[AlertContent.account] as? String, hint = content.userInfo[AlertContent.history] as? String
        DispatchQueue.main.async { [self] in
            pending = new
            work = Task { @MainActor in await write(id, hint: hint) }
        }
    }

    /// iOS allows about half a minute. If the lookup times out, deliver the fallback with the installed app name.
    override func serviceExtensionTimeWillExpire() {
        let end = { [self] in
            work?.cancel()
            deliver()
        }
        if Thread.isMainThread { end() } else { DispatchQueue.main.sync(execute: end) }
    }

    private func deliver() {
        guard let ready = pending else { return }
        pending = nil
        ready.finish(ready.content)
    }

    @MainActor private func write(_ id: String?, hint: String?) async {
        defer { deliver() }
        guard let content = pending?.content, let mail = NewMail.bundled, let storage = AlertStorage.keychain, let accounts = storage.accounts() else { return }
        // Turned off, or signed out, before the relay heard about it.
        guard let account = accounts.first(where: { $0.id == id }) else { return AlertContent.makeQuiet(content) }
        let news = await mail.check(account.id, hint: hint)
        guard pending != nil else { return }
        let center = UNUserNotificationCenter.current()
        let shown = await center.deliveredNotifications().map { ($0.request.identifier, $0.request.content.userInfo) }
        let outdated = AlertContent.outdated(shown, gone: news.gone, in: account.id), waiting = AlertContent.waiting(shown, without: outdated) + news.emails.count
        center.removeDeliveredNotifications(withIdentifiers: outdated)
        content.badge = waiting as NSNumber
        // The other is only for when this is shown, which it isn't while the app is open.
        try? await center.setBadgeCount(waiting)
        guard pending != nil else { return }
        switch news.state {
        case .unsure where news.emails.isEmpty: return
        case .ended(let isNew):
            if isNew { AlertContent.sayEnded(content, account) } else { AlertContent.makeQuiet(content) }
        case .checked, .unsure:
            guard let newest = news.emails.last else { return AlertContent.makeQuiet(content) }
            // This one can be only one email, so any others get a notification of their own.
            for email in news.emails.dropLast() {
                let other = UNMutableNotificationContent()
                AlertContent.fill(other, with: email, in: account, showsAddress: accounts.count > 1)
                try? await center.add(UNNotificationRequest(identifier: email.id, content: other, trigger: nil))
            }
            AlertContent.fill(content, with: newest, in: account, showsAddress: accounts.count > 1)
        }
    }
}
