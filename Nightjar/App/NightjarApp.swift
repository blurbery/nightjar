import AuthenticationServices
import SwiftUI

@main
struct NightjarApp: App {
    @UIApplicationDelegateAdaptor private var orientation: OrientationLock
    @Environment(\.scenePhase) private var phase
    @State private var session = Session(settings: AppSettings(defaults: .standard), unfinished: .shared, waiting: .shared, alerts: .bundled())
    private let events = AlertEvents.shared

    var body: some Scene {
        WindowGroup {
            Group {
                if let store = session.store {
                    MailboxView(store: store, session: session)
                        .id(ObjectIdentifier(store))
                        // Anything changed now could be lost on the way to the other account.
                        .disabled(session.opening != nil)
                } else {
                    WelcomeView(session: session)
                }
            }
            .modifier(AccountPrompts(session: session))
            .background(WindowAppearance(appearance: session.settings.appearance))
            .background(HingeReader())
            .onChange(of: phase, initial: true) {
                guard phase == .active else { return }
                session.readSignIns()
                Task { await session.syncAlerts() }
            }
            .task(id: events.tapped) {
                guard let tapped = events.tapped else { return }
                await session.open(tapped)
                if events.tapped == tapped { events.tapped = nil }
            }
        }
    }
}

/// Who is signed in, if anyone, and whose mail is open. Only one account's `MailStore` is there at a time.
@MainActor @Observable
final class Session {
    private(set) var store: MailStore?
    private(set) var isSample = false
    private(set) var isSigningIn = false
    /// Google cancels the whole sign-in when told about a sign-out, so a new one waits for that to finish.
    var isSigningOut: Bool { signingOut > 0 }
    private var signingOut = 0
    var errorText: String?
    /// Every account that is signed in, by address, in the order they were added.
    var accounts: [String] { isSample ? samples.map(\.address) : signedIn }
    private var signedIn: [String] = []
    /// The account being changed to, while changes in this one are given a moment to reach Gmail.
    private(set) var opening: String?
    /// Going to another account would lose changes, so it waits for an answer.
    struct Leaving { let address: String, changes: Int }
    var leaving: Leaving?
    /// Someone wants to add an account to sample mail, which can't be done.
    var explainsAdding = false
    /// Seen while each account was open. Never saved.
    private var photos: [String: Data] = [:]
    /// Of the open account, or of the last one.
    private var own: AppSettings
    /// Sample mail has its own, so trying it shows nothing personal and changes nothing of yours.
    private var sample = AppSettings()
    private struct Sample { let address: String, service: SampleMailService, settings: AppSettings }
    private var samples: [Sample] = []
    var settings: AppSettings { isSample ? sample : own }
    @ObservationIgnored private var auth: GoogleAuth?
    /// Changes whenever someone signs in or out, so an unfinished sign-in from before can tell it is too late.
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private let storage: SignInStorage
    @ObservationIgnored private let config: GoogleConfig?
    /// Only tests share one. See `connection()`.
    @ObservationIgnored private let network: URLSession?
    /// How long changes are given to reach Gmail before going to another account.
    @ObservationIgnored private let patience: Duration
    /// Nil keeps nothing. Tests rely on that, because they run inside the real app.
    @ObservationIgnored private let unfinished: UnfinishedEmail?
    @ObservationIgnored private let waiting: WaitingChanges?
    /// Nil if this build has no notifications.
    let alerts: Alerts?

    init(config: GoogleConfig? = .bundled, storage: SignInStorage = .keychain, network: URLSession? = nil, settings: AppSettings? = nil, unfinished: UnfinishedEmail? = nil, waiting: WaitingChanges? = nil, patience: Duration = .seconds(5), alerts: Alerts? = nil) {
        self.alerts = alerts
        own = settings ?? AppSettings()
        self.unfinished = unfinished
        self.waiting = waiting
        self.storage = storage
        self.config = config
        self.network = network
        self.patience = patience
        // Clears what earlier versions left on disk.
        URLCache.shared.removeAllCachedResponses()
        FileShelf.shared.clear()
        if ProcessInfo.processInfo.arguments.contains("-sampleMail") {
            readSignIns(opens: false)
            openSample()
        } else { readSignIns() }
    }

