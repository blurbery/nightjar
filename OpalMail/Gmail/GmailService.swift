import Foundation

/// Talks to the Gmail API directly from the device.
struct GmailService: MailService {
    private static let base = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/")!
    private static let pageSize = 25
    let auth: GoogleAuth
    var session: URLSession = .shared
    /// The first wait after Gmail asks for a pause. It doubles each time.
    var retryDelay: Duration = .seconds(1)
    private let summaries = SummaryCache()

    init(auth: GoogleAuth, session: URLSession = .shared, retryDelay: Duration = .seconds(1)) {
        self.auth = auth
        self.session = session
        self.retryDelay = retryDelay
    }

    private struct Profile: Decodable { let emailAddress: String }
    private struct LabelList: Decodable { struct Item: Decodable { let id: String, name: String, type: String? }; let labels: [Item]? }
    private struct ThreadList: Decodable { struct Item: Decodable { let id: String, historyId: String? }; let threads: [Item]?, nextPageToken: String? }
    private struct MessageList: Decodable { struct Item: Decodable { let id: String }; let messages: [Item]?, nextPageToken: String? }
    private struct AttachmentBody: Decodable { let data: String? }
    private struct Modify: Encodable { let ids: [String], addLabelIds: [String], removeLabelIds: [String] }

    /// Conversations already fetched. Gmail gives each a new history ID when it changes, so unchanged ones needn't be asked for again.
    private actor SummaryCache {
        private var saved: [String: (historyID: String, thread: MailThread)] = [:]
        func thread(_ id: String, historyID: String?) -> MailThread? { saved[id].flatMap { $0.historyID == historyID ? $0.thread : nil } }
        func save(_ thread: MailThread, historyID: String?) {
            if saved.count > 1000 { saved.removeAll() }
            if let historyID { saved[thread.id] = (historyID, thread) }
        }
    }

    func address() async throws -> String { try await get(Profile.self, "profile").emailAddress }

    func photo() async -> Data? {
        struct Person: Decodable { let picture: String? }
        // Someone who didn't allow it, or signed in before this was added, simply sees their initial.
        guard let token = await auth.photoToken() else { return nil }
        var request = URLRequest(url: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: request, delegate: NoRedirects()), (response as? HTTPURLResponse)?.statusCode == 200,
              let picture = try? JSONDecoder().decode(Person.self, from: data).picture,
              // The photo is public, so it is fetched without the account's token, and only from Google.
              let url = URL(string: picture.replacing(/=s\d+(-c)?$/, with: "=s192-c")), url.scheme == "https", url.host()?.hasSuffix(".googleusercontent.com") == true,
              let (photo, reply) = try? await session.data(from: url, delegate: NoRedirects()), (reply as? HTTPURLResponse)?.statusCode == 200, photo.count < 2_000_000 else { return nil }
        return photo
    }

