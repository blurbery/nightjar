import Foundation
import Observation
import UIKit
import UserNotifications

/// The relay that wakes this device when Gmail says something changed. It is told which device, and a code that stands for
/// the account. Never the address, a sign-in or anything about an email.
struct Relay: Sendable {
    let host: String, key: String
    var session = URLSession(configuration: .ephemeral)

    /// Nil if this build has none.
    static let bundled: Relay? = {
        func setting(_ name: String) -> String? { (Bundle.main.object(forInfoDictionaryKey: name) as? String).flatMap { $0.isEmpty ? nil : $0 } }
        guard let host = setting("NightjarRelayHost"), let key = setting("NightjarRelayKey") else { return nil }
        return Relay(host: host, key: key)
    }()

    func add(_ account: AlertAccount, token: String) async -> Bool { await send("PUT", ["account": account.id, "secret": account.secret, "token": token]) }
    func remove(_ leaving: AlertStorage.Leaving) async -> Bool { await send("DELETE", ["account": leaving.account, "secret": leaving.secret]) }

    private func send(_ method: String, _ body: [String: String]) async -> Bool {
        guard let url = URL(string: "https://\(host)/device") else { return false }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = method
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(body)
        guard let (_, response) = try? await session.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 204
    }
}

/// What iOS has to say about notifications. Tests answer for it.
@MainActor
struct AlertSystem {
    /// Asks the person, the first time. After that, says what they chose.
    var isAllowed: () async -> Bool
    /// Where Apple reaches this device, or nil if it can't be found out now.
    var token: () async -> String?

    /// Asks for whatever this version uses and an earlier one didn't. iOS shows nothing for that. It also asks someone who
    /// has notifications on in the app but was never asked on this device.
    var catchUp: () async -> Void = {}

    /// Not after someone has said no. iOS wouldn't show the question again.
    nonisolated static func shouldAsk(_ status: UNAuthorizationStatus, badge: UNNotificationSetting) -> Bool {
        status == .notDetermined || status == .authorized && badge == .notSupported
    }

    private static let options: UNAuthorizationOptions = [.alert, .sound, .badge]
    static let live = AlertSystem(isAllowed: { (try? await UNUserNotificationCenter.current().requestAuthorization(options: options)) ?? false }, token: { await DeviceToken.shared.get() }, catchUp: {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard shouldAsk(settings.authorizationStatus, badge: settings.badgeSetting) else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: options)
    })
}

/// iOS hands this over through the app delegate, some time after it is asked for.
@MainActor
final class DeviceToken {
    static let shared = DeviceToken()
    private var token: String?
    private var waiting: [CheckedContinuation<String?, Never>] = []
    private var limit: Task<Void, Never>?

    func get() async -> String? {
        if let token { return token }
        return await withCheckedContinuation { found in
            waiting.append(found)
            guard waiting.count == 1 else { return }
            UIApplication.shared.registerForRemoteNotifications()
            // Without a connection iOS says nothing at all.
            limit = Task {
                try? await Task.sleep(for: .seconds(15))
                if !Task.isCancelled { arrived(nil) }
            }
        }
    }

    func arrived(_ data: Data?) {
        limit?.cancel()
        limit = nil
        if let data { token = data.map { String(format: "%02x", $0) }.joined() }
        let answered = waiting
        waiting = []
        answered.forEach { $0.resume(returning: token) }
    }
}

/// Notifications for new email in Primary, on or off for each account.
@MainActor @Observable
final class Alerts {
    enum Problem: Equatable {
        case notAllowed, failed
    }

    private let mail: NewMail, relay: Relay, storage: AlertStorage, system: AlertSystem
    /// The accounts that have them on.
    private(set) var on: Set<String> = []
    /// The account that is being turned on.
    private(set) var turningOn: String?
    var problem: Problem?
    /// Goes up with each try, and when one is given up, so a slow one can tell that it is too late.
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var syncing: Task<Void, Never>?
    @ObservationIgnored private var isSyncWanted = false
    /// Which tabs are on, by account, where Gmail hasn't yet been told.
    @ObservationIgnored private var tabs: [String: [String: Bool]] = [:]

    init(mail: NewMail, relay: Relay, storage: AlertStorage, system: AlertSystem) {
        (self.mail, self.relay, self.storage, self.system) = (mail, relay, storage, system)
        on = Set((storage.accounts() ?? []).map(\.id))
    }