    /// Whether the saved sign-ins are still to be read. iOS can start the app before the device has first been unlocked,
    /// and then they can't be. That mustn't pass for being signed out.
    private(set) var isWaitingForSignIns = true

    /// Finds the accounts and opens the one used last. Tried again whenever the app comes to the front, until it works.
    func readSignIns(opens: Bool = true) {
        guard isWaitingForSignIns else { return }
        guard config != nil else { return isWaitingForSignIns = false }
        guard let saved = storage.read() else { return }
        isWaitingForSignIns = false
        signedIn = saved.map(\.address)
        let last = signedIn.count > 1 ? storage.lastUsed() : nil
        guard let address = signedIn.first(where: { last?.isSameAccount(as: $0) == true }) ?? signedIn.first else { return }
        own.belong(to: address)
        if opens, store == nil, let account = savedSignIn(for: address) { show(account, address, own) }
    }

    // MARK: Opening an account

    /// Never writes what it downloads to disk, because that is your email. Each account has its own, because what it
    /// remembers in memory could answer another account's question.
    private func connection() -> URLSession { network ?? URLSession(configuration: .ephemeral) }

    private typealias SignedIn = (auth: GoogleAuth, service: GmailService)

    /// Accounts that were left while renewing their sign-in, which has to be saved before it is read again.
    @ObservationIgnored private var resting: [String: Task<Void, Never>] = [:]

    @ObservationIgnored private var budgets: [String: GmailService.Budget] = [:]

    private func savedSignIn(for address: String) -> SignedIn? {
        guard let config, let saved = storage.read()?.first(where: { $0.address.isSameAccount(as: address) }) else { return nil }
        let network = connection(), auth = GoogleAuth(config: config, saved: saved, storage: storage, session: network)
        // Gmail still counts what was used before going to another account and back.
        let budget = budgets[address.accountID] ?? .init()
        budgets[address.accountID] = budget
        return (auth, GmailService(auth: auth, session: network, budget: budget))
    }

    private func open(_ account: SignedIn, _ address: String) {
        storage.setLastUsed(address)
        show(account, address, own.opened(for: address))
    }

    private func show(_ account: SignedIn, _ address: String, _ settings: AppSettings) {
        own = settings
        auth = account.auth
        isSample = false
        store = MailStore(service: account.service, address: address, settings: settings, unfinished: unfinished, waiting: waiting)
    }

    func openSample() {
        samples = SampleMailService.addresses.map { Sample(address: $0, service: SampleMailService(address: $0), settings: own.forSample()) }
        isSample = true
        open(samples[0])
    }

    private func open(_ account: Sample) {
        sample = account.settings
        store = MailStore(service: account.service, address: account.address, settings: sample)
    }

    /// Opens another of the accounts. `agreed` is how many changes may be lost, after asking.
    func open(_ address: String, losing agreed: Int = 0) async {
        guard !isSigningIn else { return }
        await change(to: address, losing: agreed)
    }

