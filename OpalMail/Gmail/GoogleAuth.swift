import CryptoKit
import Foundation
import Security

/// The Google project this build signs in through. Each builder supplies their own client ID.
struct GoogleConfig: Sendable {
    static let scope = "https://www.googleapis.com/auth/gmail.modify"
    /// Only for the profile photo. The app works without it.
    static let photoScope = "https://www.googleapis.com/auth/userinfo.profile"
    /// Only for sender rules, which are Gmail filters. Asked for the first time someone uses them, never at an ordinary sign-in.
    static let rulesScope = "https://www.googleapis.com/auth/gmail.settings.basic"
    let clientID: String

    init?(clientID: String?) {
        guard let clientID, clientID.hasSuffix(".apps.googleusercontent.com"), !clientID.contains("example") else { return nil }
        self.clientID = clientID
    }

    static let bundled = GoogleConfig(clientID: Bundle.main.object(forInfoDictionaryKey: "OpalGoogleClientID") as? String)

    var redirectScheme: String { clientID.split(separator: ".").reversed().joined(separator: ".") }
    var redirectURI: String { redirectScheme + ":/oauth2redirect" }
}

/// One sign-in attempt, using PKCE so no client secret is needed.
struct SignInRequest: Sendable {
    let config: GoogleConfig
    /// Google can't add to an earlier sign-in from an app, so rules are asked for together with everything else.
    var asksForRules = false
    /// For adding an account. Google would otherwise go straight on with the one it already knows.
    var picksAccount = false
    let state = Self.random()
    let verifier = Self.random()

    var url: URL {
        var parts = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        parts.queryItems = [
            .init(name: "client_id", value: config.clientID), .init(name: "redirect_uri", value: config.redirectURI),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: ([GoogleConfig.scope, GoogleConfig.photoScope] + (asksForRules ? [GoogleConfig.rulesScope] : [])).joined(separator: " ")), .init(name: "state", value: state),
            .init(name: "code_challenge", value: Data(SHA256.hash(data: Data(verifier.utf8))).base64URL), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "prompt", value: picksAccount ? "select_account consent" : "consent"),
        ]
        return parts.url!
    }

    /// The code from Google's reply, or nil if the reply doesn't belong to this request.
    func code(from callback: URL) -> String? {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state else { return nil }
        return items.first { $0.name == "code" }?.value
    }

    private static func random() -> String {
        Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64URL
    }
}

extension Data {
    var base64URL: String { base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }

    init?(base64URL text: String) {
        let base = text.replacing("-", with: "+").replacing("_", with: "/").replacing("=", with: "")
        self.init(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4))
    }
}

extension String {
    /// Stands for an account where its address mustn't be written. The same however the address is capitalised.
    var accountID: String { Data(SHA256.hash(data: Data(lowercased().utf8))).base64URL }
    func isSameAccount(as other: String) -> Bool { lowercased() == other.lowercased() }
}

struct SavedSignIn: Codable, Equatable, Sendable {
    var refreshToken: String
    var address: String
}

/// Named pieces of data. Tests use memory instead of the Keychain.
struct SecretItems: Sendable {
    /// Oldest first, or nil if they can't be read.
    var all: @Sendable () -> [(name: String, data: Data)]?
    /// Adds one or changes it. If that fails, what was there stays.
    var set: @Sendable (String, Data) -> Bool
    var remove: @Sendable (String) -> Bool

    static let keychain = SecretItems(all: Keychain.all, set: Keychain.set, remove: Keychain.remove)
}

/// Where the sign-ins are kept.
///
/// Each account has an item of its own, so nothing done to one can harm another. Earlier versions had room for only one,
/// in an item called "sign-in". That account simply stays in it, so there is no move that could fail halfway.
struct SignInStorage: Sendable {
    private static let current = "current"
    private let items: SecretItems
    /// Reading and then writing has to be one step, because each account's renewals run by themselves.
    private let lock = NSLock()

    static let keychain = SignInStorage(items: .keychain)
    init(items: SecretItems) { self.items = items }

    private func kept() -> [(name: String, signIn: SavedSignIn)]? {
        items.all()?.filter { $0.name != Self.current }.compactMap { item in (try? JSONDecoder().decode(SavedSignIn.self, from: item.data)).map { (item.name, $0) } }
    }

