import Foundation

/// An email to tell the person about.
struct NewEmail: Equatable, Sendable {
    let id: String, threadID: String, sender: String, subject: String
}

/// What Gmail said when it was asked what is new.
struct News: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case checked
        /// Gmail couldn't be asked, or couldn't say.
        case unsure
        /// Google has ended the sign-in. `isNew` is true only the first time.
        case ended(isNew: Bool)
    }
    var state = State.checked
    /// Oldest first.
    var emails: [NewEmail] = []
    /// Emails that have been read, archived or deleted since, so nobody needs telling about them any more.
    var gone: Set<String> = []
}

/// Asks Gmail which emails have arrived in Primary since the last time. It never marks anything read, and asks only who an
/// email is from and its subject.
actor NewMail {
    private let clientID: String, topic: String, storage: AlertStorage, session: URLSession, patience: Duration
    private var access: [String: (token: String, refresh: String, expires: Date)] = [:]
    /// By refresh token, so that two questions at once don't renew the same sign-in twice.
    private var renewing: [String: Task<String, any Error>] = [:]
    private var last: [String: Task<Void, Never>] = [:]

    /// `patience` is how long to wait each time for Gmail to catch up with itself.
    init(clientID: String, topic: String, storage: AlertStorage, session: URLSession = URLSession(configuration: .ephemeral), patience: Duration = .milliseconds(800)) {
        (self.clientID, self.topic, self.storage, self.session, self.patience) = (clientID, topic, storage, session, patience)
    }

    /// Nil if this build isn't set up for notifications.
    static let bundled: NewMail? = {
        func setting(_ name: String) -> String? { (Bundle.main.object(forInfoDictionaryKey: name) as? String).flatMap { $0.isEmpty ? nil : $0 } }
        guard let clientID = setting("NightjarGoogleClientID"), let topic = setting("NightjarAlertTopic"), let storage = AlertStorage.keychain else { return nil }
        return NewMail(clientID: clientID, topic: topic, storage: storage)
    }()

    enum Problem: Error { case ended, tooFarBack, server(Int) }

    /// Whether an email with these labels is a new one in Primary. The same rule as `Mailbox.primary`.
    static func isNew(_ labels: Set<String>, folded: Set<String>) -> Bool {
        labels.isSuperset(of: ["INBOX", "UNREAD"]) && labels.isDisjoint(with: ["SPAM", "TRASH", "SENT", "DRAFT"]) && labels.isDisjoint(with: otherCategories.subtracting(folded))
    }
    private static let otherCategories: Set = ["CATEGORY_SOCIAL", "CATEGORY_PROMOTIONS", "CATEGORY_UPDATES", "CATEGORY_FORUMS"]

    // MARK: Asking

    /// `hint` is how far Gmail said it had got. Two at once would both show the same email, so each waits for the last one in
    /// that account. If this is cancelled, whatever it found is left for next time.
    func check(_ id: String, hint: String?) async -> News {
        let before = last[id], task = Task { await before?.value; return await look(id, hint: hint) }
        last[id] = Task { _ = await task.value }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func look(_ id: String, hint: String?) async -> News {
        guard let account = storage.account(id) else { return News() }
        // It may have been turned off, and even on again, while Gmail was answering.
        func isCurrent() -> Bool { storage.account(id)?.secret == account.secret }
        do {
            guard var progress = storage.progress(id) else {
                let history = try await latest(account)
                if isCurrent() { storage.save(AlertProgress(history: history), of: id) }
                return News(state: .unsure)
            }
            let isDue = storage.standing(id).watched < .now - 86_400, start = progress.history
            async let isWatching = isDue ? (try? watch(account)) != nil : false
            var news = News(), ids: [String] = []
            for attempt in 0... {
                // Always from the same place, so that a later answer has everything an earlier one had.
                do { (ids, news.gone, progress.history) = try await changes(account, since: start) } catch Problem.tooFarBack {
                    progress.history = try await latest(account)
                    news.state = .unsure
                }
                // Gmail can say that something changed before it can say what.
                let isBehind = hint.flatMap(UInt64.init).map { $0 > UInt64(progress.history) ?? 0 } ?? false
                guard ids.isEmpty, isBehind, attempt < 4, news.state == .checked else { break }
                try await Task.sleep(for: patience)
            }
            ids.removeAll { progress.shown.contains($0) || news.gone.contains($0) }
            news.emails = try await emails(ids.suffix(8), account)
            progress.shown = (progress.shown + news.emails.map(\.id)).suffix(60)
            let hasWatched = await isWatching
            // Too late to be shown, so it mustn't count as shown.
            try Task.checkCancellation()
            guard isCurrent() else { return News() }
            storage.save(progress, of: id)
            if hasWatched { storage.change(id) { $0.watched = .now } }
            return news
        } catch Problem.ended {
            guard isCurrent() else { return News() }
            // Signed in again meanwhile.
            guard storage.account(id)?.refreshToken == account.refreshToken else { return await look(id, hint: hint) }
            let ended = account.refreshToken.accountID, isNew = storage.standing(id).ended != ended
            storage.change(id) { $0.ended = ended }
            return News(state: .ended(isNew: isNew))
        } catch { return News(state: .unsure) }
    }

    /// What arrived, and what has been read or put away, in order, since that point.
    private func changes(_ account: AlertAccount, since start: String) async throws -> (added: [String], gone: Set<String>, history: String) {
        struct Reply: Decodable {
            struct Change: Decodable {
                struct Item: Decodable { struct Message: Decodable { let id: String, labelIds: [String]? }; let message: Message, labelIds: [String]? }
                let messagesAdded: [Item]?, messagesDeleted: [Item]?, labelsAdded: [Item]?, labelsRemoved: [Item]?
            }
            let history: [Change]?, historyId: String?, nextPageToken: String?
        }
        var added: [String] = [], gone: Set<String> = [], latest = start, page: String?, pages = 0
        repeat {
            let types = ["messageAdded", "messageDeleted", "labelAdded", "labelRemoved"].map { URLQueryItem(name: "historyTypes", value: $0) }
            // There is only half a minute, which more than this many changes could use up every time.
            pages += 1
            guard pages <= 12 else { throw Problem.tooFarBack }
            let query = types + [.init(name: "startHistoryId", value: start), .init(name: "maxResults", value: "500")] + (page.map { [.init(name: "pageToken", value: $0)] } ?? []), reply: Reply
            // Gmail remembers changes for about a week.
            do { reply = try await get(Reply.self, "history", query, account) } catch Problem.server(404) { throw Problem.tooFarBack }
            for change in reply.history ?? [] {
                for item in change.messagesAdded ?? [] where Self.isNew(Set(item.message.labelIds ?? []), folded: account.folded) && !added.contains(item.message.id) { added.append(item.message.id) }
                gone.formUnion((change.messagesDeleted ?? []).map(\.message.id))
                for item in change.labelsRemoved ?? [] where !Set(item.labelIds ?? []).isDisjoint(with: ["UNREAD", "INBOX"]) { gone.insert(item.message.id) }
                // Marked unread, or put back.
                for item in change.labelsAdded ?? [] where !Set(item.labelIds ?? []).isDisjoint(with: ["UNREAD", "INBOX"]) { gone.remove(item.message.id) }
            }
            latest = reply.historyId ?? latest
            page = reply.nextPageToken
        } while page != nil
        return (added, gone, latest)
    }

    private func latest(_ account: AlertAccount) async throws -> String {
        struct Profile: Decodable { let historyId: String }
        return try await get(Profile.self, "profile", [], account).historyId
    }

    private func emails(_ ids: ArraySlice<String>, _ account: AlertAccount) async throws -> [NewEmail] {
        struct Message: Decodable {
            struct Payload: Decodable { struct Header: Decodable { let name: String, value: String }; let headers: [Header]? }
            let id: String, threadId: String, labelIds: [String]?, payload: Payload?
            func header(_ name: String) -> String { payload?.headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        }
        let found = try await withThrowingTaskGroup(of: Message?.self) { group in
            for id in ids {
                group.addTask {
                    let query = [("format", "metadata"), ("metadataHeaders", "From"), ("metadataHeaders", "Subject")].map { URLQueryItem(name: $0.0, value: $0.1) }
                    // It can have been deleted a moment ago.
                    do { return try await self.get(Message.self, "messages/\(id)", query, account) } catch Problem.server(404) { return nil }
                }
            }
            var found: [String: Message] = [:]
            for try await message in group { if let message { found[message.id] = message } }
            return found
        }
        return ids.compactMap { found[$0] }.filter { Self.isNew(Set($0.labelIds ?? []), folded: account.folded) }.map {
            let from = $0.header("From"), subject = $0.header("Subject")
            return NewEmail(id: $0.id, threadID: $0.threadId, sender: MailContact.list(from).first?.name ?? (from.isEmpty ? MailContact.unknown.name : from), subject: subject.isEmpty ? "(No subject)" : subject)
        }
    }

    /// Asks Gmail to say when something changes, and returns how far the account has got. Email that isn't in Primary, and
    /// what you write yourself, are left out, so they don't wake the device.
    @discardableResult func watch(_ account: AlertAccount) async throws -> String {
        struct Watch: Encodable { let topicName: String, labelIds: [String], labelFilterBehavior = "exclude" }
        struct Reply: Decodable { let historyId: String }
        let left = Self.otherCategories.subtracting(account.folded).union(["SPAM", "TRASH", "SENT", "DRAFT"]).sorted()
        return try await get(Reply.self, "watch", [], account, body: JSONEncoder().encode(Watch(topicName: topic, labelIds: left))).historyId
    }

    // MARK: Requests

    private func get<Value: Decodable>(_ type: Value.Type, _ path: String, _ query: [URLQueryItem], _ account: AlertAccount, body: Data? = nil) async throws -> Value {
        var url = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/")!.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, timeoutInterval: 10), tries = 0
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        while true {
            let token = try await token(account)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, status) = try await send(request)
            tries += 1
            if status == 200 { return try JSONDecoder().decode(type, from: data) }
            if status == 401, access[account.id]?.token == token { access[account.id] = nil }
            // Gmail says 403 both for asking too often and for not being allowed.
            let isBusy = status == 429 || status == 403 && String(decoding: data, as: UTF8.self).contains("ateLimitExceeded")
            guard status == 401 || isBusy, tries < 3 else { throw Problem.server(status) }
            if isBusy { try await Task.sleep(for: patience * tries) }
        }
    }

    /// Tries again after a lost connection or a fault at Google. Everything asked here is safe to repeat.
    private func send(_ request: URLRequest) async throws -> (Data, Int) {
        for tries in 1... {
            do {
                let (data, response) = try await session.data(for: request), status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status < 500 || tries == 3 { return (data, status) }
            } catch let error as URLError where error.code != .cancelled && tries < 3 {}
            try await Task.sleep(for: patience * tries)
        }
        throw Problem.server(0)
    }

    private func token(_ account: AlertAccount) async throws -> String {
        // A new sign-in must not go on with what the old one was given.
        if let known = access[account.id], known.refresh == account.refreshToken, known.expires > .now + 60 { return known.token }
        if let task = renewing[account.refreshToken] { return try await task.value }
        let task = Task { try await renew(account) }
        renewing[account.refreshToken] = task
        defer { renewing[account.refreshToken] = nil }
        return try await task.value
    }

    private func renew(_ account: AlertAccount) async throws -> String {
        struct Reply: Decodable { let access_token: String, expires_in: Double }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let safe = CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))
        request.httpBody = Data([("grant_type", "refresh_token"), ("client_id", clientID), ("refresh_token", account.refreshToken)]
            .map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: safe) ?? "")" }.joined(separator: "&").utf8)
        let (data, status) = try await send(request)
        if status == 400 || status == 401 { throw Problem.ended }
        guard status == 200 else { throw Problem.server(status) }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        access[account.id] = (reply.access_token, account.refreshToken, .now + reply.expires_in)
        return reply.access_token
    }
}