    /// Does nothing while an email is being written or sent, or another account is already on its way.
    private func change(to address: String, using new: SignedIn? = nil, losing agreed: Int = 0) async {
        guard opening == nil, let store, !store.isWriting, !store.address.isSameAccount(as: address), accounts.contains(where: address.isSameAccount) else { return }
        opening = address
        defer { opening = nil }
        let current = attempt
        if agreed == 0 { await store.finishChanges(within: patience) }
        // From here to the end nothing else can happen, so no change can slip in after this is checked.
        guard current == attempt, self.store === store, !store.isWriting else { return }
        if let rest = resting[address.accountID] {
            await rest.value
            guard current == attempt, self.store === store, !store.isWriting else { return }
        }
        guard store.unconfirmedChanges <= agreed else { return leaving = Leaving(address: address, changes: store.unconfirmedChanges) }
        if isSample {
            guard let next = samples.first(where: { $0.address.isSameAccount(as: address) }) else { return }
            store.stop(forgetting: false)
            next.settings.takeShared(from: sample)
            return open(next)
        }
        guard let next = new ?? savedSignIn(for: address) else { return errorText = "This device couldn't read the saved sign-in for \(address). Please try again." }
        photos[store.address.accountID] = store.photo
        store.stop(forgetting: false)
        let old = auth
        open(next, address)
        // It may be waiting for Google, which mustn't hold this up.
        let left = store.address.accountID
        resting[left] = Task { await old?.rest() }
    }

    /// The account's photo, if it has been open since the app started.
    func photo(of address: String) -> Data? {
        (store?.address.isSameAccount(as: address) == true ? store?.photo : nil) ?? photos[address.accountID]
    }

    // MARK: Notifications

    /// Leaves out sample mail, which has none.
    var offersAlerts: Bool { alerts != nil && !isSample }

    func setAlerts(_ isOn: Bool) async {
        guard let alerts, let store, !isSample else { return }
        guard isOn else { return await alerts.turnOff(store.address) }
        guard let saved = storage.read()?.first(where: { $0.address.isSameAccount(as: store.address) }) else { return alerts.problem = .failed }
        await alerts.turnOn(saved) { [weak store] in store?.tabs }
    }

    func syncAlerts() async {
        // Not being able to read them isn't the same as having signed out.
        await alerts?.sync { [weak self] in self.flatMap { $0.isWaitingForSignIns ? nil : $0.storage.read() } }
    }

    /// Opens the email that a notification was about. Never puts away something that is being written.
    func open(_ tapped: AlertEvents.Tapped) async {
        guard !isSample, let address = signedIn.first(where: { $0.accountID == tapped.account }) else { return }
        if store?.address.isSameAccount(as: address) != true { await open(address) }
        guard let store, store.address.isSameAccount(as: address), let thread = tapped.thread else { return }
        await store.openAlerted(thread)
    }

    // MARK: Signing in

    /// Asks Google to allow sender rules as well, for this account only. Says whether it did. Saying no changes nothing.
    func allowRules(using browser: WebAuthenticationSession) async -> Bool {
        guard let store, !isSample else { return isSample }
        guard !isSigningOut else {
            errorText = "Another account is still signing out. Try again in a moment."
            return false
        }
        await signIn(using: browser, as: store.address, allowingRules: true)
        return self.store === store && settings.allowsRules
    }

    /// Whether signing in to the same account again asks for rules. Only if they were allowed before, or it would turn them off.
    var keepsRules: Bool { settings.allowsRules && store != nil && !isSample }

    /// Asks for rules only when no other account can be chosen, because someone else hasn't agreed to them.
    func request(_ config: GoogleConfig, as address: String?, allowingRules: Bool = false) -> SignInRequest {
        SignInRequest(config: config, asksForRules: address != nil && (allowingRules || keepsRules), picksAccount: address == nil && !accounts.isEmpty)
    }

    /// For when Google ended the sign-in. It has to be the same account, or changes still waiting would be lost without
    /// a word. Someone who wants another one adds it.
    func signInAgain(using browser: WebAuthenticationSession) async { await signIn(using: browser, as: againAs) }
    var againAs: String? { store.flatMap { isSample || $0.address.isEmpty ? nil : $0.address } }