    /// What this build lacks for notifications, to say in Settings. Never the values themselves.
    static var missing: [String] {
        [("the notification server", Relay.bundled == nil), ("the Gmail topic", NewMail.bundled == nil), ("shared storage", AlertStorage.keychain == nil)].filter(\.1).map(\.0)
    }

    /// Nil if this build isn't set up for them, and then Settings says so.
    static func bundled() -> Alerts? {
        guard let mail = NewMail.bundled, let relay = Relay.bundled, let storage = AlertStorage.keychain else { return nil }
        return Alerts(mail: mail, relay: relay, storage: storage, system: .live)
    }

    func isOn(_ address: String) -> Bool { on.contains(address.accountID) || turningOn == address.accountID }

    /// `tabs` is asked for at the end as well, because Gmail may only just have said.
    func turnOn(_ signIn: SavedSignIn, tabs: () -> [String: Bool]?) async {
        let id = signIn.address.accountID
        guard turningOn == nil, !on.contains(id) else { return }
        problem = nil
        turningOn = id
        attempt += 1
        let mine = attempt
        defer { if mine == attempt { turningOn = nil } }
        guard await system.isAllowed() else { return fail(.notAllowed, mine) }
        let secret = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64URL
        let account = AlertAccount(address: signIn.address, refreshToken: signIn.refreshToken, secret: secret, folded: Self.folded([], tabs() ?? [:]))
        guard let token = await system.token(), let history = try? await mail.watch(account) else { return fail(.failed, mine) }
        // Turned off or signed out meanwhile.
        guard mine == attempt else { return }
        guard storage.save(AlertProgress(history: history), of: id), storage.save(account) else {
            _ = storage.remove(account)
            return fail(.failed, mine)
        }
        storage.change(id) { $0 = AlertStanding(watched: .now) }
        let isAdded = await relay.add(account, token: token)
        guard mine == attempt else {
            // It may have reached the relay after the word that this device had left.
            storage.leave(account)
            return await finishLeaving()
        }
        guard isAdded else {
            _ = storage.remove(account)
            return fail(.failed, mine)
        }
        on.insert(id)
        if let tabs = tabs() { await use(tabs: tabs, for: signIn.address) }
    }

    private func fail(_ problem: Problem, _ mine: Int) { if mine == attempt { self.problem = problem } }

    /// Works at once, even offline. The relay hears as soon as it can be reached.
    func turnOff(_ address: String) async {
        forget(address)
        await finishLeaving()
    }

    /// Everything that happens on this device, without waiting for anyone.
    func forget(_ address: String) {
        let id = address.accountID
        if turningOn == id {
            turningOn = nil
            attempt += 1
        }
        on.remove(id)
        tabs[id] = nil
        if let account = storage.account(id) { _ = storage.remove(account) }
        clear { $0[AlertContent.account] as? String == id }
    }

    func finishLeaving() async {
        for leaving in storage.leaving() where await relay.remove(leaving) { storage.hasLeft(leaving) }
    }

    /// Keeps everything up to date whenever the app comes to the front: Apple can move a device, Gmail stops watching after
    /// a week, and an account may have signed in again. Accounts that aren't signed in any more are turned off.
    ///
    /// `signIns` is nil if they can't be read. It is asked each time it matters, because a sign-in can finish during this. If
    /// one is already under way, it goes round again, so nothing that has just changed is missed.
    func sync(_ signIns: @escaping @MainActor () -> [SavedSignIn]?) async {
        isSyncWanted = true
        if let syncing { return await syncing.value }
        let task = Task {
            while isSyncWanted {
                isSyncWanted = false
                await syncOnce(signIns)
            }
            syncing = nil
        }
        syncing = task
        await task.value
    }

    private func syncOnce(_ signIns: @MainActor () -> [SavedSignIn]?) async {
        clear { $0[AlertContent.quiet] != nil }
        await finishLeaving()
        // The Keychain couldn't be read when the app started.
        guard let ids = storage.accounts()?.map(\.id) else { return }
        on.formUnion(ids.filter { $0 != turningOn })
        if !on.isEmpty { await system.catchUp() }
        for id in ids where id != turningOn {
            guard let saved = signIns() else { return }
            guard var account = storage.account(id) else { continue }
            guard let signIn = saved.first(where: { $0.address.isSameAccount(as: account.address) }) else {
                await turnOff(account.address)
                continue
            }
            let isNew = signIn.refreshToken != account.refreshToken, secret = account.secret
            account.refreshToken = signIn.refreshToken
            if isNew { _ = storage.save(account) }
            guard let token = await system.token(), storage.account(id)?.secret == secret else { continue }
            _ = await relay.add(account, token: token)
            guard storage.account(id)?.secret == secret else {
                storage.leave(account)
                await finishLeaving()
                continue
            }
            if let tabs = tabs[id] { await use(tabs: tabs, for: account.address) }
            guard isNew || storage.standing(id).watched < .now - 86_400, let current = storage.account(id), (try? await mail.watch(current)) != nil, storage.account(id)?.secret == secret else { continue }
            storage.change(id) { $0.watched = .now }
        }
    }

