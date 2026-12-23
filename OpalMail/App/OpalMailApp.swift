import AuthenticationServices
import SwiftUI

@main
struct OpalMailApp: App {
    @UIApplicationDelegateAdaptor private var orientation: OrientationLock
    @State private var session = Session(settings: AppSettings(defaults: .standard), unfinished: .shared)

    var body: some Scene {
        WindowGroup {
            Group {
                if let store = session.store {
                    MailboxView(store: store, session: session)
                        .id(ObjectIdentifier(store))
                } else {
                    WelcomeView(session: session)
                }
            }
            .background(WindowAppearance(appearance: session.settings.appearance))
            .background(HingeReader())
        }
    }
}

/// Who is signed in, if anyone.
@MainActor @Observable
final class Session {
    private(set) var store: MailStore?
    private(set) var isSample = false
    private(set) var isSigningIn = false
    /// Google cancels the whole sign-in when told about a sign-out, so a new one waits for that to finish.
    private(set) var isSigningOut = false
    var errorText: String?
    private let own: AppSettings
    /// Sample mail has its own, so trying it shows nothing personal and changes nothing of yours.
    private var sample = AppSettings()
    var settings: AppSettings { isSample ? sample : own }
    @ObservationIgnored private var auth: GoogleAuth?
    /// Changes whenever someone signs in or out, so an unfinished sign-in from before can tell it is too late.
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private let storage: SignInStorage
    @ObservationIgnored private let network: URLSession
    /// Nil keeps nothing. Tests rely on that, because they run inside the real app.
    @ObservationIgnored private let unfinished: UnfinishedEmail?

    init(config: GoogleConfig? = .bundled, storage: SignInStorage = .keychain, network: URLSession? = nil, settings: AppSettings? = nil, unfinished: UnfinishedEmail? = nil) {
        own = settings ?? AppSettings()
        self.unfinished = unfinished
        self.storage = storage
        // Never writes what it downloads to disk, because that is your email. Clears what earlier versions left there.
        let network = network ?? URLSession(configuration: .ephemeral)
        self.network = network
        URLCache.shared.removeAllCachedResponses()
        FileShelf.shared.clear()
        if ProcessInfo.processInfo.arguments.contains("-sampleMail") { openSample() }
        else if let config, let saved = storage.read() { open(GoogleAuth(config: config, saved: saved, storage: storage, session: network), address: saved.address) }
    }

    func openSample() {
        sample = own.forSample()
        isSample = true
        store = MailStore(service: SampleMailService(), settings: settings)
    }

    private func open(_ auth: GoogleAuth, address: String) {
        self.auth = auth
        isSample = false
        store = MailStore(service: GmailService(auth: auth, session: network), address: address, settings: settings, unfinished: unfinished)
    }

    /// Asks Google to allow sender rules as well, for this account only. Says whether it did. Saying no changes nothing.
    func allowRules(using browser: WebAuthenticationSession) async -> Bool {
        guard let store, !isSample else { return isSample }
        await signIn(using: browser, as: store.address, allowingRules: true)
        return settings.allowsRules
    }

    /// Whether signing in to the same account again asks for rules. Only if they were allowed before, or it would turn them off.
    var keepsRules: Bool { settings.allowsRules && store != nil && !isSample }

    /// Asks for rules only when no other account can be chosen, because someone else hasn't agreed to them.
    func request(_ config: GoogleConfig, as address: String?, allowingRules: Bool = false) -> SignInRequest {
        SignInRequest(config: config, asksForRules: address != nil && (allowingRules || keepsRules))
    }

    /// For when Google ended the sign-in. It has to be the same account, or changes still waiting would be lost without
    /// a word. Someone who wants another one signs out first, which says so.
    func signInAgain(using browser: WebAuthenticationSession) async { await signIn(using: browser, as: againAs) }
    var againAs: String? { store.flatMap { isSample || $0.address.isEmpty ? nil : $0.address } }

    /// `address` is the only account to accept, for when an unfinished email would be lost by changing to another.
    func signIn(using browser: WebAuthenticationSession, as address: String? = nil, allowingRules: Bool = false) async {
        guard let config = GoogleConfig.bundled else {
            errorText = "This build has no Google client ID yet. The README explains how to add one."
            return
        }
        guard !isSigningIn, !isSigningOut else { return }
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
        let candidate = try await GoogleAuth.candidate(for: request, code: code, session: network)
        let service = GmailService(auth: candidate, session: network)
        let address = try await service.address(), allowsRules = await candidate.allowsRules
        guard current == attempt else { return }
        if let expected, expected.lowercased() != address.lowercased() { throw MailError.otherAccount(expected) }
        // The old sign-in could be renewing right now, and mustn't save over the new one.
        await auth?.setStorage(nil)
        do { try await candidate.accept(address: address, in: storage) } catch {
            await auth?.setStorage(storage)
            throw error
        }
        guard current == attempt else {
            // Signed out in the meantime, which has to win.
            _ = await candidate.signOut()
            return
        }
        let old = auth
        auth = candidate
        if let store, !isSample, store.address.lowercased() == address.lowercased() {
            settings.allowsRules = allowsRules
            store.signedInAgain(using: service)
        } else {
            store?.stop()
            // It may be someone else's, such as after restoring a backup, which has settings but no sign-in.
            own.forgetAccount()
            open(candidate, address: address)
        }
        await old?.retire()
    }

    func signOut() async {
        attempt += 1
        let auth = auth
        isSigningOut = true
        defer { isSigningOut = false }
        store?.stop()
        store = nil
        self.auth = nil
        guard !isSample else { return isSample = false }
        own.forgetAccount()
        if await auth?.signOut() == false { errorText = "This device couldn't delete the saved sign-in. Restart it and sign out again." }
    }
}
