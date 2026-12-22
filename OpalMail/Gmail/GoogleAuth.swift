import CryptoKit
import Foundation
import Security

/// The Google project this build signs in through. Each builder supplies their own client ID.
struct GoogleConfig: Sendable {
    static let scope = "https://www.googleapis.com/auth/gmail.modify"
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
    let state = Self.random()
    let verifier = Self.random()

    var url: URL {
        var parts = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        parts.queryItems = [
            .init(name: "client_id", value: config.clientID), .init(name: "redirect_uri", value: config.redirectURI),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: GoogleConfig.scope), .init(name: "state", value: state),
            .init(name: "code_challenge", value: Data(SHA256.hash(data: Data(verifier.utf8))).base64URL), .init(name: "code_challenge_method", value: "S256"),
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

/// Keeps the refresh token in the Keychain and hands out short-lived access tokens.
actor GoogleAuth {
    private let config: GoogleConfig
    private var access: (token: String, expires: Date)?
    private var refreshing: Task<String, any Error>?

    init(config: GoogleConfig) { self.config = config }

    static var hasSavedSignIn: Bool { Keychain.read() != nil }

    private struct TokenReply: Decodable {
        let access_token: String, expires_in: Double, refresh_token: String?, scope: String?
    }

    func finish(_ request: SignInRequest, code: String) async throws {
        let reply = try await token(["grant_type": "authorization_code", "code": code, "code_verifier": request.verifier, "redirect_uri": config.redirectURI])
        guard reply.scope?.split(separator: " ").contains(Substring(GoogleConfig.scope)) == true else { throw MailError.missingPermission }
        guard let refresh = reply.refresh_token, Keychain.save(refresh) else { throw MailError.badResponse }
        access = (reply.access_token, .now + reply.expires_in)
    }

    func accessToken(replacing rejected: String? = nil) async throws -> String {
        if let access, access.expires > .now + 60, access.token != rejected { return access.token }
        if let refreshing { return try await refreshing.value }
        let task = Task { try await refresh() }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func refresh() async throws -> String {
        guard let saved = Keychain.read() else { throw MailError.signInExpired }
        let reply = try await token(["grant_type": "refresh_token", "refresh_token": saved])
        access = (reply.access_token, .now + reply.expires_in)
        return reply.access_token
    }

    func signOut() async {
        if let saved = Keychain.read() { _ = try? await post("https://oauth2.googleapis.com/revoke", ["token": saved]) }
        Keychain.delete()
        access = nil
    }

    private func token(_ fields: [String: String]) async throws -> TokenReply {
        let (data, status) = try await post("https://oauth2.googleapis.com/token", fields.merging(["client_id": config.clientID]) { a, _ in a })
        // Google answers 400 invalid_grant when a sign-in has expired or been revoked.
        if status == 400 || status == 401 { throw MailError.signInExpired }
        guard status == 200 else { throw MailError.server(status) }
        guard let reply = try? JSONDecoder().decode(TokenReply.self, from: data) else { throw MailError.badResponse }
        return reply
    }

    private func post(_ url: String, _ fields: [String: String]) async throws -> (Data, Int) {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let safe = CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))
        request.httpBody = Data(fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")" }.joined(separator: "&").utf8)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error as URLError where error.code == .notConnectedToInternet { throw MailError.offline }
    }
}

private enum Keychain {
    private static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "io.github.blurbery.opalmail.google", kSecAttrAccount: "refresh-token"]
    }

    static func read() -> String? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { a, _ in a } as CFDictionary, &item)
        return status == errSecSuccess ? (item as? Data).map { String(decoding: $0, as: UTF8.self) } : nil
    }

    static func save(_ token: String) -> Bool {
        delete()
        let values: [CFString: Any] = [kSecValueData: Data(token.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        return SecItemAdd(query.merging(values) { a, _ in a } as CFDictionary, nil) == errSecSuccess
    }

    static func delete() { SecItemDelete(query as CFDictionary) }
}
