import Foundation
import Synchronization
import Testing
@testable import OpalMail

/// Google with several people. Everyone's access token is their address, so each request says whose it is.
private final class ManyAccounts: Sendable {
    struct State {
        var isOffline = false, modifyDelay: TimeInterval = 0, listDelay: [String: TimeInterval] = [:], renewDelay: TimeInterval = 0
        /// What a renewal hands out in place of the old sign-in.
        var rotated: String?
        var modified: [String] = [], revoked: [String] = [], listed: [String] = []
    }
    let state = Mutex(State())
    func set(_ work: @Sendable (inout State) -> Void) { state.withLock { work(&$0) } }
    var modified: [String] { state.withLock { $0.modified } }
    var revoked: [String] { state.withLock { $0.revoked } }
    var listed: [String] { state.withLock { $0.listed } }

    /// "code=b" and "refresh_token=b-1" are both b@example.com.
    private static func person(_ body: String) -> String? {
        body.split(separator: "&").first { $0.hasPrefix("code=") || $0.hasPrefix("refresh_token=") }?.split(separator: "=").last?.split(separator: "-").first.map { "\($0)@example.com" }
    }

    func network(scope: String = GoogleConfig.scope) -> URLSession {
        FakeServer.session { [self] call in
            let path = call.url.path(), who = call.authorization?.replacing("Bearer ", with: "") ?? "", me = who.prefix(1)
            return state.withLock { state in
                if path == "/revoke" { state.revoked.append(call.body); return .init() }
                if state.isOffline { return .init(error: .notConnectedToInternet) }
                if path == "/token" {
                    guard let person = Self.person(call.body), person != "nobody@example.com" else { return .init(status: 400) }
                    let isNew = call.body.contains("authorization_code"), refresh = isNew ? "\(person.prefix(1))-new" : state.rotated
                    return .init(body: "{\"access_token\":\"\(person)\",\"expires_in\":3600,\(refresh.map { "\"refresh_token\":\"\($0)\"," } ?? "")\"scope\":\"\(scope)\"}", delay: isNew ? 0 : state.renewDelay)
                }
                if path.hasSuffix("/profile") { return .init(body: "{\"emailAddress\":\"\(who)\"}") }
                if path.hasSuffix("/batchModify") { state.modified.append("\(who) \(call.body.contains("\"m\(me)\""))"); return .init(delay: state.modifyDelay) }
                if path.hasSuffix("/threads") { state.listed.append(who); return .init(body: "{\"threads\":[{\"id\":\"\(me)\",\"historyId\":\"1\"}]}", delay: state.listDelay[who] ?? 0) }
                if path.hasSuffix("/messages"), call.url.query()?.contains("maxResults=40") == true { state.listed.append(who); return .init(body: "{\"messages\":[{\"id\":\"m\(me)\",\"threadId\":\"\(me)\"}]}", delay: state.listDelay[who] ?? 0) }
                if path.hasSuffix("/threads/\(me)") { return .init(body: "{\"id\":\"\(me)\",\"messages\":[{\"id\":\"m\(me)\",\"labelIds\":[\"INBOX\",\"CATEGORY_PERSONAL\"]}]}") }
                if path.hasSuffix("/labels") { return .init(body: "{\"labels\":[{\"id\":\"L\",\"name\":\"\(me)\",\"type\":\"user\"}]}") }
                return .init()
            }
        }
    }
}

private func kept(_ letter: String) -> SavedSignIn { SavedSignIn(refreshToken: "\(letter)-1", address: "\(letter)@example.com") }