    func labels() async throws -> [UserLabel] {
        (try await get(LabelList.self, "labels").labels ?? []).filter { $0.type == "user" }.map { UserLabel(id: $0.id, name: $0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func threads(in mailbox: Mailbox, pageToken: String?) async throws -> ThreadPage {
        try await page(Self.filter(mailbox), pageToken: pageToken)
    }

    func threads(in mailbox: Mailbox, pageToken: String?, soFar: @escaping @Sendable ([MailThread]) async -> Void) async throws -> ThreadPage {
        try await page(Self.filter(mailbox), pageToken: pageToken, soFar: soFar)
    }

    func search(_ text: String, pageToken: String?) async throws -> ThreadPage {
        try await page([.init(name: "q", value: text)], pageToken: pageToken)
    }

    func messages(in threadID: String) async throws -> [MailMessage] {
        (try await get(GmailThread.self, "threads/\(threadID)", [.init(name: "format", value: "full")]).messages ?? []).map { MailMessage($0) }
    }

    func finish(_ message: MailMessage) async throws -> MailMessage {
        guard let unfinished = message.unfinished else { return message }
        var fetched: [String: Data] = [:]
        for id in unfinished.payload?.missingBodyIDs ?? [] {
            // Better to say it couldn't load than to show a blank email and mark it read.
            guard let data = try await get(AttachmentBody.self, "messages/\(message.id)/attachments/\(id)").data.flatMap(Data.init(base64URL:)), !data.isEmpty else { throw MailError.badResponse }
            fetched[id] = data
        }
        return MailMessage(unfinished, fetched: fetched)
    }

    func unreadCount(in mailbox: Mailbox) async throws -> UnreadCount {
        let list = try await get(MessageList.self, "messages", Self.filter(mailbox, unread: true) + [.init(name: "maxResults", value: "99")])
        return UnreadCount(value: list.messages?.count ?? 0, hasMore: list.nextPageToken != nil)
    }

    func unreadMessageIDs(in mailbox: Mailbox, before date: Date) async throws -> [String] {
        var ids: [String] = [], token: String?
        // Gmail's search takes whole seconds. Rounding down can miss an email from the last moment before the tap,
        // which is better than marking one read that came just after it.
        let query = [mailbox.query, "before:\(Int(date.timeIntervalSince1970))"].compactMap { $0 }.joined(separator: " ")
        repeat {
            var items = Self.filter(mailbox, unread: true).filter { $0.name != "q" } + [.init(name: "q", value: query), .init(name: "maxResults", value: "500")]
            if let token { items.append(.init(name: "pageToken", value: token)) }
            let list = try await get(MessageList.self, "messages", items)
            ids += list.messages?.map(\.id) ?? []
            token = list.nextPageToken
        } while token != nil
        return ids
    }

    func modify(messageIDs: [String], change: LabelChange) async throws {
        let body = try JSONEncoder().encode(Modify(ids: messageIDs, addLabelIds: change.add.sorted(), removeLabelIds: change.remove.sorted()))
        _ = try await request("messages/batchModify", method: "POST", body: body)
    }

    func send(_ draft: Draft) async throws {
        struct Message: Encodable { var raw: String?, threadId: String? }
        if !draft.files.isEmpty {
            // Sent as it is, not wrapped in JSON, which would make it a third bigger again.
            let edge = "opal-\(UUID().uuidString)"
            var body = Data("--\(edge)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
            body += try JSONEncoder().encode(Message(threadId: draft.threadID))
            body += Data("\r\n--\(edge)\r\nContent-Type: message/rfc822\r\n\r\n\(draft.encoded)\r\n--\(edge)--\r\n".utf8)
            _ = try await request("messages/send", method: "POST", query: [.init(name: "uploadType", value: "multipart")], body: body, isRepeatable: false, upload: "multipart/related; boundary=\(edge)")
            return
        }
        let body = try JSONEncoder().encode(Message(raw: Data(draft.encoded.utf8).base64URL, threadId: draft.threadID))
        _ = try await request("messages/send", method: "POST", body: body, isRepeatable: false)
    }

    static func filter(_ mailbox: Mailbox, unread: Bool = false) -> [URLQueryItem] {
        var items = (mailbox.labelIDs + (unread ? [GmailLabel.unread] : [])).map { URLQueryItem(name: "labelIds", value: $0) }
        if let query = mailbox.query { items.append(.init(name: "q", value: query)) }
        if mailbox.includesSpamAndBin { items.append(.init(name: "includeSpamTrash", value: "true")) }
        return items
    }

    private func page(_ filter: [URLQueryItem], pageToken: String?, soFar: (@Sendable ([MailThread]) async -> Void)? = nil) async throws -> ThreadPage {
        var items = filter + [.init(name: "maxResults", value: String(Self.pageSize))]
        if let pageToken { items.append(.init(name: "pageToken", value: pageToken)) }
        let list = try await get(ThreadList.self, "threads", items)
        let found = list.threads ?? []
        var loaded: [String: MailThread] = [:], finished: Set<String> = [], ready = 0
        // A few at a time, to stay well inside Gmail's per-minute limit.
        try await withThrowingTaskGroup(of: (String, MailThread?).self) { group in
            var waiting = found.makeIterator()
            func addNext() { if let item = waiting.next() { group.addTask { (item.id, try await summary(item)) } } }
            for _ in 0..<6 { addNext() }
            while let (id, thread) = try await group.next() {
                loaded[id] = thread
                finished.insert(id)
                addNext()
                // Hand over whatever is complete from the top down, so nothing shown has to move later.
                let before = ready
                while ready < found.count, finished.contains(found[ready].id) { ready += 1 }
                if ready > before, ready < found.count { await soFar?(found[..<ready].compactMap { loaded[$0.id] }) }
            }
        }
        return ThreadPage(threads: found.compactMap { loaded[$0.id] }, nextPageToken: list.nextPageToken)
    }

    private func summary(_ item: ThreadList.Item) async throws -> MailThread? {
        if let saved = await summaries.thread(item.id, historyID: item.historyId) { return saved }
        let headers = ["From", "To", "Subject", "Date"].map { URLQueryItem(name: "metadataHeaders", value: $0) }
        do {
            guard let thread = MailThread(try await get(GmailThread.self, "threads/\(item.id)", [.init(name: "format", value: "metadata")] + headers)) else { return nil }
            await summaries.save(thread, historyID: item.historyId)
            return thread
        } catch MailError.server(404) { return nil }
    }

    private func get<T: Decodable>(_ type: T.Type, _ path: String, _ query: [URLQueryItem] = []) async throws -> T {
        let data = try await request(path, query: query)
        do { return try JSONDecoder().decode(type, from: data) } catch { throw MailError.badResponse }
    }

    static func url(_ path: String, _ query: [URLQueryItem]) -> URL {
        var parts = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            parts.queryItems = query
            // A plain "+" would reach Google as a space.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacing("+", with: "%2B")
        }
        return parts.url!
    }

    /// `isRepeatable` is false for sending, where trying twice could send two emails. `upload` is the kind of a body
    /// that goes to Gmail's separate address for files.
    private func request(_ path: String, method: String = "GET", query: [URLQueryItem] = [], body: Data? = nil, isRepeatable: Bool = true, upload: String? = nil) async throws -> Data {
        var token = try await auth.accessToken()
        var retriedSignIn = false, waits = 0
        /// An earlier try may have reached Gmail, so a later "offline" doesn't mean nothing happened.
        var mayHaveWorked = false
        func failure(_ error: MailError) -> MailError {
            guard mayHaveWorked else { return error }
            // Asking for something twice changes nothing, so for that a refusal is just a refusal.
            if error.isRefusal { if method != "GET", case .server(let code) = error { return .refusedAfterTrying(code) } else { return error } }
            // Still say it was the server's trouble, so one change that always fails can be given up on.
            if case .server(let code) = error { return .server(max(code, 500)) }
            return .noAnswer
        }
        while true {
            try Task.checkCancellation()
            var url = Self.url(path, query)
            if upload != nil { url = URL(string: url.absoluteString.replacing("/gmail/v1/", with: "/upload/gmail/v1/", maxReplacements: 1))! }
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.httpBody = body
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if body != nil { request.setValue(upload ?? "application/json", forHTTPHeaderField: "Content-Type") }
            let data: Data, response: URLResponse
            do { (data, response) = try await session.data(for: request) }
            catch let error as URLError where error.neverConnected { throw failure(.offline) }
            catch let error as URLError where error.code == .cancelled { throw isRepeatable ? CancellationError() : MailError.maybeSent }
            catch where !isRepeatable { throw MailError.maybeSent }
            catch {
                mayHaveWorked = true
                guard waits < 2 else { throw MailError.noAnswer }
                try await Task.sleep(for: retryDelay * (1 << waits))
                waits += 1
                continue
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { return data }
            let reason = String(decoding: data, as: UTF8.self)
            let isLimited = status == 429 || (status == 403 && reason.localizedCaseInsensitiveContains("rateLimitExceeded"))
            if status == 401 {
                guard !retriedSignIn else { throw failure(.signInExpired) }
                retriedSignIn = true
                do { token = try await auth.accessToken(replacing: token) } catch let error as MailError { throw failure(error) }
            } else if status >= 500, !isRepeatable {
                throw MailError.maybeSent
            } else if isLimited || status >= 500, waits < 5 {
                if status >= 500 { mayHaveWorked = true }
                let asked = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init).map { Duration.seconds(min($0, 60)) }
                try await Task.sleep(for: asked ?? retryDelay * (1 << waits) + retryDelay * Double.random(in: 0...0.3))
                waits += 1
            } else if status == 403, reason.contains("insufficientPermissions") || reason.contains("ACCESS_TOKEN_SCOPE_INSUFFICIENT") {
                throw failure(.missingPermission)
            } else { throw failure(.server(status)) }
        }
    }
}

extension URLError {
    /// The request can't have reached the server.
    var neverConnected: Bool {
        [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost].contains(code)
    }
}

/// Keeps a request on the server it was meant for.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
}
