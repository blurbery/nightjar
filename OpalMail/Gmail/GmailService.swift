import Foundation

/// Talks to the Gmail API directly from the device.
struct GmailService: MailService {
    private static let base = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/")!
    private static let pageSize = 25
    let auth: GoogleAuth
    var session: URLSession = .shared

    private struct Profile: Decodable { let emailAddress: String }
    private struct LabelList: Decodable { struct Item: Decodable { let id: String, name: String, type: String? }; let labels: [Item]? }
    private struct ThreadList: Decodable { struct Item: Decodable { let id: String }; let threads: [Item]?, nextPageToken: String? }
    private struct MessageList: Decodable { struct Item: Decodable { let id: String }; let messages: [Item]?, nextPageToken: String? }
    private struct Modify: Encodable { let ids: [String], addLabelIds: [String], removeLabelIds: [String] }

    func address() async throws -> String { try await get(Profile.self, "profile").emailAddress }

    func labels() async throws -> [UserLabel] {
        (try await get(LabelList.self, "labels").labels ?? []).filter { $0.type == "user" }.map { UserLabel(id: $0.id, name: $0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func threads(in mailbox: Mailbox, pageToken: String?) async throws -> ThreadPage {
        try await page(Self.filter(mailbox), pageToken: pageToken)
    }

    func search(_ text: String, pageToken: String?) async throws -> ThreadPage {
        try await page([.init(name: "q", value: text)], pageToken: pageToken)
    }

    func messages(in threadID: String) async throws -> [MailMessage] {
        (try await get(GmailThread.self, "threads/\(threadID)", [.init(name: "format", value: "full")]).messages ?? [])
            .filter { $0.labelIds?.contains(GmailLabel.draft) != true }.map(MailMessage.init)
    }

    func unreadCount(in mailbox: Mailbox) async throws -> UnreadCount {
        let list = try await get(MessageList.self, "messages", Self.filter(mailbox, unread: true) + [.init(name: "maxResults", value: "99")])
        return UnreadCount(value: list.messages?.count ?? 0, hasMore: list.nextPageToken != nil)
    }

    func unreadMessageIDs(in mailbox: Mailbox) async throws -> [String] {
        var ids: [String] = [], token: String?
        repeat {
            var items = Self.filter(mailbox, unread: true) + [.init(name: "maxResults", value: "500")]
            if let token { items.append(.init(name: "pageToken", value: token)) }
            let list = try await get(MessageList.self, "messages", items)
            ids += list.messages?.map(\.id) ?? []
            token = list.nextPageToken
        } while token != nil
        return ids
    }

    func modify(messageIDs: [String], change: LabelChange) async throws {
        // Gmail accepts at most 1,000 messages in one request.
        for start in stride(from: 0, to: messageIDs.count, by: 1000) {
            let ids = Array(messageIDs[start..<min(start + 1000, messageIDs.count)])
            _ = try await send("messages/batchModify", method: "POST", body: JSONEncoder().encode(Modify(ids: ids, addLabelIds: change.add.sorted(), removeLabelIds: change.remove.sorted())))
        }
    }

    func trash(threadID: String) async throws { _ = try await send("threads/\(threadID)/trash", method: "POST") }
    func untrash(threadID: String) async throws { _ = try await send("threads/\(threadID)/untrash", method: "POST") }

    func send(_ draft: Draft) async throws {
        struct Message: Encodable { let raw: String, threadId: String? }
        let body = try JSONEncoder().encode(Message(raw: Data(draft.encoded.utf8).base64URL, threadId: draft.threadID))
        _ = try await send("messages/send", method: "POST", body: body, isRepeatable: false)
    }

    static func filter(_ mailbox: Mailbox, unread: Bool = false) -> [URLQueryItem] {
        var items = (mailbox.labelIDs + (unread ? [GmailLabel.unread] : [])).map { URLQueryItem(name: "labelIds", value: $0) }
        if let query = mailbox.query { items.append(.init(name: "q", value: query)) }
        if mailbox.includesSpamAndBin { items.append(.init(name: "includeSpamTrash", value: "true")) }
        return items
    }

    private func page(_ filter: [URLQueryItem], pageToken: String?) async throws -> ThreadPage {
        var items = filter + [.init(name: "maxResults", value: String(Self.pageSize))]
        if let pageToken { items.append(.init(name: "pageToken", value: pageToken)) }
        let list = try await get(ThreadList.self, "threads", items)
        let ids = list.threads?.map(\.id) ?? []
        var loaded: [String: MailThread] = [:]
        // A few at a time, to stay well inside Gmail's per-minute limit.
        try await withThrowingTaskGroup(of: MailThread?.self) { group in
            var waiting = ids.makeIterator()
            func addNext() { if let id = waiting.next() { group.addTask { try await summary(id) } } }
            for _ in 0..<6 { addNext() }
            while let thread = try await group.next() {
                if let thread { loaded[thread.id] = thread }
                addNext()
            }
        }
        return ThreadPage(threads: ids.compactMap { loaded[$0] }, nextPageToken: list.nextPageToken)
    }

    private func summary(_ id: String) async throws -> MailThread? {
        let headers = ["From", "To", "Subject"].map { URLQueryItem(name: "metadataHeaders", value: $0) }
        do { return MailThread(try await get(GmailThread.self, "threads/\(id)", [.init(name: "format", value: "metadata")] + headers)) }
        catch MailError.server(404) { return nil }
    }

    private func get<T: Decodable>(_ type: T.Type, _ path: String, _ query: [URLQueryItem] = []) async throws -> T {
        let data = try await send(path, query: query)
        do { return try JSONDecoder().decode(type, from: data) } catch { throw MailError.badResponse }
    }

    private func send(_ path: String, method: String = "GET", query: [URLQueryItem] = [], body: Data? = nil, isRepeatable: Bool = true) async throws -> Data {
        var url = Self.base.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var token = try await auth.accessToken()
        var retriedSignIn = false
        for attempt in 0... {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.httpBody = body
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            let data: Data, response: URLResponse
            do { (data, response) = try await session.data(for: request) }
            catch let error as URLError where error.code == .notConnectedToInternet { throw MailError.offline }
            catch where !isRepeatable { throw MailError.maybeSent }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let limited = status == 429 || (status >= 500 && isRepeatable) || (status == 403 && String(decoding: data, as: UTF8.self).localizedCaseInsensitiveContains("rateLimitExceeded"))
            if (200..<300).contains(status) { return data }
            if status == 401, !retriedSignIn {
                retriedSignIn = true
                token = try await auth.accessToken(replacing: token)
            } else if limited, attempt < 4 {
                try await Task.sleep(for: .seconds(pow(2, Double(attempt)) * 0.5 + .random(in: 0...0.3)))
            } else if status >= 500, !isRepeatable { throw MailError.maybeSent
            } else if status == 401 { throw MailError.signInExpired
            } else if status == 403, String(decoding: data, as: UTF8.self).contains("insufficientPermissions") { throw MailError.missingPermission
            } else { throw MailError.server(status) }
        }
        throw MailError.badResponse
    }
}