/// In the same suite as the others that stand in for Google, so they take turns.
extension GmailServiceTests {
    private var client: GoogleConfig { GoogleConfig(clientID: "123-abc.apps.googleusercontent.com")! }
    @MainActor private func session(_ saved: MemoryStorage, _ google: ManyAccounts = ManyAccounts(), scope: String = GoogleConfig.scope, _ defaults: UserDefaults? = nil, unfinished: UnfinishedEmail? = nil, patience: Duration = .seconds(3)) -> Session {
        Session(config: client, storage: saved.storage, network: google.network(scope: scope), settings: AppSettings(defaults: defaults), unfinished: unfinished, patience: patience)
    }
    @MainActor private func add(_ letter: String, to session: Session) async throws { try await session.finish(SignInRequest(config: client), code: letter) }
    @MainActor private func loaded(_ session: Session) async throws -> MailStore {
        let store = try #require(session.store)
        await store.start()
        await store.settle()
        return store
    }
    private func withDefaults(_ work: @MainActor (UserDefaults) async throws -> Void) async throws {
        let name = "account-tests-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: name) }
        try await work(try #require(UserDefaults(suiteName: name)))
    }

    // MARK: Keeping sign-ins

    @Test @MainActor func theOneSignInOfEarlierVersionsCarriesOver() async throws {
        let saved = MemoryStorage(kept("a")), session = session(saved)
        #expect(session.accounts == ["a@example.com"] && session.store?.address == "a@example.com")
        try await add("b", to: session)
        #expect(session.accounts == ["a@example.com", "b@example.com"])
        // It never moves, so there is no moment when it could be lost.
        #expect(saved.names.contains("sign-in") && saved.all == [kept("a"), SavedSignIn(refreshToken: "b-new", address: "b@example.com")])
        // Renewing it stays in the same place, however the address is written.
        #expect(saved.storage.save(SavedSignIn(refreshToken: "a-2", address: "A@example.com")))
        #expect(saved.all.map(\.refreshToken) == ["a-2", "b-new"])
    }

    @Test @MainActor func anAccountThatCannotBeSavedChangesNothing() async throws {
        let saved = MemoryStorage(kept("a")), session = session(saved), store = session.store
        saved.setWritable(false)
        await #expect(throws: MailError.badResponse) { try await add("b", to: session) }
        await #expect(throws: MailError.badResponse) { try await add("a", to: session) }
        #expect(session.store === store && session.accounts == ["a@example.com"] && saved.all == [kept("a")])
        // Refused by Google.
        await #expect(throws: MailError.signInRejected) { try await add("nobody", to: session) }
        // Closing Google's page never gets as far as a code.
        _ = session.beginAttempt()
        #expect(session.store === store && session.accounts == ["a@example.com"] && saved.all == [kept("a")])
        saved.setWritable(true)
        try await add("b", to: session)
        #expect(session.accounts.count == 2)
    }

    @Test @MainActor func theLastAccountUsedOpensAtLaunch() async throws {
        let saved = MemoryStorage(kept("a"), kept("b"), kept("c"))
        #expect(session(saved).store?.address == "a@example.com")
        await session(saved).open("b@example.com")
        let again = session(saved)
        #expect(again.store?.address == "b@example.com" && again.accounts == ["a@example.com", "b@example.com", "c@example.com"])
        // Nothing known about it.
        saved.storage.setLastUsed("gone@example.com")
        #expect(session(saved).store?.address == "a@example.com")
    }

    /// Google rarely changes a sign-in when renewing it. When it does, the old one stops working.
    @Test @MainActor func aRenewalOnItsWayIsKeptAfterSwitchingButNotAfterSigningOut() async throws {
        for signsOut in [false, true] {
            let saved = MemoryStorage(kept("a"), kept("b")), google = ManyAccounts()
            google.set { $0.rotated = "a-2"; $0.renewDelay = 0.3 }
            let session = session(saved, google), old = try #require(session.store)
            let loading = Task { await old.start() }
            try await Task.sleep(for: .milliseconds(100))
            await session.open("b@example.com")
            google.set { $0.rotated = nil }
            #expect(session.store?.address == "b@example.com" && saved.saved == kept("a"))
            if signsOut { #expect(saved.storage.delete("a@example.com")) }
            await loading.value
            try await Task.sleep(for: .milliseconds(500))
            #expect(saved.all.first { $0.address == "a@example.com" }?.refreshToken == (signsOut ? nil : "a-2"))
        }
    }

    // MARK: Adding

    @Test @MainActor func addingOpensTheNewOneAndKeepsTheOthers() async throws {
        let saved = MemoryStorage(kept("a")), google = ManyAccounts(), session = session(saved, google), old = try await loaded(session)
        // Google has to offer a choice, or it could go on with the account it knows.
        func prompt(_ request: SignInRequest) -> String? { URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "prompt" }?.value }
        #expect(prompt(session.request(client, as: nil)) == "select_account consent" && prompt(session.request(client, as: "a@example.com")) == "consent")
        try await add("b", to: session)
        let new = try await loaded(session)
        #expect(new !== old && new.address == "b@example.com" && new.threads.map(\.id) == ["b"] && new.labels.map(\.name) == ["b"])
        #expect(saved.storage.lastUsed() == "b@example.com" && saved.all.first == kept("a") && google.revoked.isEmpty)
    }

    @Test @MainActor func addingOneThatIsThereRenewsItAndOpensIt() async throws {
        let saved = MemoryStorage(kept("a"), kept("b")), session = session(saved), first = try #require(session.store)
        // Open already, so your place is kept.
        try await add("a", to: session)
        #expect(session.store === first && session.accounts.count == 2 && saved.all.map(\.refreshToken) == ["a-new", "b-1"])
        try await add("b", to: session)
        #expect(session.store?.address == "b@example.com" && session.accounts == ["a@example.com", "b@example.com"] && saved.all.map(\.refreshToken) == ["a-new", "b-new"])
        #expect(saved.names.filter { $0 != "current" }.count == 2)
    }

    /// What Google granted just now is what counts, whatever was allowed before.
    @Test(arguments: [true, false]) @MainActor func signingInAgainToAnotherAccountUpdatesItsRules(isGranted: Bool) async throws {
        try await withDefaults { defaults in
            AppSettings(defaults: defaults, account: "b@example.com").allowsRules = !isGranted
            let scope = GoogleConfig.scope + (isGranted ? " " + GoogleConfig.rulesScope : "")
            let session = session(MemoryStorage(kept("a"), kept("b")), ManyAccounts(), scope: scope, defaults)
            try await add("b", to: session)
            #expect(session.store?.address == "b@example.com" && session.settings.allowsRules == isGranted)
            #expect(!AppSettings(defaults: defaults, account: "a@example.com").allowsRules)
        }
    }

    /// An email was started while Google was answering.
    @Test @MainActor func nothingSwitchesWhileWriting() async throws {
        let session = session(MemoryStorage(kept("a"), kept("b"))), store = try #require(session.store)
        store.draft = Draft(to: "x@example.com", body: "Long")
        await session.open("b@example.com")
        #expect(session.store === store && store.draft?.body == "Long" && session.opening == nil)
        // The account is there to be opened later.
        try await add("c", to: session)
        #expect(session.store === store && store.draft?.body == "Long" && session.accounts.count == 3)
        store.draft = nil
        await session.open("c@example.com")
        #expect(session.store?.address == "c@example.com")
    }

    // MARK: Switching

    @Test @MainActor func changesOnTheirWayArriveBeforeSwitching() async throws {
        let google = ManyAccounts(), session = session(MemoryStorage(kept("a"), kept("b")), google), store = try await loaded(session)
        google.set { $0.modifyDelay = 0.3 }
        store.archive(store.threads)
        #expect(store.unconfirmedChanges == 1)
        let switching = Task { await session.open("b@example.com") }
        await eventually { session.opening == "b@example.com" }
        #expect(session.store === store)
        await switching.value
        #expect(store.unconfirmedChanges == 0 && session.leaving == nil && session.opening == nil)
        let new = try await loaded(session)
        // Sent once, by the account it was made in.
        #expect(new.address == "b@example.com" && new.threads.map(\.id) == ["b"] && google.modified == ["a@example.com true"])
    }

    @Test @MainActor func asksBeforeLosingChangesThatCannotBeSent() async throws {
        let google = ManyAccounts(), session = session(MemoryStorage(kept("a"), kept("b")), google), store = try await loaded(session)
        google.set { $0.isOffline = true }
        store.archive(store.threads)
        await session.open("b@example.com")
        #expect(session.store === store && session.leaving?.address == "b@example.com" && session.leaving?.changes == 1 && store.unconfirmedChanges == 1)
        #expect(MailStore.lossWarning(1) == "Gmail hasn't confirmed 1 change, which could be lost. To keep it, wait a moment first.")
        // Kept waiting instead, and it still goes once there is a connection.
        session.leaving = nil
        google.set { $0.isOffline = false }
        await session.open("b@example.com")
        #expect(session.store?.address == "b@example.com" && google.modified == ["a@example.com true"])

        google.set { $0.isOffline = true }
        let second = try #require(session.store)
        google.set { $0.isOffline = false }
        _ = try await loaded(session)
        google.set { $0.isOffline = true }
        second.archive(second.threads)
        await session.open("a@example.com")
        let leaving = try #require(session.leaving)
        await session.open(leaving.address, losing: leaving.changes)
        google.set { $0.isOffline = false }
        let last = try await loaded(session)
        // Given up on, and never sent by anyone.
        #expect(last.address == "a@example.com" && second.unconfirmedChanges == 0 && google.modified == ["a@example.com true"])
    }

    /// Agreeing covers only the changes that were asked about.
    @Test @MainActor func asksAgainAboutAnotherChange() async throws {
        let google = ManyAccounts(), session = session(MemoryStorage(kept("a"), kept("b")), google), store = try await loaded(session)
        google.set { $0.isOffline = true }
        let threads = store.threads
        store.archive(threads)
        store.setRead(false, threads)
        await session.open("b@example.com", losing: 1)
        #expect(session.store === store && session.leaving?.changes == 2)
    }

    @Test @MainActor func aSlowChangeOnlyHoldsItUpForAMoment() async throws {
        let google = ManyAccounts(), session = session(MemoryStorage(kept("a"), kept("b")), google, patience: .milliseconds(100)), store = try await loaded(session)
        google.set { $0.modifyDelay = 1 }
        store.archive(store.threads)
        await session.open("b@example.com")
        #expect(session.store === store && session.leaving?.changes == 1)
    }

    @Test @MainActor func lateAnswersFromTheOldAccountGoNowhere() async throws {
        try await withDefaults { defaults in
            let google = ManyAccounts(), session = session(MemoryStorage(kept("a"), kept("b")), google, defaults), old = try #require(session.store)
            google.set { $0.listDelay["a@example.com"] = 0.4 }
            let loading = Task { await old.start() }
            await eventually { google.listed.contains("a@example.com") }
            await session.open("b@example.com")
            let new = try await loaded(session)
            new.settings.allowsRules = true
            new.settings.usesSignature = true
            new.settings.signature = "B"
            await loading.value
            try await Task.sleep(for: .milliseconds(500))
            #expect(session.store === new && new.address == "b@example.com" && new.threads.map(\.id) == ["b"] && new.labels.map(\.name) == ["b"] && old.threads.isEmpty)
            // The keyboard finishing a word, or Google saying no to the old account's rules.
            old.settings.allowsRules = false
            old.settings.signature = "A"
            #expect(new.settings.allowsRules && new.settings.signatureToAdd == "B")
            let again = AppSettings(defaults: defaults, account: "b@example.com")
            #expect(again.allowsRules && again.signatureToAdd == "B")
            await #expect(throws: MailError.signInExpired) { try await old.send(Draft(to: "x@example.com")) }
        }
    }

    @Test @MainActor func onlyTheFirstOfTwoQuickTapsCounts() async throws {
        let google = ManyAccounts(), session = session(MemoryStorage(kept("a"), kept("b"), kept("c")), google), store = try await loaded(session)
        google.set { $0.modifyDelay = 0.2 }
        store.archive(store.threads)
        let first = Task { await session.open("b@example.com") }
        await eventually { session.opening != nil }
        await session.open("c@example.com")
        #expect(session.opening == "b@example.com")
        await first.value
        #expect(session.store?.address == "b@example.com")
        // The one that is open, and one that isn't there.
        let current = session.store
        await session.open("B@example.com")
        await session.open("z@example.com")
        #expect(session.store === current && session.opening == nil)
    }

    @Test @MainActor func signingOutWhileSwitchingWins() async throws {
        let google = ManyAccounts(), saved = MemoryStorage(kept("a"), kept("b"), kept("c")), session = session(saved, google), store = try await loaded(session)
        google.set { $0.modifyDelay = 0.4 }
        store.archive(store.threads)
        let switching = Task { await session.open("c@example.com") }
        await eventually { session.opening != nil }
        await session.signOut()
        let next = session.store
        await switching.value
        #expect(session.store === next && next?.address == "b@example.com" && session.opening == nil && saved.all == [kept("b"), kept("c")])
    }

    // MARK: Signing out

    @Test @MainActor func signingOutRemovesOnlyTheOpenAccount() async throws {
        let folder = URL.temporaryDirectory.appending(path: "accounts-\(UUID().uuidString)", directoryHint: .isDirectory), shelf = UnfinishedEmail(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await withDefaults { defaults in
            for letter in ["a", "b"] {
                let settings = AppSettings(defaults: defaults, account: "\(letter)@example.com")
                (settings.usesSignature, settings.signature, settings.allowsRules) = (true, letter, true)
                await shelf.keep(Draft(body: letter), of: "\(letter)@example.com", turn: shelf.nextTurn(for: "\(letter)@example.com"))
            }
            let google = ManyAccounts(), saved = MemoryStorage(kept("a"), kept("b")), session = session(saved, google, defaults, unfinished: shelf)
            #expect(session.settings.signatureToAdd == "a")
            await session.signOut()
            #expect(session.accounts == ["b@example.com"] && session.store?.address == "b@example.com" && saved.all == [kept("b")] && saved.storage.lastUsed() == "b@example.com")
            #expect(google.revoked == ["token=a-1"] && session.settings.signatureToAdd == "b" && session.settings.allowsRules)
            let gone = AppSettings(defaults: defaults, account: "a@example.com")
            #expect(gone.signature.isEmpty && !gone.usesSignature && !gone.allowsRules)
            #expect(await shelf.find(for: "a@example.com") == nil)
            #expect(await shelf.find(for: "b@example.com")?.body == "b")
            await session.signOut()
            #expect(session.store == nil && session.accounts.isEmpty && saved.names.isEmpty && google.revoked == ["token=a-1", "token=b-1"])
            #expect(!defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("settings.account.") })
        }
    }

    // MARK: Kept apart

    @Test @MainActor func theSignatureOfEarlierVersionsGoesToTheirAccountOnly() async throws {
        try await withDefaults { defaults in
            defaults.set(true, forKey: "settings.usesSignature")
            defaults.set("Me", forKey: "settings.signature")
            defaults.set(true, forKey: "settings.allowsRules")
            let saved = MemoryStorage(kept("a")), first = session(saved, ManyAccounts(), defaults)
            #expect(first.settings.signatureToAdd == "Me" && first.settings.allowsRules)
            first.settings.appearance = .dark
            try await add("b", to: first)
            #expect(first.settings.signatureToAdd == nil && first.settings.signature.isEmpty && !first.settings.allowsRules && first.settings.appearance == .dark)
            // Launched again in the new account, and back.
            let again = session(saved, ManyAccounts(), defaults)
            #expect(again.store?.address == "b@example.com" && again.settings.signature.isEmpty)
            again.settings.previewLines = 2
            await again.open("a@example.com")
            #expect(again.settings.signatureToAdd == "Me" && again.settings.allowsRules && again.settings.previewLines == 2)
            again.store?.compose()
            #expect(again.store?.draft?.body == "\n\nMe")
            // An address isn't something to leave in the app's preferences.
            #expect(!defaults.dictionaryRepresentation().contains { $0.key.contains("example.com") || "\($0.value)".contains("example.com") })
        }
    }

    /// Only the rules choice was ever saved for this one, which mustn't look like nothing at all.
    @Test @MainActor func allowingRulesSurvivesALaunchByItself() async throws {
        try await withDefaults { defaults in
            AppSettings(defaults: defaults, account: "a@example.com").allowsRules = true
            #expect(session(MemoryStorage(kept("a")), ManyAccounts(), defaults).settings.allowsRules)
            #expect(session(MemoryStorage(kept("a")), ManyAccounts(), defaults).settings.allowsRules)
        }
    }

    /// Settings can come back from a backup without the sign-ins they belong to.
    @Test @MainActor func aNewAccountStartsWithNothingOfAnyoneElses() async throws {
        try await withDefaults { defaults in
            for account in [nil, "a@example.com", "b@example.com", "x@example.com"] {
                let settings = AppSettings(defaults: defaults, account: account)
                (settings.usesSignature, settings.signature, settings.allowsRules) = (true, "Old", true)
            }
            let session = session(MemoryStorage(kept("a")), ManyAccounts(), defaults)
            try await add("b", to: session)
            #expect(session.settings.signatureToAdd == nil && !session.settings.allowsRules)
            #expect(AppSettings(defaults: defaults, account: "x@example.com").signature.isEmpty && AppSettings(defaults: defaults).signature.isEmpty)
            #expect(AppSettings(defaults: defaults, account: "a@example.com").signature == "Old")
        }
    }

    @Test @MainActor func switchingKeepsAnEmailThatHasNotComeBackYet() async throws {
        let folder = URL.temporaryDirectory.appending(path: "accounts-\(UUID().uuidString)", directoryHint: .isDirectory), shelf = UnfinishedEmail(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        await shelf.keep(Draft(body: "Mine"), of: "a@example.com", turn: shelf.nextTurn(for: "a@example.com"))
        let session = session(MemoryStorage(kept("a"), kept("b")), unfinished: shelf)
        // Before the first account has even started.
        await session.open("b@example.com")
        #expect(try await loaded(session).draft == nil)
        await session.open("a@example.com")
        #expect(try await loaded(session).draft?.body == "Mine")
    }

    // MARK: Sample mail

    @Test @MainActor func sampleMailHasTwoAccounts() async throws {
        let session = Session(config: nil, settings: AppSettings())
        session.openSample()
        #expect(session.accounts == ["you@example.com", "studio@example.com"])
        let first = try await loaded(session)
        first.settings.signature = "Sample"
        first.settings.appearance = .dark
        first.archive([try #require(first.threads.first)])
        await first.settle()
        let left = first.threads.map(\.id)
        await session.open("studio@example.com")
        let second = try await loaded(session)
        #expect(second.address == "studio@example.com" && !second.threads.isEmpty && Set(second.threads.map(\.sender)).isDisjoint(with: first.threads.map(\.sender)))
        #expect(second.settings.signature.isEmpty && second.settings.appearance == .dark && second.labels.map(\.name) == ["Clients"])
        // What you did in the first is still there.
        await session.open("you@example.com")
        let again = try await loaded(session)
        #expect(again.threads.map(\.id) == left && again.settings.signature == "Sample")
        await session.signOut()
        #expect(session.store == nil && session.accounts.isEmpty)
    }

    /// iOS can start the app before the device has first been unlocked, when nothing in the Keychain can be read.
    @Test @MainActor func aLockedDeviceIsNotSignedOut() async throws {
        let name = "test-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let saved = MemoryStorage(kept("a"), kept("b")), other = AppSettings(defaults: defaults, account: "b@example.com")
        (other.signature, other.allowsRules) = ("Bee", true)
        saved.setReadable(false)
        let session = session(saved, ManyAccounts(), defaults)
        #expect(session.store == nil && session.isWaitingForSignIns && session.accounts.isEmpty)
        // Signing in now can't forget the others, because it isn't known who they are.
        await #expect(throws: MailError.badResponse) { try await add("c", to: session) }
        #expect(AppSettings(defaults: defaults, account: "b@example.com").signature == "Bee")
        saved.setReadable(true)
        session.readSignIns()
        #expect(!session.isWaitingForSignIns && session.accounts == ["a@example.com", "b@example.com"] && session.store?.address == "a@example.com")
        try await add("c", to: session)
        let kept = AppSettings(defaults: defaults, account: "b@example.com")
        #expect(kept.signature == "Bee" && kept.allowsRules && saved.all.count == 3)
    }

    /// Google can swap the sign-in while renewing it, and the old one stops working at once.
    @Test @MainActor func goingStraightBackWaitsForTheRenewedSignIn() async throws {
        let saved = MemoryStorage(kept("a"), kept("b")), google = ManyAccounts()
        google.set { ($0.renewDelay, $0.rotated) = (0.3, "a-2") }
        let session = session(saved, google), first = try #require(session.store)
        let loading = Task { await first.refresh() }
        try await Task.sleep(for: .milliseconds(60))
        await session.open("b@example.com")
        #expect(session.store?.address == "b@example.com")
        await session.open("a@example.com")
        #expect(session.store?.address == "a@example.com")
        #expect(saved.all.first?.refreshToken == "a-2")
        await loading.value
    }

    /// A look chosen in one account is the same in the next. Only what is personal isn't.
    @Test @MainActor func sharedChoicesFollowToAnotherAccount() {
        let first = AppSettings()
        (first.darkensEmails, first.previewLines, first.signature) = (true, 2, "Me")
        let next = first.opened(for: "other@example.com")
        #expect(next.darkensEmails && next.previewLines == 2 && next.signature.isEmpty)
    }

}
