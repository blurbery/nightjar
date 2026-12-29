import Foundation
import Synchronization
import Testing
@testable import Nightjar

/// Stands in for Google's servers.
final class FakeServer: URLProtocol {
    /// `delay` holds one reply back without holding up others, as a real connection does.
    struct Reply { var status = 200, body = "{}", error: URLError.Code?, delay: TimeInterval = 0, redirect: String? }
    struct Call { let method: String, url: URL, body: String, authorization: String? }
    /// One server per session, so requests left over from another test can't be mistaken for this one's.
    private static let state = Mutex<(servers: [String: (handler: @Sendable (Call) -> Reply, calls: [Call])], latest: String)>(([:], ""))

    static func session(_ handler: @escaping @Sendable (Call) -> Reply) -> URLSession {
        let id = UUID().uuidString
        state.withLock { $0.servers[id] = (handler, []); $0.latest = id }
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Test-Server": id]
        config.protocolClasses = [FakeServer.self]
        return URLSession(configuration: config)
    }
    /// What the most recently made server was asked.
    static var calls: [Call] { state.withLock { $0.servers[$0.latest]?.calls ?? [] } }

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
        let call = Call(method: request.httpMethod ?? "", url: request.url!, body: String(decoding: body, as: UTF8.self), authorization: request.value(forHTTPHeaderField: "Authorization"))
        let id = request.value(forHTTPHeaderField: "X-Test-Server") ?? ""
        let handler = Self.state.withLock { state in state.servers[id]?.calls.append(call); return state.servers[id]?.handler }
        let reply = handler?(call) ?? Reply(status: 599)
        if reply.delay > 0 {
            nonisolated(unsafe) let request = self
            DispatchQueue.global().asyncAfter(deadline: .now() + reply.delay) { request.answer(reply) }
        } else { answer(reply) }
    }

    private func answer(_ reply: Reply) {
        if let error = reply.error { client?.urlProtocol(self, didFailWithError: URLError(error)); return }
        if let target = reply.redirect.flatMap(URL.init) {
            let response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
            var next = request
            next.url = target
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Stands in for the Keychain.
final class MemoryStorage: Sendable {
    struct State { var items: [(name: String, data: Data)], canWrite = true, canRead = true }
    let state: Mutex<State>
    /// The first one is where versions with room for only one account kept it.
    init(_ saved: SavedSignIn...) {
        state = Mutex(State(items: saved.enumerated().map { ($0 == 0 ? "sign-in" : "account " + $1.address, try! JSONEncoder().encode($1)) }))
    }
    var names: [String] { state.withLock { $0.items.map(\.name) } }
    var all: [SavedSignIn] { storage.read() ?? [] }
    var saved: SavedSignIn? { all.first }
    func setReadable(_ canRead: Bool) { state.withLock { $0.canRead = canRead } }
    func setWritable(_ canWrite: Bool) { state.withLock { $0.canWrite = canWrite } }
    var storage: SignInStorage { SignInStorage(items: items) }
    var items: SecretItems {
        SecretItems(all: { self.state.withLock { $0.canRead ? $0.items : nil } }, set: { name, data in
            self.state.withLock { state in
                guard state.canWrite else { return false }
                if let index = state.items.firstIndex(where: { $0.name == name }) { state.items[index].data = data } else { state.items.append((name, data)) }
                return true
            }
        }, remove: { name in
            self.state.withLock { state in
                guard state.canWrite else { return false }
                state.items.removeAll { $0.name == name }
                return true
            }
        })
    }
}

private let me = SavedSignIn(refreshToken: "saved", address: "me@example.com")

/// A Primary with 200 unread conversations of two emails each. It remembers changes and has a history, as Gmail does.
final class LivingMailbox: Sendable {
    struct State {
        var threads = (0..<200).map { ["m\($0 * 2)", "m\($0 * 2 + 1)"] }, labels: [String: Set<String>] = [:], history: [String] = [], fetched: [String] = []
        /// Does what it is asked, but never says so.
        var losesAnswers = false
        /// Says that nothing has happened, or shows only this many changes.
        var hidesHistory = false, showsHistory: Int?
        /// Has had too many requests, answers changes only after a while, or can't answer this at all.
        var isLimited = false, answersChangesLate = false, broken: String?
        /// Doesn't remember that far back.
        var forgot = false
        /// Answers for this conversation come late, with what was true when it was asked for.
        var slow: String?
        func labels(of id: String) -> Set<String> { labels[id] ?? ["INBOX", "UNREAD"] }
        func thread(of id: String) -> Int { threads.firstIndex { $0.contains(id) } ?? 0 }
        mutating func change(_ ids: [String], add: [String], remove: [String]) {
            for id in ids {
                labels[id] = labels(of: id).subtracting(remove).union(add)
                for (name, list) in [("labelsAdded", add), ("labelsRemoved", remove)] where !list.isEmpty {
                    history.append("{\"\(name)\":[{\"message\":{\"id\":\"\(id)\",\"threadId\":\"t\(thread(of: id))\"},\"labelIds\":[\(list.map { "\"\($0)\"" }.joined(separator: ","))]}]}")
                }
            }
        }
    }
    private let state = Mutex(State())
    var fetched: [String] { state.withLock { $0.fetched } }
    func set(_ work: (inout State) -> Void) { state.withLock { work(&$0) } }
    func change(_ ids: [String], add: [String] = [], remove: [String] = []) { set { $0.change(ids, add: add, remove: remove) } }
    func reply(in thread: String) {
        set {
            $0.threads[Int(thread.dropFirst())!].append("new")
            $0.history.append("{\"messagesAdded\":[{\"message\":{\"id\":\"new\",\"threadId\":\"\(thread)\"}}]}")
        }
    }

    func answer(_ call: FakeServer.Call) -> FakeServer.Reply {
        let items = URLComponents(url: call.url, resolvingAgainstBaseURL: false)?.queryItems ?? [], id = call.url.lastPathComponent
        func number(_ name: String) -> Int { items.first { $0.name == name }?.value.flatMap { Int($0) } ?? 0 }
        return state.withLock { state in
            if state.isLimited { return .init(status: 429) }
            if state.broken == id { return .init(status: 503) }
            let shown = state.hidesHistory ? 0 : state.showsHistory ?? state.history.count
            switch id {
            case "profile": return .init(body: "{\"historyId\":\"\(shown)\"}")
            case "history":
                if state.forgot { return .init(status: 404) }
                let start = number("startHistoryId")
                return .init(body: "{\"historyId\":\"\(max(shown, start))\",\"history\":[\(state.history[start..<max(shown, start)].joined(separator: ","))]}")
            case "batchModify":
                struct Change: Decodable { let ids: [String], addLabelIds: [String], removeLabelIds: [String] }
                let change = try! JSONDecoder().decode(Change.self, from: Data(call.body.utf8))
                state.change(change.ids, add: change.addLabelIds, remove: change.removeLabelIds)
                return state.losesAnswers ? .init(error: .timedOut) : .init(body: "", delay: state.answersChangesLate ? 0.3 : 0)
            case "messages":
                let all = state.threads.enumerated().flatMap { place, ids in ids.map { ($0, place) } }, start = number("pageToken"), end = min(start + number("maxResults"), all.count)
                return .init(body: "{\"messages\":[\(all[start..<end].map { "{\"id\":\"\($0)\",\"threadId\":\"t\($1)\"}" }.joined(separator: ","))]\(end < all.count ? ",\"nextPageToken\":\"\(end)\"" : "")}")
            case "threads":
                // Fifty at a time, so this list and the one of emails drift apart. Every ID changes with the conversation in it.
                let start = number("pageToken"), end = min(start + number("maxResults"), 200)
                return .init(body: "{\"threads\":[\((start..<end).map { "{\"id\":\"t\($0)\",\"historyId\":\"\(state.threads[$0].map { state.labels(of: $0).sorted().joined() }.joined(separator: "-"))\"}" }.joined(separator: ","))]\(end < 200 ? ",\"nextPageToken\":\"\(end)\"" : "")}")
            default:
                state.fetched.append(id)
                let messages = state.threads[Int(id.dropFirst())!].map { "{\"id\":\"\($0)\",\"labelIds\":[\(state.labels(of: $0).map { "\"\($0)\"" }.joined(separator: ","))]}" }
                return .init(body: "{\"id\":\"\(id)\",\"messages\":[\(messages.joined(separator: ","))]}", delay: state.slow == id ? 0.3 : 0)
            }
        }
    }
}

@Suite(.serialized)
struct GmailServiceTests {
    private let config = GoogleConfig(clientID: "123-abc.apps.googleusercontent.com")!
    static let token = "{\"access_token\":\"fresh\",\"expires_in\":3600}"
    private static let photoToken = "{\"access_token\":\"fresh\",\"expires_in\":3600,\"scope\":\"\(GoogleConfig.scope) \(GoogleConfig.photoScope)\"}"