    /// Which tabs are turned off in Gmail decides what counts as Primary, and what Gmail need not mention. A tab with no
    /// email says nothing about itself, so what was known about it stands.
    func use(tabs new: [String: Bool], for address: String) async {
        let id = address.accountID
        guard let account = storage.account(id) else { return }
        var next = account
        next.folded = Self.folded(account.folded, new)
        guard next.folded != account.folded else { return tabs[id] = nil }
        // Until Gmail has been told, it is tried again each time the app comes to the front.
        tabs[id] = new
        guard (try? await mail.watch(next)) != nil, var current = storage.account(id), current.secret == account.secret else { return }
        current.folded = next.folded
        if storage.save(current) { tabs[id] = nil }
    }

    private static func folded(_ known: Set<String>, _ tabs: [String: Bool]) -> Set<String> {
        known.subtracting(tabs.filter { !$0.value }.keys).union(tabs.filter(\.value).keys)
    }

    // MARK: On screen

    /// Takes away the notifications for a conversation that has been opened.
    func opened(_ threadID: String) { clear { $0[AlertContent.thread] as? String == threadID } }

    /// What you did in the app comes back from Gmail a moment later, and says only that something changed. For a few seconds
    /// after leaving, the app can still take that away.
    func clearAfterLeaving() async {
        guard !on.isEmpty else { return }
        for _ in 0..<6 where !Task.isCancelled {
            guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            await Self.take { $0[AlertContent.quiet] != nil }
        }
    }

    private func clear(where isDone: @escaping @Sendable ([AnyHashable: Any]) -> Bool) { Task { await Self.take(isDone) } }

    private static func take(_ isDone: @Sendable ([AnyHashable: Any]) -> Bool) async {
        let center = UNUserNotificationCenter.current()
        let shown = await center.deliveredNotifications().map { (identifier: $0.request.identifier, info: $0.request.content.userInfo) }, ids = shown.filter { isDone($0.info) }.map(\.identifier)
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        // Even if nothing went, because someone may have cleared them away themselves.
        try? await center.setBadgeCount(AlertContent.waiting(shown, without: ids))
    }
}

/// What happens to notifications while the app is running.
@MainActor @Observable
final class AlertEvents {
    static let shared = AlertEvents()
    struct Tapped: Equatable { let account: String, thread: String? }
    /// Tapped, and still to be opened.
    var tapped: Tapped?
    /// The account that is open and in front, if any. Its list shows new email by itself.
    @ObservationIgnored weak var inFront: MailStore?
}

extension OrientationLock: UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) { DeviceToken.shared.arrived(token) }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) { DeviceToken.shared.arrived(nil) }

    // Not the `async` versions of these two. They answer iOS from a background thread, and it stops the app for that.

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler show: @escaping (UNNotificationPresentationOptions) -> Void) {
        let info = notification.request.content.userInfo, account = info[AlertContent.account] as? String, isQuiet = info[AlertContent.quiet] != nil
        nonisolated(unsafe) let show = show
        DispatchQueue.main.async { show(Self.presentation(account: account, isQuiet: isQuiet)) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo, account = info[AlertContent.account] as? String, thread = info[AlertContent.thread] as? String
        let isTap = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        nonisolated(unsafe) let done = done
        DispatchQueue.main.async {
            if isTap, let account { AlertEvents.shared.tapped = .init(account: account, thread: thread) }
            done()
        }
    }

    /// Nothing for the account on screen, whose list shows new email by itself.
    static func presentation(account: String?, isQuiet: Bool) -> UNNotificationPresentationOptions {
        if isQuiet { return [.badge] }
        guard let front = AlertEvents.shared.inFront, front.address.accountID == account else { return [.banner, .list, .sound, .badge] }
        Task { await front.refresh() }
        return [.badge]
    }
}