    private func put(_ signIn: SavedSignIn) -> Bool {
        guard let kept = kept(), let data = try? JSONEncoder().encode(signIn) else { return false }
        return items.set(kept.first { $0.signIn.address.isSameAccount(as: signIn.address) }?.name ?? "account " + signIn.address.lowercased(), data)
    }

    /// Every account's, in the order they were added. Nil if they can't be read, such as before the device has been
    /// unlocked for the first time, which is not the same as there being none.
    func read() -> [SavedSignIn]? { lock.withLock { kept()?.map(\.signIn) } }

    /// Adds an account, or replaces the sign-in of the same one.
    func save(_ signIn: SavedSignIn) -> Bool { lock.withLock { put(signIn) } }

    /// Only if the sign-in it renews is still there. By now the account may have been signed out, or signed in again.
    func renew(_ used: SavedSignIn, with new: SavedSignIn) {
        lock.withLock { if kept()?.contains(where: { $0.signIn == used }) == true { _ = put(new) } }
    }

    func delete(_ address: String) -> Bool {
        lock.withLock {
            guard let kept = kept() else { return false }
            return kept.filter { $0.signIn.address.isSameAccount(as: address) }.allSatisfy { items.remove($0.name) }
        }
    }

    /// The account used last. An address, so it is kept here and not with the settings.
    func lastUsed() -> String? { lock.withLock { items.all()?.first { $0.name == Self.current }.map { String(decoding: $0.data, as: UTF8.self) } } }
    func setLastUsed(_ address: String?) {
        lock.withLock { if let address { _ = items.set(Self.current, Data(address.utf8)) } else { _ = items.remove(Self.current) } }
    }
}