    func service(token: String = Self.token, pace: GmailService.Pace = .init(10_000, in: .seconds(60)), budget: GmailService.Budget = .init(window: .zero), _ handler: @escaping @Sendable (FakeServer.Call) -> FakeServer.Reply) -> GmailService {
        let session = FakeServer.session { $0.url.path() == "/token" ? .init(body: token) : handler($0) }
        return GmailService(auth: GoogleAuth(config: config, saved: me, storage: MemoryStorage(me).storage, session: session), session: session, retryDelay: .milliseconds(1), pace: pace, budget: budget)
    }
    /// Primary's list, the way Gmail gives it: the emails, newest first, and the conversations they are in.
    static func primary(_ call: FakeServer.Call, _ ids: String...) -> FakeServer.Reply? {
        let path = call.url.path()
        // Nothing ever happens in this account.
        if path.hasSuffix("/profile") || path.hasSuffix("/history") { return .init(body: "{\"historyId\":\"1\"}") }
        if path.hasSuffix("/threads") { return .init(body: "{\"threads\":[\(ids.map { "{\"id\":\"\($0)\",\"historyId\":\"1\"}" }.joined(separator: ","))]}") }
        guard path.hasSuffix("/messages"), call.url.query()?.contains("maxResults=40") == true else { return nil }
        return .init(body: "{\"messages\":[\(ids.map { "{\"id\":\"m\($0)\",\"threadId\":\"\($0)\"}" }.joined(separator: ","))]}")
    }
    private var gmailCalls: [FakeServer.Call] { FakeServer.calls.filter { $0.url.host() == "gmail.googleapis.com" } }

    /// Fetching ahead and checking a sender's emails share one allowance, or together they could use up Gmail's.
    @Test func backgroundWorkSharesOneAllowance() async throws {
        let service = service(pace: .init(13, in: .milliseconds(400))) { call in
            call.url.path().hasSuffix("/messages") ? .init(body: "{\"messages\":[{\"id\":\"a\"},{\"id\":\"b\"}]}") : .init(body: "{\"id\":\"t\"}")
        }
        let clock = ContinuousClock(), start = clock.now
        for id in ["1", "2"] { _ = try await service.messagesAhead(in: id) }
        _ = try? await service.messages(from: "sam@example.com", before: .now, inInbox: false, knowing: [])
        // Twelve are used, so only one of the two emails can be checked before the first has passed.
        #expect(clock.now - start >= .milliseconds(400))
    }

    @Test func categoriesWithoutATabAreFound() async throws {
        let folded = try await service { call in
            let query = call.url.query(percentEncoded: false) ?? "", isPrimary = query.contains("q=category:primary")
            func list(_ ids: Int...) -> FakeServer.Reply { .init(body: "{\"messages\":[\(ids.map { "{\"id\":\"\($0)\"}" }.joined(separator: ","))]}") }
            guard query.contains("labelIds=INBOX") else { return .init(status: 400) }
            if query.contains("CATEGORY_UPDATES") { return list(1, 2, 3) }
            // One was moved there a moment ago, and search hasn't noticed yet.
            if query.contains("CATEGORY_SOCIAL") { return isPrimary ? list(5) : list(5, 6, 7) }
            if query.contains("CATEGORY_FORUMS") { return isPrimary ? list(9) : list(9, 10) }
            return query.contains("CATEGORY_PROMOTIONS") && !isPrimary ? list(8) : .init()
        }.foldedCategories()
        // One of two in Forums, so nothing can be said about it.
        #expect(folded == ["CATEGORY_UPDATES": true, "CATEGORY_SOCIAL": false, "CATEGORY_PROMOTIONS": false])
    }

    @Test func searchKeepsPlusSigns() async throws {
        _ = try await service { _ in .init() }.search("alice+receipts@example.com c++ a&b", pageToken: nil)
        let search = try #require(gmailCalls.first { $0.url.path().hasSuffix("/messages") })
        #expect(search.url.query(percentEncoded: true)?.contains("q=alice%2Breceipts@example.com%20c%2B%2B%20a%26b") == true)
    }

    @Test(arguments: [("https://lh3.googleusercontent.com/a/x=s96-c", 200, true), ("https://evil.example.com/x.png", 200, false), ("http://lh3.googleusercontent.com/x", 200, false), ("https://lh3.googleusercontent.com/a/x=s96-c", 403, false)])
    func photoComesOnlyFromGoogle(picture: String, status: Int, works: Bool) async {
        let photo = await service(token: Self.photoToken) { call in
            call.url.path().hasSuffix("/userinfo") ? .init(status: status, body: "{\"picture\":\"\(picture)\"}") : .init(body: "image")
        }.photo()
        #expect((photo == Data("image".utf8)) == works)
        #expect(FakeServer.calls.contains { $0.url.absoluteString == "https://lh3.googleusercontent.com/a/x=s192-c" } == works)
        // The account's token goes only to Google's API.
        #expect(FakeServer.calls.filter { $0.authorization != nil }.map { $0.url.host() } == ["openidconnect.googleapis.com"])
    }

    /// The first try at a change works but its answer is lost, and the second is refused.
    @Test func aRefusalAfterALostAnswerIsStillUncertain() async throws {
        let tries = Mutex(0)
        let gmail = service { _ in tries.withLock { $0 += 1; return $0 == 1 ? .init(error: .networkConnectionLost) : .init(status: 400) } }
        await #expect(throws: MailError.refusedAfterTrying(400)) { try await gmail.modify(messageIDs: ["m"], change: LabelChange(add: ["TRASH"])) }
        #expect(MailError.refusedAfterTrying(400).mayHaveWorked && MailError.refusedAfterTrying(400).isRefusal)
    }

    @Test @MainActor func undoReversesAChangeWhoseAnswerWasLostInsideOneRequest() async throws {
        let changes = Mutex<[String]>([])
        let gmail = service { call in
            let path = call.url.path()
            if path.hasSuffix("/batchModify") {
                return changes.withLock { $0.append(call.body); return $0.count == 1 ? .init(error: .networkConnectionLost, delay: 0.2) : $0.count == 2 ? .init(status: 400) : .init() }
            }
            if let list = Self.primary(call, "t") { return list }
            if path.hasSuffix("/threads/t") { return .init(body: "{\"id\":\"t\",\"messages\":[{\"id\":\"m\",\"labelIds\":[\"INBOX\",\"CATEGORY_PERSONAL\"]}]}") }
            return .init()
        }
        let store = MailStore(service: gmail, address: "me@example.com", retryDelay: .seconds(600))
        await store.start()
        store.bin(store.threads)
        await eventually { changes.withLock { $0.count } == 1 }
        store.toast?.undo?()
        await store.settle()
        let last = try #require(changes.withLock { $0 }.dropFirst(2).first)
        #expect(last.contains("INBOX") && last.contains("removeLabelIds") && last.contains("TRASH"))
        #expect(store.threads.map(\.id) == ["t"])
    }

    @Test func aConversationThatHasGoneDoesNotStopTheRestLoading() async throws {
        let tries = Mutex(0)
        let page = try await service { call in
            let path = call.url.path()
            if let list = Self.primary(call, "gone", "t") { return list }
            if path.hasSuffix("/threads/gone") { return tries.withLock { $0 += 1; return $0 == 1 ? .init(error: .networkConnectionLost) : .init(status: 404) } }
            return .init(body: "{\"id\":\"t\",\"messages\":[{\"id\":\"m\",\"labelIds\":[\"INBOX\"]}]}")
        }.threads(in: .primary, pageToken: nil)
        #expect(page.threads.map(\.id) == ["t"])
    }

    @Test func labelsAreCreatedAndRenamed() async throws {
        let gmail = service { _ in .init(body: "{\"id\":\"L1\",\"name\":\"Bills\"}") }
        #expect(try await gmail.createLabel("Bills") == UserLabel(id: "L1", name: "Bills"))
        _ = try await gmail.renameLabel("L1", to: "Bills")
        #expect(gmailCalls.map { "\($0.method) \($0.url.path()) \($0.body)" } == ["POST /gmail/v1/users/me/labels {\"name\":\"Bills\"}", "PATCH /gmail/v1/users/me/labels/L1 {\"name\":\"Bills\"}"])
    }

    @Test(arguments: [(409, LabelProblem.taken("Inbox")), (400, .refused), (404, .gone)])
    func labelRefusalsArePlain(status: Int, problem: LabelProblem) async {
        await #expect(throws: problem) { try await service { _ in .init(status: status) }.createLabel("Inbox") }
        #expect(problem.errorDescription?.contains("error") == false)
    }

    /// The label was made but the answer was lost, so the second try finds the name in use.
    @Test @MainActor func aLabelMadeByALostRequestIsNotAClash() async throws {
        let tries = Mutex(0)
        let gmail = service { call in
            if call.method == "POST" { return tries.withLock { $0 += 1; return $0 == 1 ? .init(error: .networkConnectionLost) : .init(status: 409) } }
            return .init(body: call.url.path().hasSuffix("/labels") && tries.withLock({ $0 }) > 0 ? "{\"labels\":[{\"id\":\"L1\",\"name\":\"Bills\",\"type\":\"user\"}]}" : "{}")
        }
        #expect(try await MailStore(service: gmail, address: "me@example.com").createLabel("Bills") == UserLabel(id: "L1", name: "Bills"))
    }

    @Test func recentEmailsComeOnlyFromThatAddress() async throws {
        let emails = try await service { call in
            let path = call.url.path()
            if path.hasSuffix("/messages") { return .init(body: "{\"messages\":[{\"id\":\"m3\",\"threadId\":\"t2\"},{\"id\":\"m2\",\"threadId\":\"t1\"},{\"id\":\"m1\",\"threadId\":\"t1\"},{\"id\":\"x\",\"threadId\":\"gone\"}]}") }
            if path.hasSuffix("/gone") { return .init(status: 404) }
            func message(_ id: String, _ from: String, _ labels: String) -> String {
                "{\"id\":\"\(id)\",\"internalDate\":\"1000\",\"labelIds\":[\(labels)],\"payload\":{\"headers\":[{\"name\":\"From\",\"value\":\"\(from)\"},{\"name\":\"Subject\",\"value\":\"\(id)\"}]}}"
            }
            // The second only has the address as its name.
            return .init(body: path.hasSuffix("/t1") ? "{\"id\":\"t1\",\"messages\":[\(message("m1", "Sam <SAM@example.com>", "\"UNREAD\"")),\(message("m2", "\\\"sam@example.com\\\" <evil@example.org>", ""))]}"
                : "{\"id\":\"t2\",\"messages\":[\(message("m3", "sam@example.com", "\"INBOX\""))]}")
        }.recentEmails(from: "sam@example.com")
        #expect(emails.map(\.id) == ["m3", "m1"] && emails.map(\.isUnread) == [false, true] && emails.last?.subject == "m1")
        // The whole conversation, so archiving it from here covers all of it.
        #expect(emails.last?.thread.messages.map(\.id) == ["m1", "m2"])
        #expect(gmailCalls.allSatisfy { $0.method == "GET" } && gmailCalls.first?.url.query()?.contains("from:%22sam@example.com%22") == true)
    }

    @Test func whoYouWroteToComesFromSentAndAsksForNothingElse() async throws {
        let page = try await service { call in
            let path = call.url.path()
            if path.hasSuffix("/messages") { return .init(body: "{\"messages\":[{\"id\":\"old\"},{\"id\":\"gone\"},{\"id\":\"new\"}],\"nextPageToken\":\"n\"}") }
            if path.hasSuffix("/gone") { return .init(status: 404) }
            return .init(body: "{\"id\":\"m\",\"internalDate\":\"\(path.hasSuffix("/new") ? 2000 : 1000)\",\"payload\":{\"headers\":[{\"name\":\"To\",\"value\":\"Sam <sam@example.com>, \\\"evil@example.com\\\" <leo@example.com>\"},{\"name\":\"Bcc\",\"value\":\"b@example.com\"}]}}")
        }.sentEmails(pageToken: "p")
        #expect(page.next == "n" && page.emails.map(\.date.timeIntervalSince1970) == [2, 1] && page.emails.first?.people.map(\.address) == ["sam@example.com", "leo@example.com", "b@example.com"])
        let list = gmailCalls.first?.url.query() ?? "", others = gmailCalls.dropFirst().compactMap { $0.url.query() }
        #expect(list.contains("labelIds=SENT") && list.contains("pageToken=p") && gmailCalls.allSatisfy { $0.method == "GET" })
        #expect(others.count == 3 && others.allSatisfy { $0.contains("format=metadata") && $0.contains("metadataHeaders=Bcc") && !$0.contains("Subject") && !$0.contains("snippet") })
    }

    // MARK: Sender rules

    @Test func onlyPlainSenderRulesAreRead() async throws {
        let others = [
            "{\"id\":\"1\",\"criteria\":{\"from\":\"a@example.com\",\"subject\":\"Sale\"},\"action\":{\"addLabelIds\":[\"L\"]}}", "{\"id\":\"2\",\"criteria\":{\"from\":\"a@example.com OR b@example.com\"},\"action\":{\"addLabelIds\":[\"L\"]}}",
            "{\"id\":\"3\",\"criteria\":{\"from\":\"a@example.com\",\"hasAttachment\":true},\"action\":{\"addLabelIds\":[\"L\"]}}", "{\"id\":\"4\",\"criteria\":{\"from\":\"example.com\"},\"action\":{\"addLabelIds\":[\"L\"]}}",
            "{\"id\":\"5\",\"criteria\":{\"from\":\"a@example.com\"},\"action\":{\"addLabelIds\":[\"TRASH\"]}}", "{\"id\":\"6\",\"criteria\":{\"from\":\"a@example.com\"},\"action\":{\"addLabelIds\":[\"L\",\"STARRED\"]}}",
            "{\"id\":\"7\",\"criteria\":{\"from\":\"a@example.com\"},\"action\":{\"addLabelIds\":[\"L\"],\"removeLabelIds\":[\"INBOX\",\"UNREAD\"]}}", "{\"id\":\"8\",\"criteria\":{\"from\":\"a@example.com\"},\"action\":{\"addLabelIds\":[\"L\"],\"forward\":\"b@example.com\"}}",
            "{\"id\":\"9\",\"criteria\":{\"from\":\"a@example.com\"},\"action\":{\"removeLabelIds\":[\"INBOX\"]}}", "{\"id\":\"10\",\"criteria\":{\"from\":\"a@example.com\",\"somethingNew\":\"x\"},\"action\":{\"addLabelIds\":[\"L\"]}}", "{\"id\":\"11\"}",
        ]
        // Real words to look for, which only look like Gmail's way of saying nothing.
        let words = ["subject", "query", "negatedQuery", "to"].map { "{\"id\":\"w\",\"criteria\":{\"from\":\"a@example.com\",\"\($0)\":\"unspecified\"},\"action\":{\"addLabelIds\":[\"L\"]}}" }
        let ours = ["{\"id\":\"a\",\"criteria\":{\"from\":\"a@example.com\",\"hasAttachment\":false,\"sizeComparison\":\"unspecified\",\"size\":0,\"query\":\"\"},\"action\":{\"addLabelIds\":[\"L\"],\"removeLabelIds\":[\"INBOX\"]}}",
                    "{\"id\":\"b\",\"criteria\":{\"from\":\"b@example.com\"},\"action\":{\"addLabelIds\":[\"CATEGORY_SOCIAL\"]}}"]
        let rules = try await service { _ in .init(body: "{\"filter\":[\((others + words + ours).joined(separator: ","))]}") }.rules()
        #expect(rules == [SenderRule(id: "a", address: "a@example.com", labelID: "L", skipsInbox: true), SenderRule(id: "b", address: "b@example.com", labelID: "CATEGORY_SOCIAL", skipsInbox: false)])
        #expect(try await service { _ in .init() }.rules().isEmpty)
    }

    @Test func rulesAreMadeAsGmailExpects() async throws {
        let gmail = service { _ in .init(body: "{\"id\":\"f\",\"criteria\":{\"from\":\"a@example.com\"},\"action\":{\"addLabelIds\":[\"L\"],\"removeLabelIds\":[\"INBOX\"]}}") }
        let rule = try #require(SenderRule(from: "a@example.com", to: .label(id: "L")))
        #expect(try await gmail.createRule(rule).id == "f")
        try await gmail.deleteRule("f")
        #expect(gmailCalls.map { "\($0.method) \($0.url.path())" } == ["POST /gmail/v1/users/me/settings/filters", "DELETE /gmail/v1/users/me/settings/filters/f"])
        let body = try #require(JSONSerialization.jsonObject(with: Data(gmailCalls[0].body.utf8)) as? [String: [String: Any]])
        #expect(body["criteria"] as? [String: String] == ["from": "a@example.com"] && body["action"] as? [String: [String]] == ["addLabelIds": ["L"], "removeLabelIds": ["INBOX"]])
        let category = try #require(SenderRule(from: "a@example.com", to: .social))
        #expect(category.labelID == "CATEGORY_SOCIAL" && !category.skipsInbox && SenderRule(from: "a@example.com", to: .starred) == nil && SenderRule(from: "nobody", to: .social) == nil)
        // One that has already gone is as good as deleted.
        try await service { _ in .init(status: 404) }.deleteRule("f")
    }

    /// Making a rule twice would leave two.
    @Test(arguments: [(true, true), (false, true), (true, false)])
    func aRuleWhoseAnswerWasLostIsLookedForFirst(wasMade: Bool, canLook: Bool) async throws {
        let tries = Mutex(0), made = "{\"id\":\"f\",\"criteria\":{\"from\":\"a@example.com\"},\"action\":{\"addLabelIds\":[\"CATEGORY_SOCIAL\"]}}"
        let gmail = service { call in
            if call.method == "POST" { return tries.withLock { $0 += 1; return $0 == 1 ? .init(error: .networkConnectionLost) : .init(body: made) } }
            return canLook ? .init(body: wasMade ? "{\"filter\":[\(made)]}" : "{}") : .init(status: 400)
        }
        let rule = try #require(SenderRule(from: "a@example.com", to: .social))
        if wasMade && canLook { #expect(try await gmail.createRule(rule).id == "f") } else { await #expect(throws: MailError.ruleUncertain) { try await gmail.createRule(rule) } }
        // Not even when it isn't listed yet, because it may only be slow to appear.
        #expect(tries.withLock { $0 } == 1)
    }

    @Test func rulesWithoutPermissionDoNotAskForANewSignIn() async {
        let gmail = service { _ in .init(status: 403, body: "ACCESS_TOKEN_SCOPE_INSUFFICIENT") }
        await #expect(throws: MailError.rulesNotAllowed) { try await gmail.rules() }
        #expect(!MailError.rulesNotAllowed.needsSignIn && gmail.asksBeforeRules)
    }

    @Test func someonesEmailsAreFoundWithTheLabelsTheyHave() async throws {
        let labels = ["m1": "\"INBOX\",\"UNREAD\"", "m2": "\"L\"", "like": "\"INBOX\"", "spam": "\"SPAM\"", "draft": "\"DRAFT\""]
        let found = try await service { call in
            let query = call.url.query() ?? "", path = call.url.path(), id = call.url.lastPathComponent
            if path.hasSuffix("/messages") {
                return .init(body: query.contains("pageToken=2") ? "{\"messages\":[{\"id\":\"m2\"},{\"id\":\"like\"},{\"id\":\"spam\"},{\"id\":\"draft\"},{\"id\":\"gone\"}]}" : "{\"messages\":[{\"id\":\"m1\"}],\"nextPageToken\":\"2\"}")
            }
            guard let has = labels[id] else { return .init(status: 404) }
            return .init(body: "{\"id\":\"\(id)\",\"labelIds\":[\(has)],\"payload\":{\"headers\":[{\"name\":\"From\",\"value\":\"\(id == "like" ? "a@example.com.test" : "A <a@example.com>")\"}]}}")
        }.messages(from: "a@example.com", before: Date(timeIntervalSince1970: 1000), inInbox: false, knowing: ["INBOX", "L"])
        // The address that only looks alike is left alone.
        #expect(found == [MessageRef(id: "m1", labels: ["INBOX"]), MessageRef(id: "m2", labels: ["L"])])
        let query = gmailCalls.first?.url.query(percentEncoded: false) ?? ""
        #expect(query.contains("from:\"a@example.com\" -in:drafts -in:chats before:1000") && !query.contains("includeSpamTrash") && gmailCalls.allSatisfy { $0.method == "GET" })
    }

    /// However far down the list they are.
    @Test func strangersAreLeftOutOfALongList() async throws {
        let all = (0..<450).map { "{\"id\":\"\($0)\"}" }.joined(separator: ",")
        let found = try await service { call in
            if call.url.path().hasSuffix("/messages") { return .init(body: "{\"messages\":[\(all)]}") }
            return .init(body: "{\"id\":\"x\",\"labelIds\":[\"INBOX\"],\"payload\":{\"headers\":[{\"name\":\"From\",\"value\":\"\(["7", "440"].contains(call.url.lastPathComponent) ? "a@example.com.test" : "a@example.com")\"}]}}")
        }.messages(from: "a@example.com", before: .now, inInbox: true, knowing: [])
        let wanted: [String] = (0..<450).filter { $0 != 7 && $0 != 440 }.map { String($0) }
        #expect(found.map(\.id) == wanted)
        #expect(gmailCalls.filter { $0.url.path().hasSuffix("/messages") }.allSatisfy { $0.url.query()?.contains("labelIds=INBOX") == true })
    }

    /// Gmail stops everything for a while if too much is asked for at once.
    @Test func checkingASendersEmailsIsSpreadOut() async throws {
        let all = (0..<25).map { "{\"id\":\"\($0)\"}" }.joined(separator: ","), clock = ContinuousClock()
        let gmail = service(pace: .init(10, in: .milliseconds(300))) { call in
            call.url.path().hasSuffix("/messages") ? .init(body: "{\"messages\":[\(all)]}") : .init(body: "{\"id\":\"x\",\"labelIds\":[],\"payload\":{\"headers\":[{\"name\":\"From\",\"value\":\"a@example.com\"}]}}")
        }
        var found = 0
        let time = try await clock.measure { found = try await gmail.messages(from: "a@example.com", before: .now, inInbox: false, knowing: []).count }
        // Ten, ten more after a wait, then the rest.
        #expect(found == 25 && time >= .milliseconds(600))
    }

    @Test func anEmailWithImagesIsUploadedOnce() async throws {
        let gmail = service { _ in .init(status: 503) }
        var draft = Draft(to: "a@example.com", subject: "Hi", body: "Look")
        draft.threadID = "t"
        draft.files = [DraftFile(name: "a.jpg", type: "image/jpeg", data: Data([1, 2, 3]))]
        await #expect(throws: MailError.maybeSent) { try await gmail.send(draft) }
        #expect(gmailCalls.count == 1)
        let call = try #require(gmailCalls.first)
        #expect(call.url.absoluteString == "https://gmail.googleapis.com/upload/gmail/v1/users/me/messages/send?uploadType=multipart")
        #expect(call.body.contains("{\"threadId\":\"t\"}") && call.body.contains("Content-Type: message/rfc822\r\n\r\nTo: a@example.com"))
    }

    @Test func aSavedDraftComesBackWhole() async throws {
        let text = Data("One\r\nTwo\r\n".utf8).base64URL
        let draft = try #require(try await service { call in
            let path = call.url.path(), query = call.url.query() ?? ""
            if path.hasSuffix("/drafts") { return .init(body: query.contains("pageToken=2") ? "{\"drafts\":[{\"id\":\"d2\",\"message\":{\"id\":\"m2\"}}]}" : "{\"drafts\":[{\"id\":\"d1\",\"message\":{\"id\":\"m1\"}}],\"nextPageToken\":\"2\"}") }
            if path.hasSuffix("/attachments/file") { return .init(body: "{\"data\":\"AQID\"}") }
            return .init(body: """
            {"id":"d2","message":{"id":"m2","threadId":"t","payload":{"mimeType":"multipart/mixed","headers":[{"name":"To","value":"Sam <sam@example.com>"},{"name":"Bcc","value":"b@example.com"},
            {"name":"Subject","value":"Re: Hi"},{"name":"In-Reply-To","value":"<1@example.com>"}],"parts":[{"mimeType":"text/plain","body":{"data":"\(text)"}},
            {"mimeType":"image/jpeg","filename":"a.jpg","body":{"attachmentId":"file","size":3}}]}}}
            """)
        }.draft(messageID: "m2"))
        #expect(draft.savedID == "d2" && draft.to == "sam@example.com" && draft.bcc == "b@example.com" && draft.subject == "Re: Hi" && draft.body == "One\nTwo")
        #expect(draft.threadID == "t" && draft.inReplyTo == "<1@example.com>" && draft.warning == nil)
        #expect(draft.files.map(\.name) == ["a.jpg"] && draft.files.first?.data == Data([1, 2, 3]))
        #expect(draft.encoded.contains("\r\nBcc: b@example.com\r\n"))
    }

    @Test func aDraftWithAPieceMissingIsNotOpened() async throws {
        let gmail = service { call in
            if call.url.path().hasSuffix("/drafts") { return .init(body: "{\"drafts\":[{\"id\":\"d\",\"message\":{\"id\":\"m\"}}]}") }
            if call.url.path().contains("/attachments/") { return .init(status: 400) }
            return .init(body: "{\"id\":\"d\",\"message\":{\"id\":\"m\",\"payload\":{\"mimeType\":\"image/png\",\"filename\":\"a.png\",\"body\":{\"attachmentId\":\"x\"}}}}")
        }
        await #expect(throws: MailError.server(400)) { try await gmail.draft(messageID: "m") }
    }

    @Test(arguments: [(nil, "POST /gmail/v1/users/me/drafts", 1), ("d", "PUT /gmail/v1/users/me/drafts/d", 3)] as [(String?, String, Int)])
    func savingNeverLeavesTwoDrafts(id: String?, request: String, tries: Int) async throws {
        let gmail = service { _ in .init(error: .networkConnectionLost) }
        await #expect(throws: MailError.self) { try await gmail.save(Draft(body: "x", savedID: id)) }
        #expect(gmailCalls.map { "\($0.method) \($0.url.path())" } == Array(repeating: request, count: tries))
    }

    @Test func sendingASavedDraftUsesItUp() async throws {
        let gmail = service { _ in .init() }
        try await gmail.send(Draft(to: "a@example.com", body: "x", savedID: "d"))
        #expect(gmailCalls.map { "\($0.method) \($0.url.path())" } == ["POST /gmail/v1/users/me/drafts/send"])
        #expect(gmailCalls.first?.body.contains("\"id\":\"d\"") == true)
    }

    /// A draft as Gmail gives it, with the same words as plain text, HTML or both.
    private func saved(text: String? = nil, html: String? = nil, headers: [String: String] = [:]) throws -> Draft {
        let parts = [("text/plain", text), ("text/html", html)].compactMap { type, body in body.map { "{\"mimeType\":\"\(type)\",\"body\":{\"size\":\($0.utf8.count),\"data\":\"\(Data($0.utf8).base64URL)\"}}" } }
        let list = headers.map { "{\"name\":\"\($0)\",\"value\":\"\($1)\"}" }
        let message = "{\"id\":\"m\",\"payload\":{\"mimeType\":\"multipart/alternative\",\"headers\":[\(list.joined(separator: ","))],\"parts\":[\(parts.joined(separator: ","))]}}"
        return try Draft(try JSONDecoder().decode(GmailMessage.self, from: Data(message.utf8)), savedID: "d", files: [], fetched: [:])
    }

    @Test(arguments: [("<div dir=\"ltr\">Hi<div>There</div></div>", false), ("<p>Hi <b>there</b></p>", false), ("<div style=\"position:fixed\">Hi</div>", true), ("<table><tr><td>Hi</td></tr></table>", true)])
    func formattingThatWouldBeLostIsMentioned(html: String, warns: Bool) throws {
        let draft = try saved(text: "Hi", html: html)
        #expect((draft.warning != nil) == warns && draft.body.hasPrefix("Hi"))
        // Someone who couldn't be read doesn't hide it, or lose formatting that could be kept.
        let both = try saved(text: "Hi", html: html, headers: ["To": "someone"])
        #expect(both.warning?.contains("Some people") == true && both.warning?.contains("formatting") == warns && both.rich == draft.rich)
    }

    /// Saving one of these would replace the words with nothing.
    @Test func aDraftWhoseWordsCannotBeReadIsNotOpened() throws {
        let table = "<table><tr><td>Important</td></tr></table>"
        #expect(throws: MailError.draftUnreadable) { try saved(html: table) }
        #expect(throws: MailError.draftUnreadable) { try saved(text: " \r\n", html: table) }
        #expect(try saved(text: "", html: "<div>Only here</div>").body == "Only here")
        #expect(try saved(html: "<div><br></div>").body.isEmpty && saved().body.isEmpty)
        for payload in ["", ",\"payload\":{\"mimeType\":\"text/plain\",\"body\":{\"size\":5}}", ",\"payload\":{\"mimeType\":\"text/plain\",\"body\":{\"size\":5,\"data\":\"!\"}}"] {
            let message = try JSONDecoder().decode(GmailMessage.self, from: Data("{\"id\":\"m\"\(payload)}".utf8))
            #expect(throws: MailError.badResponse) { try Draft(message, savedID: "d", files: [], fetched: [:]) }
        }
    }

    @Test func aDraftKeepsWhoItIsFrom() throws {
        #expect(try saved(text: "x", headers: ["From": "Side Work <work@example.com>"]).encoded.hasPrefix("From: \"Side Work\" <work@example.com>\r\n"))
        #expect(try saved(text: "x", headers: ["From": "Caf\u{e9} <work@example.com>"]).encoded.hasPrefix("From: =?utf-8?B?Q2Fmw6k=?= <work@example.com>\r\n"))
        #expect(!Draft(to: "a@example.com").encoded.contains("From:"))
    }

    /// Lists and opens drafts from what Gmail really sends, where a draft isn't among a conversation's emails.
    @Test @MainActor func gmailDraftsOpenAndDelete() async throws {
        let text = Data("Hello".utf8).base64URL
        let store = MailStore(service: service { call in
            let path = call.url.path()
            if path.hasSuffix("/threads") { return .init(body: "{\"threads\":[{\"id\":\"t\",\"historyId\":\"1\"}]}") }
            if path.hasSuffix("/threads/t") { return .init(body: "{\"id\":\"t\",\"messages\":[{\"id\":\"a\",\"labelIds\":[\"INBOX\"]},{\"id\":\"m\",\"labelIds\":[\"DRAFT\"]}]}") }
            if path.hasSuffix("/drafts") { return .init(body: "{\"drafts\":[{\"id\":\"d\",\"message\":{\"id\":\"m\"}}]}") }
            if path.hasSuffix("/drafts/d"), call.method == "GET" { return .init(body: "{\"id\":\"d\",\"message\":{\"id\":\"m\",\"payload\":{\"mimeType\":\"text/plain\",\"body\":{\"data\":\"\(text)\"}}}}") }
            return .init()
        }, address: "me@example.com")
        store.show(.drafts)
        await store.settle()
        let row = try #require(store.threads.first)
        store.open(row)
        await eventually { store.draft != nil }
        #expect(store.draft?.body == "Hello" && store.draft?.savedID == "d" && store.draft?.savedMessageID == "m")
        store.draft = nil
        store.deleteDraft(row)
        await eventually { store.toast?.text == "Draft deleted" }
        #expect(gmailCalls.contains { $0.method == "DELETE" && $0.url.path().hasSuffix("/drafts/d") })
        await store.settle()
    }

    @Test(arguments: ["{\"id\":\"d\",\"message\":{\"id\":\"newer\"}}", nil])
    func aDraftChangedElsewhereIsNeverReplaced(now: String?) async throws {
        let gmail = service { call in call.method == "GET" ? now.map { .init(body: $0) } ?? .init(status: 404) : .init() }
        var draft = Draft(to: "a@example.com", body: "x", savedID: "d")
        draft.savedMessageID = "m"
        await #expect(throws: MailError.draftChanged) { try await gmail.save(draft) }
        await #expect(throws: MailError.draftChanged) { try await gmail.send(draft) }
        #expect(gmailCalls.allSatisfy { $0.method == "GET" } && gmailCalls.count == 2)
    }

    /// The first try may be what changed it, or someone else may have. Either way it mustn't be replaced again.
    @Test func savingLooksAgainBeforeTryingAgain() async throws {
        let gmail = service { call in
            if call.method == "PUT" { return .init(status: 503) }
            return .init(body: "{\"id\":\"d\",\"message\":{\"id\":\"\(FakeServer.calls.contains { $0.method == "PUT" } ? "newer" : "m")\"}}")
        }
        var draft = Draft(body: "x", savedID: "d")
        draft.savedMessageID = "m"
        await #expect(throws: MailError.maybeSent) { try await gmail.save(draft) }
        #expect(gmailCalls.map(\.method) == ["GET", "PUT", "GET"])
    }

    @Test func photoIsNotAskedForWithoutPermission() async {
        let gmail = service { _ in .init(body: "{}") }
        for _ in 0..<3 { #expect(await gmail.photo() == nil) }
        #expect(FakeServer.calls.map { $0.url.path() } == ["/token"])
    }

    @Test func photoDoesNotFollowARedirect() async {
        let photo = await service(token: Self.photoToken) { call in
            if call.url.path().hasSuffix("/userinfo") { return .init(body: "{\"picture\":\"https://lh3.googleusercontent.com/a/x=s96-c\"}") }
            return call.url.host() == "lh3.googleusercontent.com" ? .init(redirect: "https://evil.example.com/x.png") : .init(body: "image")
        }.photo()
        #expect(photo == nil)
        #expect(!FakeServer.calls.contains { $0.url.host() == "evil.example.com" })
    }

    @Test func unreadMessagesAreCollectedFromEveryPage() async throws {
        let ids = try await service { call in
            .init(body: call.url.query()?.contains("pageToken=2") == true ? "{\"messages\":[{\"id\":\"c\"}]}" : "{\"messages\":[{\"id\":\"a\"},{\"id\":\"b\"}],\"nextPageToken\":\"2\"}")
        }.unreadMessageIDs(in: .primary, before: Date(timeIntervalSince1970: 1000.9))
        #expect(ids == ["a", "b", "c"])
        #expect(gmailCalls.allSatisfy { $0.url.query()?.contains("q=category:primary%20before:1000") == true })
    }

    /// For a search, which Primary is, Gmail lists conversations by their oldest email. A reply mustn't be left further down,
    /// or on a page that isn't loaded.
    @Test func aNewReplyBringsAnOldConversationToTheTop() async throws {
        let gmail = service { call in
            let path = call.url.path(), query = call.url.query() ?? "", isNext = query.contains("pageToken=")
            // "old" isn't on the first page of conversations at all.
            if path.hasSuffix("/threads") { return .init(body: isNext ? "{\"threads\":[{\"id\":\"old\",\"historyId\":\"1\"},{\"id\":\"last\",\"historyId\":\"1\"}]}" : "{\"threads\":[{\"id\":\"new\",\"historyId\":\"1\"}],\"nextPageToken\":\"T2\"}") }
            if path.hasSuffix("/messages") {
                return .init(body: isNext ? "{\"messages\":[{\"id\":\"o1\",\"threadId\":\"old\"},{\"id\":\"l\",\"threadId\":\"last\"}]}"
                    : "{\"messages\":[{\"id\":\"o2\",\"threadId\":\"old\"},{\"id\":\"n\",\"threadId\":\"new\"},{\"id\":\"o3\",\"threadId\":\"old\"}],\"nextPageToken\":\"M2\"}")
            }
            let id = call.url.lastPathComponent
            return .init(body: "{\"id\":\"\(id)\",\"messages\":[{\"id\":\"\(id)1\",\"labelIds\":[\"INBOX\"]}]}")
        }
        for first in [try await gmail.threads(in: .primary, pageToken: nil), try await gmail.search("x", pageToken: nil)] {
            #expect(first.threads.map(\.id) == ["old", "new"])
            let calls = gmailCalls.count, second = try await gmail.threads(in: .primary, pageToken: first.nextPageToken)
            // The one already shown comes again with its older email. The store leaves it where it is.
            #expect(second.threads.map(\.id) == ["old", "last"] && second.nextPageToken == nil)
            // It carries on from its own place.
            #expect(gmailCalls.dropFirst(calls).contains { $0.url.query()?.contains("pageToken=M2") == true })
        }
    }

    @Test func unchangedConversationsAreNotFetchedTwice() async throws {
        let gmail = service { call in
            Self.primary(call, "t") ?? .init(body: "{\"id\":\"t\",\"messages\":[{\"id\":\"mt\",\"labelIds\":[\"INBOX\"]}]}")
        }
        #expect(try await gmail.threads(in: .primary, pageToken: nil).threads.count == 1)
        #expect(try await gmail.threads(in: .primary, pageToken: nil).threads.count == 1)
        #expect(gmailCalls.filter { $0.url.path().hasSuffix("/threads/t") }.count == 1)
    }

    // MARK: Asking only for what has changed

    /// Loads this many pages of Primary, as the check for new mail does, and gives every conversation on them.
    @discardableResult private func pass(_ gmail: GmailService, pages: Int = 5) async throws -> [MailThread] {
        var token: String?, all: [MailThread] = []
        for _ in 0..<pages {
            let page = try await gmail.threads(in: .primary, pageToken: token)
            all += page.threads
            token = page.nextPageToken
        }
        return all
    }
    private func unread(_ threads: [MailThread]) -> Set<String> { Set(threads.filter(\.isUnread).map(\.id)) }

    /// This runs every 20 seconds, so fetching pages again further down soon uses up what Gmail allows in a minute.
    @Test func unchangedConversationsOnLaterPagesAreNotFetchedTwice() async throws {
        let server = LivingMailbox(), gmail = service { server.answer($0) }
        for _ in 0..<3 { #expect(try await pass(gmail).map(\.id) == (0..<100).map { "t\($0)" }) }
        #expect(server.fetched.count == 100 && Set(server.fetched).count == 100)
    }

    /// Gmail counts every one of them as changed, and fetching them all again would use up a whole minute's worth.
    @Test func markingManyReadDoesNotFetchThemAgain() async throws {
        let server = LivingMailbox(), gmail = service { server.answer($0) }
        #expect(unread(try await pass(gmail)).count == 100)
        try await gmail.modify(messageIDs: (0..<200).map { "m\($0)" }, change: LabelChange(remove: [GmailLabel.unread]))
        for _ in 0..<2 { #expect(unread(try await pass(gmail)).isEmpty) }
        #expect(server.fetched.count == 100)
        // The same when it is done somewhere else, and back again.
        server.change(["m0", "m1", "m50"], add: ["UNREAD", "STARRED"])
        server.change(["m50"], remove: ["UNREAD"])
        let after = try await pass(gmail)
        #expect(unread(after) == ["t0"] && after[25].isStarred)
        // Only the one that was marked the other way round here a moment ago is looked up, in case the history is behind.
        #expect(server.fetched.count == 101)
    }

    @Test func changesBetweenPagesAreSeen() async throws {
        let server = LivingMailbox(), gmail = service { server.answer($0) }
        try await pass(gmail, pages: 2)
        let first = try await gmail.threads(in: .primary, pageToken: nil)
        server.change(["m50", "m51"], remove: ["UNREAD"])
        server.reply(in: "t30")
        try await gmail.modify(messageIDs: ["m54", "m55"], change: LabelChange(remove: [GmailLabel.unread]))
        let second = try await gmail.threads(in: .primary, pageToken: first.nextPageToken).threads
        #expect(unread(second).isDisjoint(with: ["t25", "t27"]) && unread(second).contains("t26"))
        #expect(second.first { $0.id == "t30" }?.messages.count == 3)
    }

    /// Gmail did it, but every answer was lost. What was kept can't be trusted, and Undo relies on it.
    @Test func aChangeWithoutAnAnswerIsLookedUp() async throws {
        let server = LivingMailbox(), gmail = service { server.answer($0) }
        try await pass(gmail, pages: 1)
        server.set { $0.losesAnswers = true; $0.hidesHistory = true }
        await #expect(throws: MailError.noAnswer) { try await gmail.modify(messageIDs: ["m0", "m1"], change: LabelChange(remove: [GmailLabel.unread])) }
        #expect(!unread(try await pass(gmail, pages: 1)).contains("t0"))
        #expect(server.fetched.filter { $0 == "t0" }.count == 2)
    }

    /// Read and then unread again, while Gmail's history has only the first of the two.
    @Test func aLateHistoryDoesNotReverseAnUndo() async throws {
        let server = LivingMailbox(), gmail = service { server.answer($0) }
        try await pass(gmail, pages: 1)
        try await gmail.modify(messageIDs: ["m0", "m1"], change: LabelChange(remove: [GmailLabel.unread]))
        server.set { $0.showsHistory = $0.history.count }
        try await gmail.modify(messageIDs: ["m0", "m1"], change: LabelChange(add: [GmailLabel.unread]))
        #expect(unread(try await pass(gmail, pages: 1)).contains("t0"))
        server.set { $0.showsHistory = nil }
        #expect(unread(try await pass(gmail, pages: 1)).contains("t0"))
    }

    /// Undo right away, which mustn't cost any more than the change did.
    @Test func undoingManyDoesNotFetchThemAgain() async throws {
        let server = LivingMailbox(), gmail = service { server.answer($0) }, ids = (0..<200).map { "m\($0)" }
        try await pass(gmail)
        try await gmail.modify(messageIDs: ids, change: LabelChange(remove: [GmailLabel.unread]))
        try await gmail.modify(messageIDs: ids, change: LabelChange(add: [GmailLabel.unread]))
        #expect(unread(try await pass(gmail)).count == 100 && server.fetched.count == 100)
        // Nor does being told to wait, when nothing changed.
        server.set { $0.isLimited = true }
        await #expect(throws: MailError.busy) { try await gmail.modify(messageIDs: ids, change: LabelChange(remove: [GmailLabel.unread])) }
        server.set { $0.isLimited = false }
        #expect(unread(try await pass(gmail)).count == 100 && server.fetched.count == 100)
    }

    /// Marked read here and then unread somewhere else, while the answer to the first was still on its way.
    @Test func aLateAnswerDoesNotHideANewerChange() async throws {
        let server = LivingMailbox(), gmail = service { server.answer($0) }
        try await pass(gmail, pages: 1)
        server.set { $0.answersChangesLate = true }
        async let change: Void = gmail.modify(messageIDs: ["m0", "m1"], change: LabelChange(remove: [GmailLabel.unread]))
        await eventually { gmailCalls.contains { $0.url.path().hasSuffix("/batchModify") } }
        server.change(["m1"], add: ["UNREAD"])
        try await pass(gmail, pages: 1)
        try await change
        for _ in 0..<2 { #expect(unread(try await pass(gmail, pages: 1)).contains("t0")) }
    }

    /// Knowing what changed only saves asking. Mail has to load without it.
    @Test(arguments: ["profile", "history"]) func mailLoadsWithoutTheHistory(broken: String) async throws {
        let server = LivingMailbox(), gmail = service { server.answer($0) }
        if broken == "history" { try await pass(gmail, pages: 1) }
        server.set { $0.broken = broken }
        server.change(["m0", "m1"], remove: ["UNREAD"])
        let threads = try await pass(gmail, pages: 2)
        #expect(threads.count == 40 && !unread(threads).contains("t0"))
        // It isn't worth waiting for, either.
        #expect(gmailCalls.filter { $0.url.path().hasSuffix("/\(broken)") }.count <= 3)
    }

    /// Emails say which conversations to show, so the list of conversations would only use up what Gmail allows.
    @Test func searchesNeverAskForConversationsAsWell() async throws {
        let server = LivingMailbox(), gmail = service { server.answer($0) }
        try await pass(gmail, pages: 3)
        #expect(!gmailCalls.contains { $0.url.path().hasSuffix("/threads") })
    }

    /// Scrolling a long way down a list that has never been loaded. It waits for Gmail's next minute, and what the person does doesn't.
    @Test func aLongListLeavesRoomForMarkingRead() async throws {
        let server = LivingMailbox(), gmail = service(budget: .init(window: .seconds(2))) { server.answer($0) }, clock = ContinuousClock(), start = clock.now
        async let loading = pass(gmail, pages: 8)
        await eventually { server.fetched.count >= 110 }
        try await Task.sleep(for: .milliseconds(100))
        // Five thousand units are 125 conversations, less what the lists cost.
        #expect(server.fetched.count <= 125)
        let pressed = clock.now
        try await gmail.modify(messageIDs: ["m0"], change: LabelChange(remove: [GmailLabel.unread]))
        #expect(clock.now - pressed < .seconds(1))
        #expect(try await loading.count == 160)
        #expect(clock.now - start >= .seconds(2))
    }

    /// Something else can have used it up. Loading stops for a moment instead of asking again and again.
    @Test func gmailSayingStopHoldsUpWhatCanWait() async throws {
        let budget = GmailService.Budget(window: .milliseconds(600)), clock = ContinuousClock(), start = clock.now
        await budget.pause()
        try await budget.spend(50, below: nil)
        #expect(clock.now - start < .milliseconds(60))
        try await budget.spend(40, below: GmailService.Budget.lists)
        #expect(clock.now - start >= .milliseconds(95))
        // Leaving the list ends the wait.
        try await budget.spend(6000, below: nil)
        let waiting = Task { try await budget.spend(40, below: GmailService.Budget.lists) }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
    }

    /// The first screen has nothing to show yet, so whatever is wrong with this, mail comes first.
    @Test(arguments: [(429, nil), (200, .notConnectedToInternet), (200, .timedOut)] as [(Int, URLError.Code?)])
    func theFirstScreenNeverWaitsForTheHistory(status: Int, error: URLError.Code?) async throws {
        let server = LivingMailbox(), gmail = service { $0.url.path().hasSuffix("/profile") ? .init(status: status, error: error) : server.answer($0) }
        #expect(try await pass(gmail, pages: 1).count == 20)
        #expect(gmailCalls.filter { $0.url.path().hasSuffix("/profile") }.count <= 2)
    }

    /// The list got through, so this gets another chance before anything is thrown away or refused.
    @Test(arguments: [(429, nil, 2), (200, .networkConnectionLost, 1)] as [(Int, URLError.Code?, Int)])
    func aMomentsTroubleWithTheHistoryCostsNothing(status: Int, error: URLError.Code?, times: Int) async throws {
        let server = LivingMailbox(), left = Mutex(0)
        let gmail = service { call in
            let fails = call.url.path().hasSuffix("/history") && left.withLock { left in left -= 1; return left >= 0 }
            return fails ? .init(status: status, error: error) : server.answer(call)
        }
        try await pass(gmail, pages: 2)
        left.withLock { $0 = times }
        server.change(["m0", "m1"], remove: ["UNREAD"])
        let threads = try await pass(gmail, pages: 2)
        #expect(threads.count == 40 && !unread(threads).contains("t0") && server.fetched.count == 40)
    }

    /// Going through several views can use most of a minute's worth. The next one still has something to show.
    @Test func aNewViewShowsSomethingAtOnce() async throws {
        let server = LivingMailbox(), budget = GmailService.Budget(window: .seconds(3)), gmail = service(budget: budget) { server.answer($0) }, clock = ContinuousClock(), start = clock.now
        try await budget.spend(5000, below: nil)
        let shown = Mutex<Duration?>(nil)
        let page = try await gmail.threads(in: .primary, pageToken: nil) { _ in shown.withLock { $0 = $0 ?? (clock.now - start) } }
        #expect(page.threads.count == 20)
        #expect(try #require(shown.withLock { $0 }) < .seconds(1.5))
    }

    /// Looking one up is the newest there is, so the list shows it too.
    @Test func lookingOneUpCorrectsTheList() async throws {
        let server = LivingMailbox(), gmail = service { server.answer($0) }
        try await pass(gmail, pages: 1)
        // Gmail's history never says so.
        server.set { $0.hidesHistory = true }
        server.change(["m0", "m1"], remove: ["UNREAD"])
        #expect(unread(try await pass(gmail, pages: 1)).contains("t0"))
        #expect(try await gmail.thread("t0")?.isUnread == false)
        #expect(!unread(try await pass(gmail, pages: 1)).contains("t0"))
    }

    /// Read, unread, then starred, while the history has only the first. A star says nothing about reading.
    @Test func aLaterChangeToSomethingElseKeepsAnUndoSafe() async throws {
        let server = LivingMailbox(), gmail = service { server.answer($0) }
        try await pass(gmail, pages: 1)
        try await gmail.modify(messageIDs: ["m0", "m1"], change: LabelChange(remove: [GmailLabel.unread]))
        server.set { $0.showsHistory = $0.history.count }
        try await gmail.modify(messageIDs: ["m0", "m1"], change: LabelChange(add: [GmailLabel.unread]))
        try await gmail.modify(messageIDs: ["m0", "m1"], change: LabelChange(add: [GmailLabel.starred]))
        // Nor does one that Gmail refuses.
        server.set { $0.isLimited = true }
        await #expect(throws: MailError.busy) { try await gmail.modify(messageIDs: ["m0", "m1"], change: LabelChange(remove: [GmailLabel.unread])) }
        server.set { $0.isLimited = false }
        #expect(unread(try await pass(gmail, pages: 1)).contains("t0"))
    }

    /// It was asked for before the change and arrives after it, so it mustn't be kept.
    @Test func aConversationOnItsWayDuringAChangeIsNotKept() async throws {
        let server = LivingMailbox(), gmail = service { server.answer($0) }
        server.set { $0.slow = "t0" }
        async let loading = pass(gmail, pages: 1)
        await eventually { server.fetched.contains("t0") }
        try await gmail.modify(messageIDs: ["m0", "m1"], change: LabelChange(remove: [GmailLabel.unread]))
        _ = try await loading
        #expect(!unread(try await pass(gmail, pages: 1)).contains("t0"))
    }

    /// Two loads at once, when one starts before a change and the other after it.
    @Test func overlappingLoadsAgree() async throws {
        let server = LivingMailbox(), gmail = service { server.answer($0) }
        try await pass(gmail, pages: 2)
        async let one = pass(gmail, pages: 2), two = pass(gmail, pages: 2)
        server.change(["m0", "m1"], remove: ["UNREAD"])
        server.change(["m0"], add: ["UNREAD"])
        server.change(["m0"], remove: ["UNREAD"])
        _ = try await (one, two)
        #expect(!unread(try await pass(gmail, pages: 2)).contains("t0"))
    }

    /// Gmail only remembers changes for a while. After that everything has to be asked for again, never guessed.
    @Test func forgottenHistoryStartsAgain() async throws {
        let server = LivingMailbox(), gmail = service { server.answer($0) }
        try await pass(gmail, pages: 1)
        server.change(["m0", "m1"], remove: ["UNREAD"])
        server.set { $0.forgot = true }
        #expect(!unread(try await pass(gmail, pages: 1)).contains("t0"))
        #expect(server.fetched.count == 40)
        server.set { $0.forgot = false }
        try await pass(gmail, pages: 1)
        #expect(server.fetched.count == 40)
    }

    /// It passes by itself, so it is never the same as Gmail refusing something.
    @Test(arguments: [(429, ""), (403, "userRateLimitExceeded")]) func beingLimitedIsNotARefusal(status: Int, reason: String) async {
        let gmail = service { _ in .init(status: status, body: reason) }
        let error = await #expect(throws: MailError.self) { try await gmail.modify(messageIDs: ["a"], change: LabelChange(add: ["X"])) }
        #expect(error == .busy && error?.isRefusal == false && error?.mayHaveWorked == false && error?.needsSignIn == false)
    }

    /// The request for a sign-in got no answer, so the change was never sent and Undo has nothing to reverse.
    @Test func aChangeNeedsASignInToHaveWorked() async {
        let session = FakeServer.session { $0.url.path() == "/token" ? .init(error: .timedOut) : .init() }
        let gmail = GmailService(auth: GoogleAuth(config: config, saved: me, storage: MemoryStorage(me).storage, session: session), session: session, retryDelay: .milliseconds(1))
        await #expect(throws: MailError.offline) { try await gmail.modify(messageIDs: ["a"], change: LabelChange(add: ["X"])) }
        #expect(gmailCalls.isEmpty)
    }

    @Test func fetchesLongBodies() async throws {
        let gmail = service { call in
            call.url.path().contains("/attachments/big") ? .init(body: "{\"data\":\"\(Data("Long".utf8).base64URL)\"}")
                : .init(body: "{\"id\":\"t\",\"messages\":[{\"id\":\"m\",\"payload\":{\"mimeType\":\"text/plain\",\"body\":{\"attachmentId\":\"big\",\"data\":\"\",\"size\":4}}}]}")
        }
        let message = try #require(try await gmail.messages(in: "t").first)
        #expect(message.unfinished != nil && message.text == nil && gmailCalls.count == 1)
        let finished = try await gmail.finish(message)
        #expect(finished.text == "Long" && finished.unfinished == nil)
    }

    @Test func aMissingBodyIsAnErrorNotABlankEmail() async {
        await #expect(throws: MailError.badResponse) {
            let gmail = service { call in
                call.url.path().contains("/attachments/") ? .init(body: "{\"size\":4}") : .init(body: "{\"id\":\"t\",\"messages\":[{\"id\":\"m\",\"payload\":{\"mimeType\":\"text/plain\",\"body\":{\"attachmentId\":\"big\",\"size\":4}}}]}")
            }
            return try await gmail.finish(try #require(try await gmail.messages(in: "t").first))
        }
    }

    @Test func theFirstEmailsArriveBeforeTheRest() async throws {
        let gmail = service { call in
            let id = call.url.lastPathComponent
            if let list = Self.primary(call, "a", "b", "c") { return list }
            return .init(body: "{\"id\":\"\(id)\",\"messages\":[{\"id\":\"\(id)\",\"labelIds\":[\"INBOX\"]}]}", delay: id == "b" ? 0.3 : 0)
        }
        let early = Mutex<[[String]]>([])
        let page = try await gmail.threads(in: .primary, pageToken: nil) { threads in early.withLock { $0.append(threads.map(\.id)) } }
        // "c" is ready too, but showing it would make it jump when "b" arrives.
        #expect(early.withLock { $0 } == [["a"]])
        #expect(page.threads.map(\.id) == ["a", "b", "c"])
    }

    @Test func lostConnectionsAreRetriedForChanges() async {
        await #expect(throws: MailError.noAnswer) { try await service { _ in .init(error: .networkConnectionLost) }.modify(messageIDs: ["a"], change: LabelChange(add: ["X"])) }
        #expect(gmailCalls.count == 3)
    }

    @Test @MainActor func oneChangeThatAlwaysFailsDoesNotHoldUpTheRest() async throws {
        let gmail = service { call in
            if call.method == "POST" { return .init(status: call.body.contains("\"ma\"") ? 500 : 200) }
            if let list = Self.primary(call, "a", "b") { return list }
            let id = call.url.lastPathComponent
            return .init(body: "{\"id\":\"\(id)\",\"messages\":[{\"id\":\"m\(id)\",\"labelIds\":[\"INBOX\",\"CATEGORY_PERSONAL\"]}]}")
        }
        let store = MailStore(service: gmail, retryDelay: .milliseconds(5))
        await store.start()
        await store.settle()
        store.archive([store.threads[0]])
        store.archive([store.threads[0]])
        await eventually { gmailCalls.contains { $0.method == "POST" && $0.body.contains("\"mb\"") } }
        await store.settle()
        #expect(store.waitingChanges == 0)
        store.stop()
    }

    @Test func goingOfflineAfterALostAnswerIsStillUncertain() async {
        let turn = Counter()
        await #expect(throws: MailError.noAnswer) {
            try await service { _ in .init(error: turn.next() == 0 ? .networkConnectionLost : .notConnectedToInternet) }.modify(messageIDs: ["a"], change: LabelChange(add: ["X"]))
        }
        await #expect(throws: MailError.offline) { try await service { _ in .init(error: .notConnectedToInternet) }.modify(messageIDs: ["a"], change: LabelChange(add: ["X"])) }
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

    /// Google as seen by someone signing in as `address`, or failing to say who they are.
    private func google(_ address: String?, scope: String = GoogleConfig.scope) -> URLSession {
        FakeServer.session { call in
            switch call.url.path() {
            case "/token": .init(body: "{\"access_token\":\"\(address ?? "none")\",\"expires_in\":3600,\"refresh_token\":\"new\",\"scope\":\"\(scope)\"}")
            case "/gmail/v1/users/me/profile": address.map { .init(body: "{\"emailAddress\":\"\($0)\"}") } ?? .init(status: 404)
            default: .init()
            }
        }
    }
    private var request: SignInRequest { SignInRequest(config: config) }

    @Test func signInNeedsPermissionAndAcceptedClient() async {
        await #expect(throws: MailError.signInRejected) { try await GoogleAuth.candidate(for: request, code: "c", session: FakeServer.session { _ in .init(status: 400) }) }
        await #expect(throws: MailError.missingPermission) { try await GoogleAuth.candidate(for: request, code: "c", session: google("me@example.com", scope: "email")) }
    }

    @Test @MainActor func signingInAgainKeepsYourPlaceOnlyOnTheSameAccount() async throws {
        let saved = MemoryStorage(me), session = Session(config: config, storage: saved.storage, network: google("ME@example.com"))
        let store = try #require(session.store)
        #expect(store.address == "me@example.com")
        try await session.finish(request, code: "c")
        #expect(session.store === store && saved.saved == SavedSignIn(refreshToken: "new", address: "ME@example.com"))
        store.draft = Draft(to: "a@example.com")

        let other = Session(config: config, storage: saved.storage, network: google("other@example.com"))
        let old = try #require(other.store)
        try await other.finish(request, code: "c")
        #expect(other.store !== old && other.store?.address == "other@example.com" && other.store?.draft == nil)
        // The first account's email can no longer be sent by anyone.
        await #expect(throws: MailError.signInExpired) { try await old.send(Draft(to: "a@example.com")) }
        #expect(!FakeServer.calls.contains { $0.url.path().hasSuffix("/messages/send") })
    }

    /// An ordinary sign-in never asks for more than reading and organising email.
    @Test func rulesAreAskedForOnlyWhenUsed() {
        func scopes(_ request: SignInRequest) -> [String] { URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "scope" }?.value?.split(separator: " ").map(String.init) ?? [] }
        #expect(scopes(SignInRequest(config: config)) == [GoogleConfig.scope, GoogleConfig.photoScope])
        #expect(scopes(SignInRequest(config: config, asksForRules: true)) == [GoogleConfig.scope, GoogleConfig.photoScope, GoogleConfig.rulesScope])
    }

    @Test @MainActor func allowingRulesIsRememberedForThatAccountOnly() async throws {
        let saved = MemoryStorage(me), settings = AppSettings(), all = "\(GoogleConfig.scope) \(GoogleConfig.rulesScope)"
        let session = Session(config: config, storage: saved.storage, network: google("me@example.com", scope: all), settings: settings), store = try #require(session.store)
        #expect(!store.canSetRules && !session.keepsRules)
        try await session.finish(request, code: "c", as: "me@example.com")
        #expect(session.store === store && store.canSetRules && session.keepsRules)
        #expect(session.againAs == "me@example.com")
        // Asked for again only when it has to be this account. Someone else hasn't agreed to it.
        #expect(session.request(config, as: "me@example.com").asksForRules && !session.request(config, as: nil).asksForRules)
        // Left unticked at a later sign-in: rules go off, and nothing else does.
        let without = Session(config: config, storage: saved.storage, network: google("me@example.com"), settings: settings), same = try #require(without.store)
        #expect(without.keepsRules)
        try await without.finish(request, code: "c", as: "me@example.com")
        #expect(without.store === same && !same.needsSignIn && !same.canSetRules && !without.keepsRules && saved.saved?.address == "me@example.com")
        // Another account starts without, whatever its sign-in says.
        settings.allowsRules = true
        let other = Session(config: config, storage: saved.storage, network: google("other@example.com", scope: all), settings: settings)
        try await other.finish(request, code: "c")
        #expect(other.store?.address == "other@example.com" && !other.settings.allowsRules)
        let own = other.settings
        own.allowsRules = true
        await other.signOut()
        // The first account is still there, and opens.
        #expect(!own.allowsRules && other.againAs == "me@example.com")
        await other.signOut()
        #expect(!other.settings.allowsRules && !other.keepsRules && other.againAs == nil)
        // Settings restored from a backup, with no one signed in.
        settings.allowsRules = true
        #expect(!Session(config: config, storage: MemoryStorage().storage, network: google(nil), settings: settings).keepsRules)
    }

    /// Someone unticks everything, or signs in as someone else, while being asked about rules.
    @Test(arguments: [("me@example.com", "email", MailError.missingPermission), ("other@example.com", GoogleConfig.scope, .otherAccount("me@example.com"))])
    @MainActor func refusingRulesNeverSignsYouOut(address: String, scope: String, error: MailError) async throws {
        let saved = MemoryStorage(me), settings = AppSettings(), session = Session(config: config, storage: saved.storage, network: google(address, scope: scope), settings: settings), store = session.store
        await #expect(throws: error) { try await session.finish(request, code: "c", as: "me@example.com") }
        #expect(session.store === store && store?.needsSignIn == false && saved.saved == me && !settings.allowsRules)
    }

    @Test @MainActor func aSignatureStaysWithItsAccount() async throws {
        let saved = MemoryStorage(me), settings = AppSettings()
        settings.usesSignature = true
        settings.signature = "Me"
        let session = Session(config: config, storage: saved.storage, network: google("ME@example.com"), settings: settings)
        try await session.finish(request, code: "c")
        #expect(settings.signatureToAdd == "Me")
        let other = Session(config: config, storage: saved.storage, network: google("other@example.com"), settings: settings)
        try await other.finish(request, code: "c")
        #expect(other.store?.address == "other@example.com" && other.settings.signatureToAdd == nil && other.settings.signature.isEmpty && other.store?.settings === other.settings)
    }

    @Test @MainActor func anUnfinishedEmailKeepsItsAccount() async throws {
        let saved = MemoryStorage(me), session = Session(config: config, storage: saved.storage, network: google("other@example.com"))
        let store = try #require(session.store)
        store.draft = Draft(to: "a@example.com", body: "Long")
        await #expect(throws: MailError.otherAccount("me@example.com")) { try await session.finish(request, code: "c", as: "me@example.com") }
        #expect(session.store === store && store.draft?.body == "Long" && saved.saved == me)
    }

    @Test @MainActor func unknownAccountChangesNothing() async throws {
        let saved = MemoryStorage(me), session = Session(config: config, storage: saved.storage, network: google(nil))
        let store = session.store
        await #expect(throws: MailError.server(404)) { try await session.finish(request, code: "c") }
        #expect(session.store === store && saved.saved == me)
    }

    @Test @MainActor func signingOutBeatsAnUnfinishedSignIn() async throws {
        let reached = Counter(), release = DispatchSemaphore(value: 0), saved = MemoryStorage()
        let network = FakeServer.session { call in
            if call.url.path().hasSuffix("/profile") { _ = reached.next(); _ = release.wait(timeout: .now() + 5); return .init(body: "{\"emailAddress\":\"me@example.com\"}") }
            return .init(body: "{\"access_token\":\"a\",\"expires_in\":3600,\"refresh_token\":\"new\",\"scope\":\"\(GoogleConfig.scope)\"}")
        }
        let session = Session(config: config, storage: saved.storage, network: network)
        let signIn = Task { try await session.finish(request, code: "c") }
        await eventually { reached.value > 0 }
        await session.signOut()
        release.signal()
        try await signIn.value
        #expect(session.store == nil && saved.saved == nil)
    }

    @Test @MainActor func signingOutDuringTheBrowserStepWins() async throws {
        let saved = MemoryStorage(), session = Session(config: config, storage: saved.storage, network: google("me@example.com"))
        let started = session.beginAttempt()
        await session.signOut()
        try await session.finish(request, code: "c", attempt: started)
        #expect(session.store == nil && saved.saved == nil && FakeServer.calls.isEmpty)
    }

    @Test func aReplacedSignInCannotSaveOverTheNewOne() async throws {
        let other = SavedSignIn(refreshToken: "other", address: "other@example.com"), saved = MemoryStorage(other)
        let auth = GoogleAuth(config: config, saved: me, storage: saved.storage, session: google("me@example.com"))
        _ = try await auth.accessToken()
        #expect(saved.all == [other])
        // Nor over a newer one of the same account.
        let newer = SavedSignIn(refreshToken: "newer", address: me.address)
        saved.storage.renew(me, with: SavedSignIn(refreshToken: "late", address: me.address))
        #expect(saved.all == [other] && saved.storage.save(newer))
        saved.storage.renew(me, with: SavedSignIn(refreshToken: "late", address: me.address))
        #expect(saved.all == [other, newer])
    }

    @Test func requestsShareOneRenewal() async throws {
        let auth = GoogleAuth(config: config, saved: me, storage: MemoryStorage(me).storage, session: FakeServer.session { _ in Thread.sleep(forTimeInterval: 0.1); return .init(body: Self.token) })
        async let one = auth.accessToken(), two = auth.accessToken(), three = auth.accessToken()
        #expect(try await [one, two, three] == ["fresh", "fresh", "fresh"])
        #expect(FakeServer.calls.count == 1)
    }

    @Test func signingOutWorksOfflineAndForgetsFirst() async {
        for error in [URLError.Code.notConnectedToInternet, nil] {
            let saved = MemoryStorage(me), stillSaved = Counter()
            let auth = GoogleAuth(config: config, saved: me, storage: saved.storage, session: FakeServer.session { _ in if saved.saved != nil { _ = stillSaved.next() }; return .init(error: error) })
            #expect(await auth.signOut())
            #expect(saved.saved == nil && stillSaved.value == 0 && FakeServer.calls.count == 1)
            await #expect(throws: MailError.signInExpired) { try await auth.accessToken() }
        }
    }
}

private final class Counter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func next() -> Int { count.withLock { $0 += 1; return $0 - 1 } }
}
