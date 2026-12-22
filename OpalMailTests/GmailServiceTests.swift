import Foundation
import Synchronization
import Testing
@testable import OpalMail

/// Stands in for Google's servers.
final class FakeServer: URLProtocol {
    struct Reply { var status = 200, body = "{}", error: URLError.Code? }
    struct Call { let method: String, url: URL, body: String }
    static let state = Mutex<(handler: @Sendable (Call) -> Reply, calls: [Call])>(({ _ in Reply() }, []))

    static func session(_ handler: @escaping @Sendable (Call) -> Reply) -> URLSession {
        state.withLock { $0 = (handler, []) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeServer.self]
        return URLSession(configuration: config)
    }
    static var calls: [Call] { state.withLock { $0.calls } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(buffer, count: count) }
        }
        let call = Call(method: request.httpMethod ?? "", url: request.url!, body: String(decoding: body, as: UTF8.self))
        let reply = Self.state.withLock { state in state.calls.append(call); return state.handler(call) }
        if let error = reply.error { client?.urlProtocol(self, didFailWithError: URLError(error)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class MemoryToken: Sendable {
    let value: Mutex<String?>
    init(_ token: String?) { value = Mutex(token) }
    var storage: TokenStorage {
        TokenStorage(read: { self.value.withLock { $0 } }, save: { new in self.value.withLock { $0 = new }; return true }, delete: { self.value.withLock { $0 = nil } })
    }
}

@Suite(.serialized)
struct GmailServiceTests {
    private let config = GoogleConfig(clientID: "123-abc.apps.googleusercontent.com")!
    private static let token = "{\"access_token\":\"fresh\",\"expires_in\":3600}"

    private func service(_ handler: @escaping @Sendable (FakeServer.Call) -> FakeServer.Reply) -> GmailService {
        let session = FakeServer.session { $0.url.path() == "/token" ? .init(body: Self.token) : handler($0) }
        return GmailService(auth: GoogleAuth(config: config, storage: MemoryToken("saved").storage, session: session), session: session, retryDelay: .milliseconds(1))
    }
    private var gmailCalls: [FakeServer.Call] { FakeServer.calls.filter { $0.url.host() == "gmail.googleapis.com" } }

    @Test func searchKeepsPlusSigns() async throws {
        _ = try await service { _ in .init() }.search("alice+receipts@example.com c++ a&b", pageToken: nil)
        #expect(gmailCalls[0].url.query(percentEncoded: true)?.contains("q=alice%2Breceipts@example.com%20c%2B%2B%20a%26b") == true)
    }

    @Test func unreadMessagesAreCollectedFromEveryPage() async throws {
        let ids = try await service { call in
            .init(body: call.url.query()?.contains("pageToken=2") == true ? "{\"messages\":[{\"id\":\"c\"}]}" : "{\"messages\":[{\"id\":\"a\"},{\"id\":\"b\"}],\"nextPageToken\":\"2\"}")
        }.unreadMessageIDs(in: .primary)
        #expect(ids == ["a", "b", "c"])
    }

    @Test func unchangedConversationsAreNotFetchedTwice() async throws {
        let gmail = service { call in
            call.url.path().hasSuffix("/threads") ? .init(body: "{\"threads\":[{\"id\":\"t\",\"historyId\":\"9\"}]}") : .init(body: "{\"id\":\"t\",\"messages\":[{\"id\":\"m\",\"labelIds\":[\"INBOX\"]}]}")
        }
        #expect(try await gmail.threads(in: .primary, pageToken: nil).threads.count == 1)
        #expect(try await gmail.threads(in: .primary, pageToken: nil).threads.count == 1)
        #expect(gmailCalls.filter { $0.url.path().hasSuffix("/threads/t") }.count == 1)
    }

    @Test func fetchesLongBodies() async throws {
        let messages = try await service { call in
            call.url.path().contains("/attachments/big") ? .init(body: "{\"data\":\"\(Data("Long".utf8).base64URL)\"}")
                : .init(body: "{\"id\":\"t\",\"messages\":[{\"id\":\"m\",\"payload\":{\"mimeType\":\"text/plain\",\"body\":{\"attachmentId\":\"big\",\"size\":4}}}]}")
        }.messages(in: "t")
        #expect(messages.first?.text == "Long")
    }

    @Test func waitsAndRetriesWhenLimited() async throws {
        let replies = [(429, "{}"), (403, "{\"reason\":\"userRateLimitExceeded\"}"), (503, "{}"), (200, "{\"emailAddress\":\"me@example.com\"}")]
        let turn = Counter()
        let address = try await service { _ in let reply = replies[turn.next()]; return .init(status: reply.0, body: reply.1) }.address()
        #expect(address == "me@example.com" && gmailCalls.count == 4)
    }

    @Test func renewsTheSignInOnce() async {
        await #expect(throws: MailError.signInExpired) { try await service { _ in .init(status: 401) }.address() }
        #expect(gmailCalls.count == 2)
    }

    @Test(arguments: ["insufficientPermissions", "ACCESS_TOKEN_SCOPE_INSUFFICIENT"])
    func missingPermission(reason: String) async {
        await #expect(throws: MailError.missingPermission) { try await service { _ in .init(status: 403, body: reason) }.address() }
    }

    @Test func neverSendsTwice() async {
        let draft = Draft(to: "a@example.com")
        await #expect(throws: MailError.maybeSent) { try await service { _ in .init(status: 503) }.send(draft) }
        #expect(gmailCalls.count == 1)
        await #expect(throws: MailError.maybeSent) { try await service { _ in .init(error: .networkConnectionLost) }.send(draft) }
        #expect(gmailCalls.count == 1)
        await #expect(throws: MailError.offline) { try await service { _ in .init(error: .notConnectedToInternet) }.send(draft) }
    }

    // MARK: Signing in and out

    @Test func signInAddressAndReply() {
        #expect(config.redirectURI == "com.googleusercontent.apps.123-abc:/oauth2redirect")
        #expect(GoogleConfig(clientID: "") == nil && GoogleConfig(clientID: "000000000000-example.apps.googleusercontent.com") == nil)
        let request = SignInRequest(config: config)
        #expect(request.code(from: URL(string: "\(config.redirectURI)?state=\(request.state)&code=ok")!) == "ok")
        #expect(request.code(from: URL(string: "\(config.redirectURI)?state=other&code=bad")!) == nil)
    }

    @Test func signInNeedsPermissionAndAcceptedClient() async {
        let saved = MemoryToken(nil), request = SignInRequest(config: config)
        func finish(_ reply: FakeServer.Reply) async throws {
            try await GoogleAuth(config: config, storage: saved.storage, session: FakeServer.session { _ in reply }).finish(request, code: "c")
        }
        await #expect(throws: MailError.signInRejected) { try await finish(.init(status: 400)) }
        await #expect(throws: MailError.missingPermission) { try await finish(.init(body: "{\"access_token\":\"a\",\"expires_in\":1,\"refresh_token\":\"r\",\"scope\":\"email\"}")) }
        #expect(saved.value.withLock { $0 } == nil)
        await #expect(throws: Never.self) { try await finish(.init(body: "{\"access_token\":\"a\",\"expires_in\":3600,\"refresh_token\":\"r\",\"scope\":\"\(GoogleConfig.scope)\"}")) }
        #expect(saved.value.withLock { $0 } == "r")
    }

    @Test func requestsShareOneRenewal() async throws {
        let auth = GoogleAuth(config: config, storage: MemoryToken("saved").storage, session: FakeServer.session { _ in .init(body: Self.token) })
        async let one = auth.accessToken(), two = auth.accessToken(), three = auth.accessToken()
        #expect(try await [one, two, three] == ["fresh", "fresh", "fresh"])
        #expect(FakeServer.calls.count == 1)
    }

    @Test func signingOutWorksOffline() async {
        let saved = MemoryToken("saved")
        let auth = GoogleAuth(config: config, storage: saved.storage, session: FakeServer.session { _ in .init(error: .notConnectedToInternet) })
        await auth.signOut()
        #expect(saved.value.withLock { $0 } == nil)
        await #expect(throws: MailError.signInExpired) { try await auth.accessToken() }
    }

    @Test func deviceForgetsBeforeGoogleIsTold() async {
        let saved = MemoryToken("saved"), stillSaved = Counter()
        let auth = GoogleAuth(config: config, storage: saved.storage, session: FakeServer.session { _ in if saved.value.withLock({ $0 }) != nil { _ = stillSaved.next() }; return .init() })
        await auth.signOut()
        #expect(FakeServer.calls.count == 1 && stillSaved.next() == 0)
    }
}

private final class Counter: Sendable {
    private let value = Mutex(0)
    func next() -> Int { value.withLock { $0 += 1; return $0 - 1 } }
}
