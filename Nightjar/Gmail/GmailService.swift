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
    /// For checking each of a sender's emails, or of those you sent, and for conversations fetched ahead. Gmail allows 6,000 units a minute and
    /// each email costs 20, so together they leave a third for what the person does meanwhile.
    private let pace: Pace
    /// Everything this account asks for.
    private let budget: Budget

    init(auth: GoogleAuth, session: URLSession = .shared, retryDelay: Duration = .seconds(1), pace: Pace = Pace(200, in: .seconds(60)), budget: Budget = Budget()) {
        self.budget = budget
        self.pace = pace
        self.auth = auth
        self.session = session
        self.retryDelay = retryDelay
    }

    private struct Profile: Decodable { let emailAddress: String }
    private struct LabelList: Decodable { struct Item: Decodable { let id: String, name: String, type: String? }; let labels: [Item]? }
    private struct ThreadList: Decodable { struct Item: Decodable { let id: String }; let threads: [Item]?, nextPageToken: String? }
    private struct MatchList: Decodable { struct Item: Decodable { let id: String, threadId: String }; let messages: [Item]?, nextPageToken: String? }
    private struct MessageList: Decodable { struct Item: Decodable { let id: String }; let messages: [Item]?, nextPageToken: String? }
    private struct AttachmentBody: Decodable { let data: String? }
    private struct Modify: Encodable { let ids: [String], addLabelIds: [String], removeLabelIds: [String] }

    /// Conversations already fetched. Gmail's history says what has changed since, so the rest needn't be asked for again.
    private actor SummaryCache {
        private var saved: [String: MailThread] = [:], order: [String] = []
        /// The point in Gmail's history that everything saved is up to date with. Nil until it is known.
        private(set) var point: String?
        /// Goes up with every change, to spot a conversation that was asked for before one and arrived after it.
        private(set) var version = 0
        /// What was asked for here lately, or is on its way. Gmail's history can be a little behind, or have a newer change from somewhere else.
        private var recent: [String: (change: LabelChange, at: ContinuousClock.Instant)] = [:]
        private var writing: Set<String> = []
        /// What `recent` had for those being written, to go back to if Gmail refuses.
        private var before: [String: (change: LabelChange, at: ContinuousClock.Instant)] = [:]
        /// Messages whose history disagreed with a change on its way, so its answer says nothing about how they are now.
        private var disturbed: Set<String> = []

        /// Nil too if it lacks any of these emails, which Gmail has just said are in it.
        func thread(_ id: String, having emails: Set<String>) -> MailThread? {
            saved[id].flatMap { emails.subtracting($0.drafts).isSubset(of: $0.messages.map(\.id)) ? $0 : nil }
        }

        func save(_ thread: MailThread, askedAt version: Int) {
            guard version == self.version, point != nil else { return }
            if saved.updateValue(thread, forKey: thread.id) == nil { order.append(thread.id) }
            // The oldest go first, a few at a time. Forgetting them all would mean asking for every one again.
            // More than anyone scrolls through, because going through a longer list than this would never find one that is still here.
            if order.count > 5000 {
                for id in order.prefix(500) { saved[id] = nil }
                order.removeFirst(500)
            }
        }

        /// Starts again from a new point, because what happened before it isn't known.
        func restart(at point: String?, insteadOf old: String?) {
            guard self.point == old else { return }
            (saved, order, self.point) = ([:], [], point)
            version += 1
        }

        /// Takes in everything that has happened since `start`. Returns false if something else has moved on from there meanwhile.
        func update(with changes: [History.Change], from start: String, to point: String) -> Bool {
            guard self.point == start else { return false }
            self.point = point
            guard !changes.isEmpty else { return true }
            version += 1
            recent = recent.filter { writing.contains($0.key) || .now - $0.value.at < .seconds(120) }
            // Only how each message ended up matters, so something done and undone needn't be asked for again.
            var results: [String: (thread: String, change: LabelChange)] = [:], renewed: Set<String> = []
            for change in changes {
                renewed.formUnion(((change.messagesAdded ?? []) + (change.messagesDeleted ?? [])).map(\.message.threadId))
                for (items, isAdded) in [(change.labelsAdded, true), (change.labelsRemoved, false)] {
                    for item in items ?? [] {
                        let labels = Set(item.labelIds ?? [])
                        var result = results[item.message.id]?.change ?? LabelChange()
                        result = LabelChange(add: isAdded ? result.add.union(labels) : result.add.subtracting(labels), remove: isAdded ? result.remove.subtracting(labels) : result.remove.union(labels))
                        results[item.message.id] = (item.message.threadId, result)
                    }
                }
            }
            for (id, result) in results {
                if let own = recent[id]?.change, !own.add.isDisjoint(with: result.change.remove) || !own.remove.isDisjoint(with: result.change.add) {
                    // Which of the two came last isn't known.
                    if writing.contains(id) { disturbed.insert(id) }
                    renewed.insert(result.thread)
                } else { _ = saved[result.thread]?.apply([LabelEdit(messageIDs: [id], change: result.change)]) }
            }
            forget(renewed)
            return true
        }

        /// A change made here is about to be sent.
        func willChange(_ messageIDs: Set<String>, _ change: LabelChange) {
            writing = messageIDs
            disturbed = []
            before = recent.filter { messageIDs.contains($0.key) }
            for id in messageIDs {
                // The last thing asked for each label, because a star says nothing about whether it was read.
                let known = recent[id]?.change ?? LabelChange()
                recent[id] = (LabelChange(add: known.add.subtracting(change.remove).union(change.add), remove: known.remove.subtracting(change.add).union(change.remove)), .now)
            }
        }

        enum Outcome { case done, refused, unknown }
        func didChange(_ messageIDs: Set<String>, _ change: LabelChange, _ outcome: Outcome) {
            writing = []
            // Nothing happened, so everything saved is still right.
            if outcome == .refused { return messageIDs.forEach { recent[$0] = before[$0] } }
            version += 1
            for id in messageIDs { recent[id]?.at = .now }
            let unsure = outcome == .unknown ? messageIDs : disturbed
            forget(Set(saved.values.filter { !unsure.isEmpty && $0.messages.contains { unsure.contains($0.id) } }.map(\.id)))
            for id in saved.filter({ $0.value.messages.contains { messageIDs.contains($0.id) } }).keys { _ = saved[id]?.apply([LabelEdit(messageIDs: messageIDs, change: change)]) }
        }

        private func forget(_ threads: Set<String>) {
            let gone = threads.filter { saved.removeValue(forKey: $0) != nil }
            if !gone.isEmpty { order.removeAll(where: gone.contains) }
        }
    }

    /// What has happened in the account, oldest first.
    private struct History: Decodable {
        struct Message: Decodable { let id: String, threadId: String }
        struct Item: Decodable { let message: Message, labelIds: [String]? }
        struct Change: Decodable { let messagesAdded: [Item]?, messagesDeleted: [Item]?, labelsAdded: [Item]?, labelsRemoved: [Item]? }
        let history: [Change]?, historyId: String?, nextPageToken: String?
    }

    /// Brings the conversations already fetched up to date. It costs 2 of Gmail's units however many there are, and fetching each one again would cost 40.
    ///
    /// Returns what went wrong, if it did, so a list that loaded isn't lost over it.
    private func updateSummaries() async throws -> MailError? {
        do { try await followHistory() } catch let error as MailError where !error.needsSignIn { return error }
        return nil
    }

    /// For when that went wrong. The list has loaded since, so it may well work now.
    private func recoverSummaries() async throws {
        // With nothing fetched yet there is nothing to save, and mail comes first.
        guard let point = await summaries.point, let error = try await updateSummaries() else { return }
        // Asking for everything again is the last thing to do then, and what is on screen can stay.
        if error == .busy || error == .offline { throw error }
        // This only saves asking. Without it, every conversation is asked for instead of guessing.
        await summaries.restart(at: nil, insteadOf: point)
    }

    private func followHistory() async throws {
        struct Now: Decodable { let historyId: String? }
        while true {
            guard let start = await summaries.point else { return await summaries.restart(at: try await get(Now.self, "profile", isPatient: false).historyId, insteadOf: nil) }
            var changes: [History.Change] = [], latest: String?, token: String?, pages = 0
            do {
                repeat {
                    let reply = try await get(History.self, "history", [.init(name: "startHistoryId", value: start), .init(name: "maxResults", value: "500")] + (token.map { [.init(name: "pageToken", value: $0)] } ?? []), isPatient: false)
                    changes += reply.history ?? []
                    (latest, token, pages) = (reply.historyId, reply.nextPageToken, pages + 1)
                } while token != nil && pages < 10
            // Gmail remembers changes for about a week.
            } catch MailError.server(404) { latest = nil }
            guard token == nil, let latest else {
                await summaries.restart(at: nil, insteadOf: start)
                continue
            }
            if await summaries.update(with: changes, from: start, to: latest) { return }
        }
    }

    /// Spreads out a long run of requests, so it can't use up what Gmail allows in a minute and stop everything else.
    actor Pace {
        private let most: Int, window: Duration
        private var used: [ContinuousClock.Instant] = []
        init(_ most: Int, in window: Duration) { (self.most, self.window) = (most, window) }

        /// `cost` is how many it counts as.
        func wait(for cost: Int = 1) async throws {
            let cost = min(cost, most)
            while true {
                try Task.checkCancellation()
                let start = ContinuousClock.now - window
                used.removeAll { $0 < start }
                guard used.count + cost > most, let first = used.first else { return used += Array(repeating: .now, count: cost) }
                try await Task.sleep(for: first - start + .milliseconds(5))
            }
        }
    }

    /// Counts what is used of the 6,000 units Gmail allows in a minute. What can wait does so before they run out, so there
    /// are always some left for what the person does, and Gmail doesn't start refusing everything.
    actor Budget {
        /// How much of it may be gone before each kind of request waits. Nothing the person is waiting to have done ever does.
        static let first = 5500, lists = 5000, checks = 4000, ahead = 3000
        private let window: Duration
        private var used: [(at: ContinuousClock.Instant, units: Int)] = [], total = 0
        private var pausedUntil: ContinuousClock.Instant = .now
        init(window: Duration = .seconds(60)) { self.window = window }

        func spend(_ units: Int, below most: Int?) async throws {
            while true {
                try Task.checkCancellation()
                let now = ContinuousClock.now, gone = used.prefix { $0.at < now - window }
                total -= gone.reduce(0) { $0 + $1.units }
                used.removeFirst(gone.count)
                var wait = Duration.zero
                if let most {
                    if total + units > most, let first = used.first { wait = first.at + window - now + .milliseconds(5) }
                    wait = max(wait, pausedUntil - now)
                }
                if wait <= .zero {
                    used.append((now, units))
                    return total += units
                }
                try await Task.sleep(for: wait)
            }
        }

        /// Gmail has had enough all the same, such as from another app on this account.
        func pause() { pausedUntil = max(pausedUntil, .now + window / 6) }

        /// What Gmail counts a request as.
        static func cost(_ path: String, _ query: [URLQueryItem]) -> Int {
            let isWhole = query.contains { $0.name == "format" && $0.value == "full" }, parts = path.split(separator: "/")
            switch (parts.first, parts.count) {
            case ("threads", 1): return 10
            case ("threads", _): return isWhole ? 120 : 40
            case ("messages", 1): return 5
            case ("messages", _): return parts.last == "batchModify" ? 50 : parts.last == "send" ? 100 : isWhole ? 60 : 20
            case ("history", _): return 2
            case ("drafts", _) where isWhole: return 60
            case ("profile", _), ("labels", 1): return 1
            default: return parts.last == "send" ? 100 : 20
            }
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
        UserLabel.sorted((try await get(LabelList.self, "labels").labels ?? []).filter { $0.type == "user" }.map { UserLabel(id: $0.id, name: $0.name) })
    }

    /// Gmail has no way to ask which tabs someone uses, but `category:primary` follows them. So this looks whether the
    /// newest email in each category is in Primary as well.
    func foldedCategories() async throws -> [String: Bool] {
        try await withThrowingTaskGroup(of: (String, Bool)?.self) { group in
            for category in GmailLabel.otherCategories {
                group.addTask {
                    let place = [GmailLabel.inbox, category].map { URLQueryItem(name: "labelIds", value: $0) } + [.init(name: "maxResults", value: "5")]
                    async let all = get(MessageList.self, "messages", place), inPrimary = get(MessageList.self, "messages", place + [.init(name: "q", value: "category:primary")])
                    let ids = Set(try await all.messages?.map(\.id) ?? []), shown = Set(try await inPrimary.messages?.map(\.id) ?? [])
                    // More than half, because one that was moved a moment ago can still be found in both.
                    let both = ids.intersection(shown).count * 2
                    // Half of them says nothing either way.
                    return both == ids.count ? nil : (category, both > ids.count)
                }
            }
            return try await group.reduce(into: [:]) { found, answer in if let answer { found[answer.0] = answer.1 } }
        }
    }

    func createLabel(_ name: String) async throws -> UserLabel { try await label("labels", method: "POST", name: name) }
    func renameLabel(_ id: String, to name: String) async throws -> UserLabel { try await label("labels/\(id)", method: "PATCH", name: name) }

    private func label(_ path: String, method: String, name: String) async throws -> UserLabel {
        do {
            let data = try await request(path, method: method, body: JSONEncoder().encode(["name": name]))
            guard let item = try? JSONDecoder().decode(LabelList.Item.self, from: data) else { throw MailError.badResponse }
            return UserLabel(id: item.id, name: item.name)
        // After a lost answer, a name already in use is probably this very label, so that isn't called a clash here.
        } catch MailError.server(409) { throw LabelProblem.taken(name) }
        catch MailError.server(400), MailError.refusedAfterTrying(400) { throw LabelProblem.refused }
        catch MailError.server(404), MailError.refusedAfterTrying(404) { throw LabelProblem.gone }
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

    func recentEmails(from address: String) async throws -> [SenderEmail] {
        struct List: Decodable { struct Item: Decodable { let id: String, threadId: String }; let messages: [Item]? }
        var waiting = (try await get(List.self, "messages", [.init(name: "q", value: Self.query(from: address)), .init(name: "maxResults", value: "30")]).messages ?? [])[...]
        var threads: [String: GmailThread] = [:], emails: [SenderEmail] = []
        while emails.count < 10, !waiting.isEmpty {
            let some = waiting.prefix(10), missing = Set(some.map(\.threadId)).subtracting(threads.keys)
            waiting = waiting.dropFirst(some.count)
            try await withThrowingTaskGroup(of: GmailThread?.self) { group in
                for id in missing { group.addTask { do { return try await metadata(id) } catch MailError.server(404) { return nil } } }
                for try await thread in group { if let thread { threads[thread.id] = thread } }
            }
            for item in some {
                // Gmail's search also finds addresses that only look alike, so the sender is checked here.
                guard let found = threads[item.threadId], let thread = MailThread(found), let message = found.messages?.first(where: { $0.id == item.id }), Self.isFrom(address, message),
                      Set(message.labelIds ?? []).isDisjoint(with: [GmailLabel.spam, GmailLabel.trash, GmailLabel.draft]) else { continue }
                emails.append(SenderEmail(id: item.id, subject: message.header("Subject").flatMap { $0.isEmpty ? nil : $0 } ?? MailThread.noSubject, date: message.date, thread: thread))
            }
        }
        return Array(emails.prefix(10))
    }

    /// Gmail leaves out Spam and Bin by itself. The address can't hold a quote mark, because `MailContact.isAddress` doesn't allow one.
    private static func query(from address: String) -> String { "from:\"\(address)\" -in:drafts -in:chats" }
    private static func isFrom(_ address: String, _ message: GmailMessage) -> Bool { MailContact.list(message.header("From")).contains { $0.isAt(address) } }

    func messages(in threadID: String) async throws -> [MailMessage] { try await messages(in: threadID, below: nil) }

    private func messages(in threadID: String, below most: Int?) async throws -> [MailMessage] {
        (try await get(GmailThread.self, "threads/\(threadID)", [.init(name: "format", value: "full")], below: most).messages ?? []).map { MailMessage($0) }
    }

    func messagesAhead(in threadID: String) async throws -> [MailMessage] {
        // A whole conversation costs as much as six emails.
        try await pace.wait(for: 6)
        return try await messages(in: threadID, below: Budget.ahead)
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

    func attachment(_ file: MailAttachment, of messageID: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        do { return try await contents(of: file, in: messageID, progress) } catch MailError.server(let code) where Self.isGone(code) && file.attachmentID != nil {
            // Gmail's IDs for files don't last. The email itself never changes, so the same file is in the same place.
            do {
                let files = try await get(GmailMessage.self, "messages/\(messageID)", [.init(name: "format", value: "full")]).payload.map { $0.attachments + $0.embedded } ?? []
                guard let same = files.first(where: { ($0.position, $0.name, $0.type, $0.size) == (file.position, file.name, file.type, file.size) }) else { throw MailError.fileUnavailable }
                return try await contents(of: same, in: messageID, progress)
            } catch MailError.server(let code) where Self.isGone(code) { throw MailError.fileUnavailable }
        }
    }

    private static func isGone(_ code: Int) -> Bool { [400, 404, 410].contains(code) }

    private func contents(of file: MailAttachment, in messageID: String, _ progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        if let id = file.attachmentID {
            return try await request("messages/\(messageID)/attachments/\(id)") { try await Download.run($0, in: session, size: file.size, progress: progress) }
        }
        guard file.isAvailable, let data = Data(base64URL: file.data ?? "") else { throw MailError.fileUnavailable }
        guard data.count >= file.size else { throw MailError.badResponse }
        return data
    }

    func unreadCount(in mailbox: Mailbox) async throws -> UnreadCount {
        let list = try await get(MessageList.self, "messages", Self.filter(mailbox, unread: true) + [.init(name: "maxResults", value: "99")])
        return UnreadCount(value: list.messages?.count ?? 0, hasMore: list.nextPageToken != nil)
    }

    func unreadMessageIDs(in mailbox: Mailbox, before date: Date) async throws -> [String] {
        // Gmail's search takes whole seconds. Rounding down can miss an email from the last moment before the tap,
        // which is better than marking one read that came just after it.
        let query = [mailbox.query, "before:\(Int(date.timeIntervalSince1970))"].compactMap { $0 }.joined(separator: " ")
        return try await messageIDs(Self.filter(mailbox, unread: true).filter { $0.name != "q" } + [.init(name: "q", value: query)])
    }

    /// Every message that matches, from every page, newest first.
    private func messageIDs(_ filter: [URLQueryItem]) async throws -> [String] {
        var ids: [String] = [], token: String?
        repeat {
            var items = filter + [.init(name: "maxResults", value: "500")]
            if let token { items.append(.init(name: "pageToken", value: token)) }
            let list = try await get(MessageList.self, "messages", items)
            ids += list.messages?.map(\.id) ?? []
            token = list.nextPageToken
        } while token != nil
        return ids
    }

    func sentEmails(pageToken: String?) async throws -> (emails: [SentEmail], next: String?) {
        let list = try await get(MessageList.self, "messages", [.init(name: "labelIds", value: GmailLabel.sent), .init(name: "maxResults", value: "25")] + (pageToken.map { [.init(name: "pageToken", value: $0)] } ?? []))
        let emails = try await withThrowingTaskGroup(of: SentEmail?.self) { group in
            var waiting = (list.messages ?? []).makeIterator(), found: [SentEmail] = []
            func addNext() { if let id = waiting.next()?.id { group.addTask { try await self.recipients(of: id) } } }
            for _ in 0..<5 { addNext() }
            while let email = try await group.next() {
                if let email { found.append(email) }
                addNext()
            }
            return found
        }
        return (emails.sorted { $0.date > $1.date }, list.nextPageToken)
    }

    /// Nil if it has gone. Asks for nothing but who it went to and when.
    private func recipients(of id: String) async throws -> SentEmail? {
        // Shares its allowance with moving a sender's emails, so the two together still leave room for everything else.
        try await pace.wait()
        do {
            let names = ["To", "Cc", "Bcc"], message = try await get(GmailMessage.self, "messages/\(id)", [.init(name: "format", value: "metadata"), .init(name: "fields", value: "id,internalDate,payload/headers")] + names.map { .init(name: "metadataHeaders", value: $0) }, below: Budget.checks)
            return SentEmail(people: names.flatMap { MailContact.list(message.header($0)) }, date: message.date)
        } catch MailError.server(404) { return nil }
    }

    func messages(from address: String, before date: Date, inInbox: Bool, knowing labels: Set<String>) async throws -> [MessageRef] {
        let place: [URLQueryItem] = inInbox ? [.init(name: "labelIds", value: GmailLabel.inbox)] : []
        let found = try await messageIDs([.init(name: "q", value: "\(Self.query(from: address)) before:\(Int(date.timeIntervalSince1970))")] + place)
        // Gmail's search also finds addresses that only look alike, so every one is checked before anything moves. Its
        // labels come in the same answer, so they are what it had at one moment, and Undo can put exactly those back.
        var known: [String: Set<String>] = [:]
        try await withThrowingTaskGroup(of: (String, Set<String>?).self) { group in
            var waiting = found.makeIterator()
            func addNext() { if let id = waiting.next() { group.addTask { (id, try await self.labels(of: id, ifFrom: address)) } } }
            for _ in 0..<8 { addNext() }
            while let (id, labels) = try await group.next() {
                known[id] = labels
                addNext()
            }
        }
        return found.compactMap { id in
            guard let has = known[id], has.isDisjoint(with: [GmailLabel.spam, GmailLabel.trash, GmailLabel.draft]), !inInbox || has.contains(GmailLabel.inbox) else { return nil }
            return MessageRef(id: id, labels: has.intersection(labels))
        }
    }

    /// Nil if it is from someone else, or has gone.
    private func labels(of id: String, ifFrom address: String) async throws -> Set<String>? {
        try await pace.wait()
        do {
            let message = try await get(GmailMessage.self, "messages/\(id)", [.init(name: "format", value: "metadata"), .init(name: "metadataHeaders", value: "From"), .init(name: "fields", value: "id,labelIds,payload/headers")], below: Budget.checks)
            return Self.isFrom(address, message) ? Set(message.labelIds ?? []) : nil
        } catch MailError.server(404) { return nil }
    }

    // MARK: Sender rules

    var asksBeforeRules: Bool { true }

    func rules() async throws -> [SenderRule] {
        let data = try await filters()
        guard let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MailError.badResponse }
        return (reply["filter"] as? [[String: Any]] ?? []).compactMap(SenderRule.init)
    }

    func createRule(_ rule: SenderRule) async throws -> SenderRule {
        struct Filter: Encodable {
            struct Criteria: Encodable { let from: String }
            struct Action: Encodable { let addLabelIds: [String], removeLabelIds: [String] }
            let criteria: Criteria, action: Action
        }
        let body = try JSONEncoder().encode(Filter(criteria: .init(from: rule.address), action: .init(addLabelIds: [rule.labelID], removeLabelIds: rule.skipsInbox ? [GmailLabel.inbox] : [])))
        do {
            let data = try await filters(method: "POST", body: body)
            if let made = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]).flatMap(SenderRule.init) { return made }
        } catch MailError.maybeSent {} catch MailError.server(400) { throw MailError.ruleRefused }
        // It may have been made, and may take a moment to be listed. It is never asked for again here, which could leave two.
        for tries in 0..<3 {
            if tries > 0 { try await Task.sleep(for: retryDelay * (1 << tries)) }
            if let made = try? await rules().first(where: { $0.does(rule) }) { return made }
        }
        throw MailError.ruleUncertain
    }

    func deleteRule(_ id: String) async throws {
        do { _ = try await filters("/\(id)", method: "DELETE") } catch MailError.server(404), MailError.refusedAfterTrying(404) {}
    }

    private func filters(_ path: String = "", method: String = "GET", body: Data? = nil) async throws -> Data {
        // Without this permission only rules stop working, so it isn't the same as needing to sign in again.
        do { return try await request("settings/filters\(path)", method: method, body: body, isRepeatable: method != "POST") } catch MailError.missingPermission { throw MailError.rulesNotAllowed }
    }

    func modify(messageIDs: [String], change: LabelChange) async throws {
        let body = try JSONEncoder().encode(Modify(ids: messageIDs, addLabelIds: change.add.sorted(), removeLabelIds: change.remove.sorted()))
        let ids = Set(messageIDs)
        await summaries.willChange(ids, change)
        do { _ = try await request("messages/batchModify", method: "POST", body: body) } catch {
            await summaries.didChange(ids, change, (error as? MailError)?.mayHaveWorked == false ? .refused : .unknown)
            throw error
        }
        await summaries.didChange(ids, change, .done)
    }

    func send(_ draft: Draft) async throws {
        try await checkUnchanged(draft)
        _ = try await post(draft, to: draft.savedID == nil ? "messages/send" : "drafts/send", method: "POST", isRepeatable: false)
    }

    /// Replacing a saved draft twice leaves one draft, but making a new one twice would leave two.
    func save(_ draft: Draft) async throws {
        guard let id = draft.savedID else { return _ = try await post(draft, to: "drafts", method: "POST", isRepeatable: false) }
        for tries in 0... {
            // Every time, because it could be edited somewhere else between one try and the next.
            do { try await checkUnchanged(draft) } catch MailError.draftChanged where tries > 0 { throw MailError.maybeSent }
            do { return _ = try await post(draft, to: "drafts/\(id)", method: "PUT", isRepeatable: false) }
            catch MailError.maybeSent where tries < 2 { try await Task.sleep(for: retryDelay * (1 << tries)) }
        }
    }

    /// Gmail replaces, sends or deletes whatever a draft holds now. It gets a new message each time it is saved, so a
    /// different one means someone's newer words would be lost.
    private func checkUnchanged(_ draft: Draft) async throws {
        guard let id = draft.savedID, let opened = draft.savedMessageID else { return }
        do {
            guard try await get(SavedDraft.self, "drafts/\(id)", [.init(name: "format", value: "minimal")]).message?.id == opened else { throw MailError.draftChanged }
        } catch MailError.server(404) { throw MailError.draftChanged }
    }

    func deleteDraft(messageID: String) async throws -> Bool {
        guard let id = try await savedDraft(messageID) else { return false }
        do { _ = try await request("drafts/\(id)", method: "DELETE") }
        catch MailError.server(404), MailError.refusedAfterTrying(404) {}
        return true
    }

    private struct SavedDraft: Decodable { let id: String?, message: GmailMessage? }

    /// Gmail's ID for the draft that holds this message now, if any does.
    private func savedDraft(_ messageID: String) async throws -> String? {
        struct List: Decodable { let drafts: [SavedDraft]?, nextPageToken: String? }
        var token: String?, found: String?
        repeat {
            let list = try await get(List.self, "drafts", [.init(name: "maxResults", value: "500")] + (token.map { [.init(name: "pageToken", value: $0)] } ?? []))
            found = list.drafts?.first { $0.message?.id == messageID }?.id
            token = list.nextPageToken
        } while found == nil && token != nil
        return found
    }

    func draft(messageID: String) async throws -> Draft? {
        guard let found = try await savedDraft(messageID),
              let message = try await get(SavedDraft.self, "drafts/\(found)", [.init(name: "format", value: "full")]).message, message.id == messageID else { return nil }
        func body(_ id: String) async throws -> Data {
            guard let data = try await get(AttachmentBody.self, "messages/\(message.id)/attachments/\(id)").data.flatMap(Data.init(base64URL:)) else { throw MailError.badResponse }
            return data
        }
        // All of it or nothing: saving a draft with a piece missing would lose that piece.
        var fetched: [String: Data] = [:], files: [DraftFile] = []
        for id in message.payload?.missingBodyIDs ?? [] { fetched[id] = try await body(id) }
        for part in message.payload?.filesOfDraft ?? [] {
            let data: Data
            if let id = part.body?.attachmentId { data = try await body(id) }
            else if let inline = part.body?.data.flatMap(Data.init(base64URL:)) { data = inline }
            else { throw MailError.badResponse }
            let name = (part.filename ?? "").isEmpty ? "Attachment" : part.filename ?? ""
            files.append(DraftFile(name: name, type: part.mimeType ?? "application/octet-stream", data: data, preview: DraftFile.preview(data), contentID: part.header("Content-ID")))
        }
        return try Draft(message, savedID: found, files: files, fetched: fetched)
    }

    /// Hands Gmail a written email, to send or to keep.
    private func post(_ draft: Draft, to path: String, method: String, isRepeatable: Bool) async throws -> Data {
        struct Message: Encodable { var raw: String?, threadId: String? }
        struct Saved: Encodable { let id: String?, message: Message }
        let raw = draft.files.isEmpty && draft.original?.pictures.isEmpty != false ? Data(draft.encoded.utf8).base64URL : nil, message = Message(raw: raw, threadId: draft.threadID)
        let details = try path.hasPrefix("drafts") ? JSONEncoder().encode(Saved(id: draft.savedID, message: message)) : JSONEncoder().encode(message)
        guard raw == nil else { return try await request(path, method: method, body: details, isRepeatable: isRepeatable) }
        // Sent as it is, not wrapped in JSON, which would make it a third bigger again.
        let edge = "nightjar-\(UUID().uuidString)"
        let body = Data("--\(edge)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8) + details
            + Data("\r\n--\(edge)\r\nContent-Type: message/rfc822\r\n\r\n\(draft.encoded)\r\n--\(edge)--\r\n".utf8)
        return try await request(path, method: method, query: [.init(name: "uploadType", value: "multipart")], body: body, isRepeatable: isRepeatable, upload: "multipart/related; boundary=\(edge)")
    }

    static func filter(_ mailbox: Mailbox, unread: Bool = false) -> [URLQueryItem] {
        var items = (mailbox.labelIDs + (unread ? [GmailLabel.unread] : [])).map { URLQueryItem(name: "labelIds", value: $0) }
        if let query = mailbox.query { items.append(.init(name: "q", value: query)) }
        if mailbox.includesSpamAndBin { items.append(.init(name: "includeSpamTrash", value: "true")) }
        return items
    }

    private func page(_ filter: [URLQueryItem], pageToken: String?, soFar: (@Sendable ([MailThread]) async -> Void)? = nil) async throws -> ThreadPage {
        // Both before any conversation is fetched, so each is at least as new as the history says.
        async let problem = updateSummaries()
        let (found, next) = try await conversations(filter, pageToken: pageToken)
        if try await problem != nil { try await recoverSummaries() }
        let most = pageToken == nil ? Budget.first : Budget.lists
        var loaded: [String: MailThread] = [:], finished: Set<String> = [], ready = 0
        // A few at a time, to stay well inside Gmail's per-minute limit.
        try await withThrowingTaskGroup(of: (String, MailThread?).self) { group in
            var waiting = found.makeIterator()
            func addNext() { if let item = waiting.next() { group.addTask { (item.id, try await summary(item.id, having: item.emails, below: most)) } } }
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
        return ThreadPage(threads: found.compactMap { loaded[$0.id] }, nextPageToken: next)
    }

    /// The conversations on a page, those with the newest email first, and which of their emails Gmail said match.
    ///
    /// Gmail does that by itself for a label. With a search, which Primary is too, it goes by the oldest email that matches,
    /// so a new reply in an old conversation could be pages down. Emails do come newest first, so those are asked for instead.
    private func conversations(_ filter: [URLQueryItem], pageToken: String?) async throws -> (found: [(id: String, emails: Set<String>)], next: String?) {
        func ask(_ size: Int) -> [URLQueryItem] { filter + [.init(name: "maxResults", value: String(size))] + (pageToken.map { [.init(name: "pageToken", value: $0)] } ?? []) }
        guard filter.contains(where: { $0.name == "q" }) else {
            let list = try await get(ThreadList.self, "threads", ask(Self.pageSize))
            return ((list.threads ?? []).map { ($0.id, []) }, list.nextPageToken)
        }
        let list = try await get(MatchList.self, "messages", ask(40)), emails = Dictionary(grouping: list.messages ?? [], by: \.threadId)
        var seen: Set<String> = []
        return ((list.messages ?? []).filter { seen.insert($0.threadId).inserted }.map { ($0.threadId, Set((emails[$0.threadId] ?? []).map(\.id))) }, list.nextPageToken)
    }

    private func summary(_ id: String, having emails: Set<String>, below most: Int) async throws -> MailThread? {
        if let saved = await summaries.thread(id, having: emails) { return saved }
        let version = await summaries.version
        do {
            guard let thread = MailThread(try await metadata(id, below: most)) else { return nil }
            await summaries.save(thread, askedAt: version)
            return thread
        } catch MailError.server(404) { return nil }
    }

    func thread(_ id: String) async throws -> MailThread? {
        let version = await summaries.version
        do {
            guard let thread = MailThread(try await metadata(id)) else { return nil }
            // As new as can be, so the list shows the same.
            await summaries.save(thread, askedAt: version)
            return thread
        } catch MailError.server(404) { return nil }
    }

    /// A conversation without its contents.
    private func metadata(_ id: String, below most: Int? = nil) async throws -> GmailThread {
        try await get(GmailThread.self, "threads/\(id)", [.init(name: "format", value: "metadata")] + ["From", "To", "Subject", "Date"].map { .init(name: "metadataHeaders", value: $0) }, below: most)
    }

    private func get<T: Decodable>(_ type: T.Type, _ path: String, _ query: [URLQueryItem] = [], isPatient: Bool = true, below most: Int? = nil) async throws -> T {
        let data = try await request(path, query: query, isPatient: isPatient, below: most)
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
    /// that goes to Gmail's separate address for files. `load` replaces the usual way of fetching the answer. `isPatient`
    /// is false for something that can be done without, which is only tried again if Gmail asks for a pause. `most` is how
    /// much of Gmail's limit may be gone before this waits, for something that can.
    private func request(_ path: String, method: String = "GET", query: [URLQueryItem] = [], body: Data? = nil, isRepeatable: Bool = true, isPatient: Bool = true, below most: Int? = nil, upload: String? = nil,
                         load: ((URLRequest) async throws -> (Data, URLResponse))? = nil) async throws -> Data {
        /// Without a sign-in nothing was sent, so a change can't have gone through, whatever happened to the request for one.
        func signIn(replacing old: String? = nil) async throws -> String {
            do { return try await auth.accessToken(replacing: old) } catch let error as MailError where method != "GET" && error.mayHaveWorked { throw MailError.offline }
        }
        var token = try await signIn()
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
            try await budget.spend(Budget.cost(path, query), below: most)
            var url = Self.url(path, query)
            if upload != nil { url = URL(string: url.absoluteString.replacing("/gmail/v1/", with: "/upload/gmail/v1/", maxReplacements: 1))! }
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.httpBody = body
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            // Three tries at the usual minute each would be a long time to look at an empty screen. Whole emails and files can take longer to start.
            if method == "GET", load == nil, !path.contains("/attachments/"), !query.contains(where: { $0.name == "format" && $0.value == "full" }) { request.timeoutInterval = 20 }
            if body != nil { request.setValue(upload ?? "application/json", forHTTPHeaderField: "Content-Type") }
            let data: Data, response: URLResponse
            do { (data, response) = if let load { try await load(request) } else { try await session.data(for: request) } }
            // It arrived, but made no sense.
            catch let error as MailError { throw error }
            catch let error as URLError where error.neverConnected { throw failure(.offline) }
            catch let error as URLError where error.code == .cancelled { throw isRepeatable ? CancellationError() : MailError.maybeSent }
            catch where !isRepeatable { throw MailError.maybeSent }
            catch {
                mayHaveWorked = true
                guard waits < 2, isPatient else { throw MailError.noAnswer }
                try await Task.sleep(for: retryDelay * (1 << waits))
                waits += 1
                continue
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { return data }
            let reason = String(decoding: data, as: UTF8.self)
            let isLimited = status == 429 || (status == 403 && reason.localizedCaseInsensitiveContains("rateLimitExceeded"))
            if isLimited { await budget.pause() }
            if status == 401 {
                guard !retriedSignIn else { throw failure(.signInExpired) }
                retriedSignIn = true
                do { token = try await signIn(replacing: token) } catch let error as MailError { throw failure(error) }
            } else if status >= 500, !isRepeatable {
                throw MailError.maybeSent
            } else if isLimited || (status >= 500 && isPatient), waits < (isPatient ? 5 : 1) {
                if status >= 500 { mayHaveWorked = true }
                let asked = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init).map { Duration.seconds(min($0, 60)) }
                try await Task.sleep(for: asked ?? retryDelay * (1 << waits) + retryDelay * Double.random(in: 0...0.3))
                waits += 1
            } else if isLimited {
                throw failure(.busy)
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
