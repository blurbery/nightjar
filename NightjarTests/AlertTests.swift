import Foundation
import Synchronization
import Testing
import UserNotifications
@testable import Nightjar

/// Here because these share its fake server, and must run one at a time.
/// Notifications: what is new in Primary, turning them on and off, and what they say.
extension GmailServiceTests {
    private static let clientID = "123-abc.apps.googleusercontent.com"
    private var account: AlertAccount { AlertAccount(address: "me@example.com", refreshToken: "r1", secret: String(repeating: "s", count: 43)) }
    private func memory() -> AlertStorage { AlertStorage(items: MemoryStorage().items) }
    private func ready(_ account: AlertAccount, history: String = "10", watched: Date = .now, shown: [String] = []) -> AlertStorage {
        let storage = memory()
        _ = storage.save(account)
        storage.save(AlertProgress(history: history, shown: shown), of: account.id)
        storage.change(account.id) { $0.watched = watched }
        return storage
    }

    private typealias Reply = FakeServer.Reply
    private static func message(_ id: String, _ labels: [String] = ["INBOX", "UNREAD", "CATEGORY_PERSONAL"], from: String = "\\\"Maya Fernandes\\\" <maya@example.com>", subject: String = "Dinner") -> String {
        "{\"id\":\"\(id)\",\"threadId\":\"t-\(id)\",\"labelIds\":[\(labels.map { "\"\($0)\"" }.joined(separator: ","))],\"payload\":{\"headers\":[{\"name\":\"From\",\"value\":\"\(from)\"},{\"name\":\"Subject\",\"value\":\"\(subject)\"}]}}"
    }
    private static func added(_ ids: String..., labels: [String] = ["INBOX", "UNREAD", "CATEGORY_PERSONAL"], to history: String = "20") -> Reply {
        let names = labels.map { "\"\($0)\"" }.joined(separator: ",")
        return Reply(body: "{\"historyId\":\"\(history)\",\"history\":[{\"messagesAdded\":[\(ids.map { "{\"message\":{\"id\":\"\($0)\",\"labelIds\":[\(names)]}}" }.joined(separator: ","))]}]}")
    }

    private func mail(_ storage: AlertStorage, _ answer: @escaping @Sendable (String, FakeServer.Call) -> Reply) -> NewMail {
        NewMail(clientID: Self.clientID, topic: "projects/p/topics/t", storage: storage, session: FakeServer.session { call in
            if call.url.path() == "/token" { return Reply(body: "{\"access_token\":\"a\",\"expires_in\":3600}") }
            return answer(call.url.path().contains("/messages/") ? "messages" : call.url.lastPathComponent, call)
        }, patience: .milliseconds(1))
    }

    @Test func tellsWhoItIsFromAndTheSubject() async {
        let storage = ready(account), mail = mail(storage) { path, _ in path == "history" ? Self.added("a") : Reply(body: Self.message("a")) }
        let news = await mail.check(account.id, hint: "20")
        #expect(news == News(emails: [NewEmail(id: "a", threadID: "t-a", sender: "Maya Fernandes", subject: "Dinner")]))
        #expect(storage.progress(account.id)?.history == "20" && storage.progress(account.id)?.shown == ["a"])
        // Only what is needed, and nothing that could mark it read.
        let asked = FakeServer.calls.filter { $0.url.path().contains("/messages/") }
        #expect(asked.count == 1 && asked[0].method == "GET" && asked[0].url.query()?.contains("format=metadata") == true)
        #expect(FakeServer.calls.allSatisfy { ["gmail.googleapis.com", "oauth2.googleapis.com"].contains($0.url.host() ?? "") })
        // The same email again, such as from a nudge that arrived twice.
        #expect(await mail.check(account.id, hint: "20").emails.isEmpty)
    }

    /// The notification and the list have to agree about what is in Primary.
    @Test func newInPrimaryIsWhatTheListShows() {
        let labels = ["INBOX", "SPAM", "TRASH", "CATEGORY_PERSONAL"] + GmailLabel.otherCategories.sorted()
        for folded in [[], ["CATEGORY_UPDATES"], GmailLabel.otherCategories] as [Set<String>] {
            for bits in 0..<(1 << labels.count) {
                let some = Set(labels.enumerated().filter { bits & (1 << $0.offset) != 0 }.map(\.element)).union(["UNREAD"])
                #expect(NewMail.isNew(some, folded: folded) == Mailbox.primary.contains(MessageRef(id: "a", labels: some), folded: folded), "\(some) \(folded)")
            }
        }
        #expect(!NewMail.isNew(["INBOX"], folded: []) && !NewMail.isNew(["INBOX", "UNREAD", "SENT"], folded: []))
    }

    @Test func saysNothingAboutOtherTabs() async {
        let mail = mail(ready(account)) { path, _ in path == "history" ? Self.added("a", labels: ["INBOX", "UNREAD", "CATEGORY_PROMOTIONS"]) : Reply(status: 500) }
        #expect(await mail.check(account.id, hint: nil) == News())
    }

    @Test func includesATabThatIsTurnedOff() async {
        var account = account
        account.folded = ["CATEGORY_UPDATES"]
        let labels = ["INBOX", "UNREAD", "CATEGORY_UPDATES"]
        let mail = mail(ready(account)) { path, _ in path == "history" ? Self.added("a", labels: labels) : Reply(body: Self.message("a", labels)) }
        #expect(await mail.check(account.id, hint: nil).emails.count == 1)
    }

    @Test func skipsOneThatHasBeenReadOrDeletedSince() async {
        let mail = mail(ready(account)) { path, call in
            path == "history" ? Self.added("a", "b") : call.url.path().hasSuffix("/a") ? Reply(body: Self.message("a", ["INBOX"])) : Reply(status: 404)
        }
        #expect(await mail.check(account.id, hint: nil) == News())
    }

    @Test func noticesWhatWasReadElsewhere() async {
        let mail = mail(ready(account)) { _, _ in
            Reply(body: """
            {"historyId":"30","history":[{"labelsRemoved":[{"message":{"id":"a"},"labelIds":["UNREAD"]},{"message":{"id":"b"},"labelIds":["INBOX"]},{"message":{"id":"c"},"labelIds":["STARRED"]},{"message":{"id":"d"},"labelIds":["UNREAD"]}]},
            {"messagesDeleted":[{"message":{"id":"e"}}]},{"labelsAdded":[{"message":{"id":"d"},"labelIds":["UNREAD"]}]}]}
            """)
        }
        #expect(await mail.check(account.id, hint: nil) == News(gone: ["a", "b", "e"]))
    }

    /// Gmail's signal can arrive before its own list of changes has the email.
    @Test func waitsForGmailToCatchUp() async {
        let tries = Mutex(0)
        let mail = mail(ready(account)) { path, _ in
            guard path == "history" else { return Reply(body: Self.message("a")) }
            return tries.withLock { $0 += 1; return $0 } < 3 ? Reply(body: "{\"historyId\":\"15\"}") : Self.added("a")
        }
        #expect(await mail.check(account.id, hint: "20").emails.count == 1)
    }

    @Test func aFailureLosesNothing() async {
        let isDown = Mutex(true), storage = ready(account)
        let mail = mail(storage) { path, _ in path == "history" ? Self.added("a") : isDown.withLock { $0 } ? Reply(status: 503) : Reply(body: Self.message("a")) }
        #expect(await mail.check(account.id, hint: nil).state == .unsure)
        #expect(storage.progress(account.id)?.history == "10")
        isDown.withLock { $0 = false }
        #expect(await mail.check(account.id, hint: nil).emails.map(\.id) == ["a"])
    }

    @Test func startsAfreshWhenItWasTooLongAgo() async {
        let storage = ready(account)
        let mail = mail(storage) { path, _ in path == "history" ? Reply(status: 404) : Reply(body: "{\"historyId\":\"900\"}") }
        #expect(await mail.check(account.id, hint: nil).state == .unsure)
        #expect(storage.progress(account.id)?.history == "900")
    }

    @Test func saysOnceThatTheSignInHasEnded() async {
        let storage = ready(account)
        let mail = NewMail(clientID: Self.clientID, topic: "t", storage: storage, session: FakeServer.session { _ in Reply(status: 400) }, patience: .milliseconds(1))
        #expect(await mail.check(account.id, hint: nil).state == .ended(isNew: true))
        #expect(await mail.check(account.id, hint: nil).state == .ended(isNew: false))
    }

    @Test func twoNudgesAtOnceShowAnEmailOnce() async {
        let mail = mail(ready(account)) { path, _ in path == "history" ? Self.added("a") : Reply(body: Self.message("a"), delay: 0.05) }
        async let first = mail.check(account.id, hint: nil), second = mail.check(account.id, hint: nil)
        #expect(await first.emails.count + second.emails.count == 1)
    }

    /// Gmail stops saying anything after a week.
    @Test func goesOnWatching() async {
        let storage = ready(account, watched: .now - 90_000), mail = mail(storage) { path, _ in Reply(body: "{\"historyId\":\"20\"}") }
        _ = await mail.check(account.id, hint: nil)
        let watch = FakeServer.calls.first { $0.url.path().hasSuffix("/watch") }
        #expect(watch?.body.contains("CATEGORY_PROMOTIONS") == true && watch?.body.contains("CATEGORY_PERSONAL") == false)
        #expect(storage.standing(account.id).watched > .now - 60)
    }

    /// Reading one elsewhere can be in an earlier answer than the new email is.
    @Test func whatWasReadIsntForgottenWhileWaiting() async {
        let mail = mail(ready(account)) { path, call in
            guard path == "history" else { return Reply(body: Self.message("a")) }
            let isAll = call.url.query()?.contains("startHistoryId=10") == true
            let read = "{\"labelsRemoved\":[{\"message\":{\"id\":\"old\"},\"labelIds\":[\"UNREAD\"]}]}"
            guard FakeServer.calls.filter({ $0.url.path().hasSuffix("/history") }).count > 1 else { return Reply(body: "{\"historyId\":\"15\",\"history\":[\(read)]}") }
            let new = Self.added("a").body.replacing("\"history\":[", with: "\"history\":[" + (isAll ? read + "," : ""))
            return Reply(body: new)
        }
        let news = await mail.check(account.id, hint: "20")
        #expect(news.emails.map(\.id) == ["a"] && news.gone == ["old"])
    }

    @Test func readsEveryPage() async {
        let mail = mail(ready(account)) { path, call in
            guard path == "history" else { return Reply(body: Self.message(call.url.lastPathComponent)) }
            return call.url.query()?.contains("pageToken=p2") == true ? Self.added("b") : Reply(body: Self.added("a").body.replacing("{\"historyId\"", with: "{\"nextPageToken\":\"p2\",\"historyId\""))
        }
        #expect(await mail.check(account.id, hint: nil).emails.map(\.id) == ["a", "b"])
    }

    /// iOS stops waiting after half a minute. What wasn't shown has to be there next time.
    @Test func beingStoppedLosesNothing() async {
        let storage = ready(account), id = account.id
        let mail = mail(storage) { path, _ in path == "history" ? Self.added("a") : Reply(body: Self.message("a"), delay: 0.2) }
        let work = Task { await mail.check(id, hint: nil) }
        try? await Task.sleep(for: .milliseconds(80))
        work.cancel()
        #expect(await work.value.emails.isEmpty && storage.progress(id)?.history == "10")
        #expect(await mail.check(id, hint: nil).emails.count == 1)
    }

    /// Turned off and on again while Gmail was answering, so the answer belongs to the time before.
    @Test func aLateAnswerDoesntTouchANewStart() async {
        let storage = ready(account), old = account
        let mail = mail(storage) { path, _ in
            if path == "history" {
                _ = storage.remove(old)
                storage.save(AlertProgress(history: "50"), of: old.id)
                _ = storage.save(AlertAccount(address: old.address, refreshToken: "r1", secret: "new"))
            }
            return path == "history" ? Self.added("a") : Reply(body: Self.message("a"))
        }
        #expect(await mail.check(old.id, hint: nil) == News())
        #expect(storage.progress(old.id)?.history == "50")
    }

    @Test func aNewSignInDuringACheckIsUsed() async {
        let storage = ready(account), account = account
        let mail = NewMail(clientID: Self.clientID, topic: "t", storage: storage, session: FakeServer.session { call in
            if call.url.path() == "/token" {
                guard call.body.contains("refresh_token=r1") else { return Reply(body: "{\"access_token\":\"a\",\"expires_in\":3600}") }
                var next = account
                next.refreshToken = "r2"
                _ = storage.save(next)
                return Reply(status: 400)
            }
            return call.url.path().hasSuffix("/history") ? Self.added("a") : Reply(body: Self.message("a"))
        }, patience: .milliseconds(1))
        #expect(await mail.check(account.id, hint: nil).emails.count == 1)
        #expect(storage.standing(account.id).ended == nil)
    }

    @Test func triesAgainOnlyWhenItCouldHelp() async {
        for (first, count) in [(Reply(status: 503), 2), (Reply(status: 429), 2), (Reply(error: .networkConnectionLost), 2), (Reply(status: 403, body: "rateLimitExceeded"), 2), (Reply(status: 403, body: "insufficientPermissions"), 1)] {
            let tries = Mutex(0)
            let mail = mail(ready(account)) { path, _ in path != "history" ? Reply(body: Self.message("a")) : tries.withLock { $0 += 1; return $0 } == 1 ? first : Self.added("a") }
            #expect(await mail.check(account.id, hint: nil).emails.count == count - 1)
            #expect(tries.withLock { $0 } == count)
        }
    }

    // MARK: Words

    @Test func notificationsUseTheNameOfTheInstalledApp() {
        let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        #expect(installed?.isEmpty == false && AppIdentity.name == installed)
        // What a relay from before the rename sends, and what one sends now.
        for title in ["Opal Mail", "Mail"] {
            let content = UNMutableNotificationContent()
            content.title = title
            AlertContent.useInstalledName(content)
            #expect(content.title == installed)
        }
        let ended = UNMutableNotificationContent()
        AlertContent.sayEnded(ended, account)
        #expect(ended.body.contains("before \(AppIdentity.name) can tell you"))
    }

    @Test func whatANotificationSays() {
        let content = UNMutableNotificationContent(), new = NewEmail(id: "a", threadID: "t", sender: "Maya", subject: "Dinner")
        AlertContent.fill(content, with: new, in: account, showsAddress: false)
        #expect(content.title == "Maya" && content.subtitle.isEmpty && content.body == "Dinner" && content.sound != nil)
        AlertContent.fill(content, with: new, in: account, showsAddress: true)
        #expect(content.subtitle == "me@example.com")
        AlertContent.makeQuiet(content)
        #expect(content.title.isEmpty && content.subtitle.isEmpty && content.sound == nil && content.interruptionLevel == .passive)
        let shown: [(identifier: String, info: [AnyHashable: Any])] = [("1", content.userInfo), ("2", [AlertContent.account: account.id, AlertContent.email: "a"]), ("3", [AlertContent.account: account.id, AlertContent.email: "b"]), ("4", [:]), ("5", [AlertContent.account: "other", AlertContent.email: "a"])]
        #expect(AlertContent.outdated(shown, gone: ["a"], in: account.id) == ["1", "2"])
    }

    @Test func theNumberIsHowManyEmailsAreWaiting() {
        let shown: [(identifier: String, info: [AnyHashable: Any])] = [("1", [AlertContent.email: "a"]), ("2", [AlertContent.email: "b"]), ("3", [AlertContent.quiet: true]), ("4", [AlertContent.account: "x"]), ("5", [AlertContent.email: "b"])]
        #expect(AlertContent.waiting(shown, without: []) == 2)
        #expect(AlertContent.waiting(shown, without: ["1", "3"]) == 1)
        #expect(AlertContent.waiting([], without: []) == 0)
    }

    // MARK: On and off

    @MainActor private func alerts(_ storage: AlertStorage, isAllowed: Bool = true, token: String? = "abc", relay status: @escaping @Sendable () -> Int = { 204 }) -> Alerts {
        let session = FakeServer.session { call in
            if call.url.host() == "relay.example.com" { return Reply(status: status()) }
            return Reply(body: call.url.path() == "/token" ? "{\"access_token\":\"a\",\"expires_in\":3600}" : "{\"historyId\":\"5\"}")
        }
        return Alerts(mail: NewMail(clientID: Self.clientID, topic: "t", storage: storage, session: session, patience: .milliseconds(1)),
                      relay: Relay(host: "relay.example.com", key: "k", session: session), storage: storage, system: AlertSystem(isAllowed: { isAllowed }, token: { token }))
    }
    private var signIn: SavedSignIn { SavedSignIn(refreshToken: "r1", address: "Me@example.com") }

    @MainActor @Test func turningOnAndOff() async {
        let storage = memory(), alerts = alerts(storage)
        await alerts.turnOn(signIn) { ["CATEGORY_UPDATES": true, "CATEGORY_SOCIAL": false] }
        #expect(alerts.isOn("me@example.com") && alerts.problem == nil && alerts.turningOn == nil)
        #expect(storage.account(account.id)?.folded == ["CATEGORY_UPDATES"] && storage.progress(account.id)?.history == "5")
        // The relay never learns the address or the sign-in.
        let told = FakeServer.calls.filter { $0.url.host() == "relay.example.com" }
        #expect(told.count == 1 && !told[0].body.lowercased().contains("example.com") && !told[0].body.contains("r1") && told[0].body.contains(account.id))
        await alerts.turnOff("me@example.com")
        #expect(!alerts.isOn("me@example.com") && storage.accounts() == [] && storage.progress(account.id) == nil && storage.leaving() == [])
        #expect(FakeServer.calls.last?.method == "DELETE")
    }

    @MainActor @Test func notAllowedOrNotWorkingLeavesItOff() async {
        for (isAllowed, token, status, problem) in [(false, "abc", 204, Alerts.Problem.notAllowed), (true, nil, 204, .failed), (true, "abc", 500, .failed)] as [(Bool, String?, Int, Alerts.Problem)] {
            let storage = memory(), alerts = alerts(storage, isAllowed: isAllowed, token: token, relay: { status })
            await alerts.turnOn(signIn) { nil }
            #expect(alerts.problem == problem && !alerts.isOn("me@example.com") && storage.accounts() == [])
        }
    }

    /// The switch is kept in the Keychain and iOS keeps its own answer, so one can be there without the other.
    @Test func permissionIsAskedForAgainOnlyIfItNeverWas() {
        #expect(AlertSystem.shouldAsk(.notDetermined, badge: .notSupported))
        #expect(AlertSystem.shouldAsk(.authorized, badge: .notSupported))
        #expect(!AlertSystem.shouldAsk(.authorized, badge: .enabled) && !AlertSystem.shouldAsk(.authorized, badge: .disabled))
        #expect(!AlertSystem.shouldAsk(.denied, badge: .notSupported))
    }

    @MainActor @Test func settingsSayWhyThereIsNoSwitch() {
        #expect(AlertSettings.whyNot(isSample: true, missing: [])?.contains("Sign in with your own account") == true)
        let note = AlertSettings.whyNot(isSample: false, missing: ["the notification server"])
        #expect(note?.contains("isn't set up for notifications") == true && note?.contains("missing the notification server") == true)
        #expect(AlertSettings.whyNot(isSample: false, missing: [])?.contains("missing") == false)
    }

    /// Signing in again finishes just after the app has come to the front, which had already started this with the old one.
    @MainActor @Test func aSignInDuringASyncIsntMissed() async {
        let storage = ready(account), alerts = alerts(storage), saved = Mutex("r1")
        let read: @MainActor () -> [SavedSignIn]? = { [SavedSignIn(refreshToken: saved.withLock { $0 }, address: "me@example.com")] }
        let first = Task { await alerts.sync(read) }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(1))
        saved.withLock { $0 = "r2" }
        await alerts.sync(read)
        await first.value
        #expect(storage.account(account.id)?.refreshToken == "r2")
    }

    /// The relay may hear that the device has come after hearing that it has gone.
    @MainActor @Test func turningOffWhileTurningOn() async {
        let storage = memory(), session = FakeServer.session { call in
            if call.url.host() == "relay.example.com" { return Reply(status: 204, delay: call.method == "PUT" ? 0.15 : 0) }
            return Reply(body: call.url.path() == "/token" ? "{\"access_token\":\"a\",\"expires_in\":3600}" : "{\"historyId\":\"5\"}")
        }
        let alerts = Alerts(mail: NewMail(clientID: Self.clientID, topic: "t", storage: storage, session: session), relay: Relay(host: "relay.example.com", key: "k", session: session), storage: storage, system: AlertSystem(isAllowed: { true }, token: { "abc" }))
        let on = Task { await alerts.turnOn(signIn) { nil } }
        while !FakeServer.calls.contains(where: { $0.method == "PUT" }) { try? await Task.sleep(for: .milliseconds(2)) }
        await alerts.turnOff("me@example.com")
        await on.value
        #expect(!alerts.isOn("me@example.com") && storage.accounts() == [] && storage.leaving() == [])
        #expect(FakeServer.calls.last?.method == "DELETE")
    }

    /// With no email in a tab there is no telling whether it is on, so what was known before stands.
    @MainActor @Test func aTabWithNoEmailStaysAsItWas() async {
        var known = account
        known.folded = ["CATEGORY_UPDATES"]
        let storage = ready(known), alerts = alerts(storage)
        await alerts.use(tabs: ["CATEGORY_SOCIAL": false], for: "me@example.com")
        #expect(storage.account(account.id)?.folded == ["CATEGORY_UPDATES"])
        await alerts.use(tabs: ["CATEGORY_UPDATES": false, "CATEGORY_FORUMS": true], for: "me@example.com")
        #expect(storage.account(account.id)?.folded == ["CATEGORY_FORUMS"])
    }

    @MainActor @Test func tabsAreToldAgainAfterAFailure() async {
        let storage = ready(account), isDown = Mutex(true), session = FakeServer.session { call in
            if call.url.host() == "relay.example.com" { return Reply(status: 204) }
            if call.url.path() == "/token" { return Reply(body: "{\"access_token\":\"a\",\"expires_in\":3600}") }
            return isDown.withLock { $0 } ? Reply(status: 404) : Reply(body: "{\"historyId\":\"5\"}")
        }
        let alerts = Alerts(mail: NewMail(clientID: Self.clientID, topic: "t", storage: storage, session: session, patience: .milliseconds(1)), relay: Relay(host: "relay.example.com", key: "k", session: session), storage: storage, system: AlertSystem(isAllowed: { true }, token: { "abc" }))
        await alerts.use(tabs: ["CATEGORY_UPDATES": true], for: "me@example.com")
        #expect(storage.account(account.id)?.folded == [])
        isDown.withLock { $0 = false }
        await alerts.sync { [signIn] }
        #expect(storage.account(account.id)?.folded == ["CATEGORY_UPDATES"])
    }

    /// Turned off without a connection. This device goes quiet at once, and the relay hears later.
    @MainActor @Test func turningOffOffline() async {
        let storage = ready(account), status = Mutex(500), alerts = alerts(storage, relay: { status.withLock { $0 } })
        await alerts.turnOff("me@example.com")
        #expect(!alerts.isOn("me@example.com") && storage.leaving().count == 1)
        status.withLock { $0 = 204 }
        await alerts.sync { [signIn] }
        #expect(storage.leaving() == [] && !alerts.isOn("me@example.com"))
    }

    @MainActor @Test func aNewSignInIsPassedOn() async {
        let storage = ready(account), alerts = alerts(storage)
        await alerts.sync { [SavedSignIn(refreshToken: "r2", address: "me@example.com")] }
        #expect(storage.account(account.id)?.refreshToken == "r2" && storage.progress(account.id)?.history == "10")
    }

    @MainActor @Test func anAccountThatSignedOutIsTurnedOff() async {
        let storage = ready(account), alerts = alerts(storage)
        #expect(alerts.isOn("me@example.com"))
        await alerts.sync { [] }
        #expect(!alerts.isOn("me@example.com") && storage.accounts() == [])
    }

    @MainActor @Test func signingOutTurnsThemOff() async throws {
        let storage = ready(account), saved = SavedSignIn(refreshToken: "r1", address: "me@example.com"), alerts = alerts(storage)
        let session = Session(config: GoogleConfig(clientID: Self.clientID), storage: MemoryStorage(saved).storage, network: FakeServer.session { _ in .init() }, alerts: alerts)
        #expect(session.offersAlerts)
        await session.signOut()
        #expect(storage.accounts() == [])
    }

    /// The sign-in has to go from the device at once, however long the relay takes.
    @MainActor @Test func signingOutDoesntWaitForTheRelay() async {
        let storage = ready(account), keychain = MemoryStorage(SavedSignIn(refreshToken: "r1", address: "me@example.com"))
        let slow = FakeServer.session { _ in Reply(status: 204, delay: 2) }
        let alerts = Alerts(mail: NewMail(clientID: Self.clientID, topic: "t", storage: storage, session: slow), relay: Relay(host: "relay.example.com", key: "k", session: slow), storage: storage, system: AlertSystem(isAllowed: { true }, token: { "abc" }))
        let session = Session(config: GoogleConfig(clientID: Self.clientID), storage: keychain.storage, network: FakeServer.session { _ in .init() }, alerts: alerts), clock = ContinuousClock(), start = clock.now
        await session.signOut()
        #expect(keychain.all.isEmpty && !session.isSigningOut && clock.now - start < .seconds(1))
        #expect(storage.accounts() == [] && storage.leaving().count == 1)
    }

    /// Not being able to read the sign-ins, such as before the device is first unlocked, isn't being signed out.
    @MainActor @Test func unreadableSignInsChangeNothing() async {
        let storage = ready(account), keychain = MemoryStorage(SavedSignIn(refreshToken: "r1", address: "me@example.com")), alerts = alerts(storage)
        keychain.setReadable(false)
        let session = Session(config: GoogleConfig(clientID: Self.clientID), storage: keychain.storage, network: FakeServer.session { _ in .init() }, alerts: alerts)
        await session.syncAlerts()
        #expect(alerts.isOn("me@example.com"))
    }

    @MainActor @Test func nothingIsAnnouncedForTheAccountOnScreen() async {
        let store = MailStore(service: SampleMailService(), address: "Me@example.com"), before = AlertEvents.shared.inFront
        defer { AlertEvents.shared.inFront = before }
        AlertEvents.shared.inFront = store
        #expect(OrientationLock.presentation(account: account.id, isQuiet: false) == [.badge])
        #expect(OrientationLock.presentation(account: "other@example.com".accountID, isQuiet: false) == [.banner, .list, .sound, .badge])
        AlertEvents.shared.inFront = nil
        #expect(OrientationLock.presentation(account: account.id, isQuiet: false) == [.banner, .list, .sound, .badge])
        #expect(OrientationLock.presentation(account: nil, isQuiet: true) == [.badge])
    }

    // MARK: Tapping one

    @MainActor @Test func tappingOpensTheConversation() async throws {
        let store = MailStore(service: SampleMailService(), address: "you@example.com")
        await store.start()
        let thread = try #require(store.threads.last)
        store.isShowingSettings = true
        await store.openAlerted(thread.id)
        #expect(store.openThread?.id == thread.id && !store.isShowingSettings)
    }

    /// A reply that the list doesn't know about yet has to be there when its notification is tapped.
    @MainActor @Test func tappingShowsTheNewestReply() async throws {
        let store = MailStore(service: SampleMailService(), address: "you@example.com")
        await store.start()
        var fresh = try #require(store.threads.first)
        fresh.messages.append(MessageRef(id: "reply", labels: [GmailLabel.inbox, GmailLabel.unread]))
        store.open(fresh, isFresh: true)
        #expect(store.openThread?.messages.contains { $0.id == "reply" } == true)
    }

    @MainActor @Test func tappingNeverPutsAwayWhatIsBeingWritten() async throws {
        let store = MailStore(service: SampleMailService(), address: "you@example.com")
        await store.start()
        store.draft = Draft(body: "Half an email")
        await store.openAlerted(try #require(store.threads.first).id)
        #expect(store.openThread == nil && store.draft?.body == "Half an email")
    }
}
