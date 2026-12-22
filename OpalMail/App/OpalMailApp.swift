import AuthenticationServices
import SwiftUI

@main
struct OpalMailApp: App {
    @State private var session = Session()

    var body: some Scene {
        WindowGroup {
            if let store = session.store {
                MailboxView(store: store, session: session)
                    .id(ObjectIdentifier(store))
            } else {
                WelcomeView(session: session)
            }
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
    @ObservationIgnored private var auth: GoogleAuth?

    init() {
        if ProcessInfo.processInfo.arguments.contains("-sampleMail") { openSample() }
        else if let config = GoogleConfig.bundled, GoogleAuth.hasSavedSignIn { open(GoogleAuth(config: config)) }
    }

    func openSample() {
        isSample = true
        store = MailStore(service: SampleMailService())
    }

    private func open(_ auth: GoogleAuth) {
        self.auth = auth
        isSample = false
        store = MailStore(service: GmailService(auth: auth))
    }

    /// Signs in again without losing your place, unless a different account was chosen.
    private func finishSignIn(_ request: SignInRequest, code: String) async throws {
        guard let auth, let store, !isSample else {
            let auth = GoogleAuth(config: request.config)
            try await auth.finish(request, code: code)
            return open(auth)
        }
        try await auth.finish(request, code: code)
        let address = try? await GmailService(auth: auth).address()
        if store.address.isEmpty || address == nil || address == store.address { store.signedInAgain() } else {
            store.stop()
            open(auth)
        }
    }

    func signIn(using browser: WebAuthenticationSession) async {
        guard let config = GoogleConfig.bundled else {
            errorText = "This build has no Google client ID yet. The README explains how to add one."
            return
        }
        isSigningIn = true
        defer { isSigningIn = false }
        do {
            let request = SignInRequest(config: config)
            let callback = try await browser.authenticate(using: request.url, callback: .customScheme(config.redirectScheme), additionalHeaderFields: [:])
            guard let code = request.code(from: callback) else {
                errorText = "Google didn't finish the sign-in. Please try again."
                return
            }
            try await finishSignIn(request, code: code)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch { errorText = error.localizedDescription }
    }

    func signOut() async {
        let auth = auth
        isSigningOut = true
        defer { isSigningOut = false }
        store?.stop()
        store = nil
        self.auth = nil
        if !isSample { await auth?.signOut() }
        isSample = false
    }
}