/// Hands out short-lived access tokens for one signed-in account.
///
/// Each account gets its own object. A new sign-in is checked before it replaces anything, so work begun
/// on one account can never be finished on another.
actor GoogleAuth {
    private let config: GoogleConfig
    private let session: URLSession
    /// Nil until the account has been accepted, and again after signing out.
    private var storage: SignInStorage?
    private var saved: SavedSignIn?
    private var access: (token: String, expires: Date)?
    /// What the person agreed to, as Google says each time it hands out a token.
    private var granted: Set<Substring> = []
    private var refreshing: Task<String, any Error>?

    init(config: GoogleConfig, saved: SavedSignIn, storage: SignInStorage, session: URLSession = .shared) {
        self.config = config
        self.saved = saved
        self.storage = storage
        self.session = session
    }

    private init(config: GoogleConfig, session: URLSession, reply: TokenReply, refreshToken: String) {
        self.config = config
        self.session = session
        saved = SavedSignIn(refreshToken: refreshToken, address: "")
        access = (reply.access_token, .now + reply.expires_in)
        granted = reply.scopes
    }

    fileprivate struct TokenReply: Decodable {
        let access_token: String, expires_in: Double, refresh_token: String?, scope: String?
        var scopes: Set<Substring> { Set(scope?.split(separator: " ") ?? []) }
    }

    /// Turns Google's code into a sign-in that isn't saved or used by anything yet.
    static func candidate(for request: SignInRequest, code: String, session: URLSession = .shared) async throws -> GoogleAuth {
        let reply = try await token(["grant_type": "authorization_code", "code": code, "code_verifier": request.verifier, "redirect_uri": request.config.redirectURI],
                                    request.config, session, rejected: .signInRejected)
        guard reply.scopes.contains(Substring(GoogleConfig.scope)) else { throw MailError.missingPermission }
        guard let refresh = reply.refresh_token else { throw MailError.badResponse }
        return GoogleAuth(config: request.config, session: session, reply: reply, refreshToken: refresh)
    }

    /// Takes on its account, once that is known. Returns what to save, which is up to the caller, so that nothing
    /// can happen between deciding to save it and doing so.
    func accept(address: String, in storage: SignInStorage) throws -> SavedSignIn {
        guard var saved else { throw MailError.signInExpired }
        saved.address = address
        self.saved = saved
        self.storage = storage
        return saved
    }

    func accessToken(replacing rejected: String? = nil) async throws -> String {
        if let access, access.expires > .now + 60, access.token != rejected { return access.token }
        if let refreshing { return try await refreshing.value }
        guard let saved else { throw MailError.signInExpired }
        let task = Task { try await refresh(saved) }
        refreshing = task
        defer { if refreshing == task { refreshing = nil } }
        return try await task.value
    }

    private func refresh(_ used: SavedSignIn) async throws -> String {
        let reply = try await Self.token(["grant_type": "refresh_token", "refresh_token": used.refreshToken], config, session, rejected: .signInExpired)
        // Signed out while Google was answering.
        guard saved?.refreshToken == used.refreshToken else { throw MailError.signInExpired }
        if let new = reply.refresh_token {
            saved?.refreshToken = new
            if let saved { storage?.renew(used, with: saved) }
        }
        access = (reply.access_token, .now + reply.expires_in)
        granted = reply.scopes
        return reply.access_token
    }

    /// Whether the person let the app set sender rules, as Google said with the last token.
    var allowsRules: Bool { granted.contains(Substring(GoogleConfig.rulesScope)) }

    /// A token for the profile photo, or nil if the person hasn't allowed that.
    func photoToken() async -> String? {
        guard let token = try? await accessToken(), granted.contains(Substring(GoogleConfig.photoScope)) else { return nil }
        return token
    }

    /// For when another account is opened. A renewal on its way is still saved, or this account could have to sign in again.
    func rest() async {
        if let refreshing { _ = try? await refreshing.value }
        retire()
    }

    /// Stops this object being used, without touching what is saved. For when another sign-in takes over.
    func retire() {
        saved = nil
        access = nil
        storage = nil
        refreshing?.cancel()
        refreshing = nil
    }

    /// Forgets the account on this device first, so signing out works offline, then tells Google.
    /// Returns false if the device couldn't delete it.
    func signOut() async -> Bool {
        let token = saved?.refreshToken, deleted = saved.flatMap { storage?.delete($0.address) } ?? true
        retire()
        if let token { _ = try? await Self.post("https://oauth2.googleapis.com/revoke", ["token": token], session) }
        return deleted
    }

    private static func token(_ fields: [String: String], _ config: GoogleConfig, _ session: URLSession, rejected: MailError) async throws -> TokenReply {
        let (data, status) = try await post("https://oauth2.googleapis.com/token", fields.merging(["client_id": config.clientID]) { a, _ in a }, session)
        if status == 400 || status == 401 { throw rejected }
        guard status == 200 else { throw MailError.server(status) }
        guard let reply = try? JSONDecoder().decode(TokenReply.self, from: data) else { throw MailError.badResponse }
        return reply
    }

    private static func post(_ url: String, _ fields: [String: String], _ session: URLSession) async throws -> (Data, Int) {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let safe = CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))
        request.httpBody = Data(fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")" }.joined(separator: "&").utf8)
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error as URLError where error.neverConnected { throw MailError.offline }
        catch is URLError { throw Task.isCancelled ? CancellationError() : MailError.noAnswer }
    }
}

private enum Keychain {
    private static var service: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "io.github.blurbery.opalmail.google"] }
    private static func query(_ name: String, _ more: [CFString: Any] = [:]) -> CFDictionary { service.merging([kSecAttrAccount: name]) { a, _ in a }.merging(more) { a, _ in a } as CFDictionary }

    @Sendable static func all() -> [(name: String, data: Data)]? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(service.merging([kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true, kSecReturnData: true]) { a, _ in a } as CFDictionary, &found)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = found as? [[String: Any]] else { return nil }
        func date(_ item: [String: Any]) -> Date { item[kSecAttrCreationDate as String] as? Date ?? .distantPast }
        return items.sorted { date($0) < date($1) }.compactMap { item in
            guard let name = item[kSecAttrAccount as String] as? String, let data = item[kSecValueData as String] as? Data else { return nil }
            return (name, data)
        }
    }

    /// Changes an item where it is, because deleting it first could lose it.
    @Sendable static func set(_ name: String, _ data: Data) -> Bool {
        let values: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query(name), values as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound && SecItemAdd(query(name, values), nil) == errSecSuccess
    }

    @Sendable static func remove(_ name: String) -> Bool { [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query(name))) }
}