    /// Without an address, any account will do: one that isn't there yet is added, and either way it is opened.
    /// `address` is the only account to accept, for when an unfinished email would be lost by changing to another.
    func signIn(using browser: WebAuthenticationSession, as address: String? = nil, allowingRules: Bool = false) async {
        guard let config = GoogleConfig.bundled else {
            errorText = "This build has no Google client ID yet. The README explains how to add one."
            return
        }
        guard !isSigningIn, !isSigningOut, opening == nil else { return }
        isSigningIn = true
        defer { isSigningIn = false }
        let current = beginAttempt()
        do {
            let request = request(config, as: address, allowingRules: allowingRules)
            let callback = try await browser.authenticate(using: request.url, callback: .customScheme(config.redirectScheme), additionalHeaderFields: [:])
            guard let code = request.code(from: callback) else {
                // Saying no to rules on Google's page is an answer, not a problem.
                if !allowingRules { errorText = "Google didn't finish the sign-in. Please try again." }
                return
            }
            try await finish(request, code: code, attempt: current, as: address)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch { errorText = error.localizedDescription }
    }

    /// Call before opening the browser, so signing out at any point after that wins.
    func beginAttempt() -> Int {
        attempt += 1
        return attempt
    }

    /// Finds out which account this is before anything uses it. If that fails, nothing changes.
    func finish(_ request: SignInRequest, code: String, attempt started: Int? = nil, as expected: String? = nil) async throws {
        let current = started ?? beginAttempt()
        guard current == attempt else { return }
        let network = connection(), candidate = try await GoogleAuth.candidate(for: request, code: code, session: network)
        let service = GmailService(auth: candidate, session: network)
        let address = try await service.address(), allowsRules = await candidate.allowsRules
        if let expected, !expected.isSameAccount(as: address) {
            guard current == attempt else { return }
            throw MailError.otherAccount(expected)
        }
        let new = try await candidate.accept(address: address, in: storage)
        // Signing out in the meantime has to win. Nothing can come between this and saving.
        guard current == attempt else { return }
        // The others may not have been read yet, and nothing of theirs may be forgotten below.
        readSignIns(opens: false)
        guard !isWaitingForSignIns, storage.save(new) else { throw MailError.badResponse }
        let place = signedIn.firstIndex { $0.isSameAccount(as: address) }
        if let place { signedIn[place] = address } else {
            // Whatever is left of an account that isn't signed in goes, even this one's. A new account starts without.
            own.forgetAccounts(except: signedIn)
            signedIn.append(address)
        }
        if let store, !isSample, store.address.isSameAccount(as: address) {
            let old = auth
            auth = candidate
            settings.allowsRules = allowsRules
            // It may not allow the photo this time.
            photos[address.accountID] = nil
            store.signedInAgain(using: service)
            await old?.retire()
            Task { await syncAlerts() }
            return
        }
        // Signed in again to one that isn't open.
        if place != nil { own.opened(for: address).allowsRules = allowsRules }
        if store == nil || isSample {
            store?.stop()
            open((candidate, service), address)
        } else { await change(to: address, using: (candidate, service)) }
        Task { await syncAlerts() }
    }

    private func openNext() {
        for next in signedIn { if store == nil, let saved = savedSignIn(for: next) { open(saved, next) } }
    }

    /// Signs out of the open account only, and opens another if there is one.
    func signOut() async {
        attempt += 1
        leaving = nil
        let auth = auth, address = store?.address
        store?.stop()
        store = nil
        self.auth = nil
        if isSample {
            isSample = false
            samples = []
            return openNext()
        }
        own.forgetAccount()
        if let address {
            signedIn.removeAll { $0.isSameAccount(as: address) }
            photos[address.accountID] = nil
        }
        if let address, let alerts {
            alerts.forget(address)
            // The relay can wait, and is told later if it can't be reached now.
            Task { await alerts.finishLeaving() }
        }
        // Opened first, so signing out never has to wait for Google before showing it.
        openNext()
        if store == nil { storage.setLastUsed(nil) }
        signingOut += 1
        defer { signingOut -= 1 }
        if await auth?.signOut() == false { errorText = "This device couldn't delete the saved sign-in. Restart it and sign out again." }
    }
}
