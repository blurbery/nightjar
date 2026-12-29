import Foundation
import Testing
@testable import Nightjar

/// Holds requests back until a test lets them through.
actor Gate {
    private var isOpen: Bool
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var arrivals = 0
    init(isOpen: Bool = true) { self.isOpen = isOpen }
    func close() { isOpen = false }
    func open() { isOpen = true; waiting.forEach { $0.resume() }; waiting = [] }
    func pass() async {
        arrivals += 1
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }
    func waitForArrival(_ count: Int = 1) async { await eventually { self.arrivals >= count } }
}

/// Waits for something to become true, for up to 5 seconds, so a broken app fails a test instead of hanging it.
func eventually(isolation: isolated (any Actor)? = #isolation, _ condition: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    for _ in 0..<2500 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(2))
    }
    Issue.record("Timed out", sourceLocation: sourceLocation)
}

/// A mailbox whose replies can be delayed or refused.
actor ControlledService: MailService {
    private(set) var threads: [MailThread]
    private(set) var sent = 0
    private(set) var changes = 0
    let listing = Gate(), changing = Gate(), sending = Gate(), reading = Gate(), counting = Gate()
    private var failures: [Int: MailError] = [:]
    /// Changes that work, but whose answer is lost.
    private var lostAnswers: Set<Int> = []
    private var isOffline = false
    private var details: [String: [MailMessage]] = [:]
    /// Everything asked of Gmail except changes.
    private(set) var reads = 0
    private var finishError: MailError?
    func failFinishing(_ error: MailError?) { finishError = error }
    let finishing = Gate()
    func finish(_ message: MailMessage) async throws -> MailMessage {
        await finishing.pass()
        if let finishError { throw finishError }
        var message = message
        message.unfinished = nil
        message.text = "Long"
        return message
    }
    let downloading = Gate()
    /// What each file holds, by name. Asking for any other fails.
    private var files: [String: Data] = [:]
    private var fileError: MailError?
    private(set) var downloads: [String] = []
    func setFiles(_ new: [String: Data], error: MailError? = nil) { files = new; fileError = error }
    func attachment(_ file: MailAttachment, of messageID: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        downloads.append(file.name)
        progress(0.5)
        await downloading.pass()
        try Task.checkCancellation()
        if let fileError { throw fileError }
        guard let data = files[file.name] else { throw MailError.fileUnavailable }
        return data
    }
    private var messageError: MailError?
    private var pageError: MailError?
    private var listError: MailError?
    func failListing(_ error: MailError?) { listError = error }
    private var pageSize = 100

    nonisolated let asksBeforeRules: Bool
    init(_ threads: [MailThread], asksBeforeRules: Bool = false) {
        self.threads = threads
        self.asksBeforeRules = asksBeforeRules
    }
    func failChange(_ number: Int, with error: MailError = .server(400)) { failures[number] = error }
    func loseAnswer(to number: Int) { lostAnswers.insert(number) }
    func setOffline(_ offline: Bool) { isOffline = offline }
    func setThreads(_ new: [MailThread]) { threads = new }
    func setMessages(_ messages: [MailMessage], in id: String) { details[id] = messages }
    func failMessages(_ error: MailError?) { messageError = error }
    func page(size: Int, error: MailError?) { pageSize = size; pageError = error }
    func labels(of id: String) -> Set<String> { threads.flatMap(\.messages).first { $0.id == id }?.labels ?? [] }

    func address() -> String { "me@example.com" }
    private var folded: Set<String> = []
    func setFolded(_ categories: Set<String>) { folded = categories }
    let sorting = Gate()
    func foldedCategories() async -> [String: Bool] {
        let answer = Dictionary(uniqueKeysWithValues: GmailLabel.otherCategories.map { ($0, folded.contains($0)) })
        await sorting.pass()
        return answer
    }
    /// What Gmail's search still says is in Primary, while it hasn't noticed the latest changes.
    private var staleSearch: Set<String>?
    func freezeSearch(_ isFrozen: Bool) { staleSearch = isFrozen ? Set(threads.filter { Mailbox.primary.contains($0, folded: folded) }.map(\.id)) : nil }
    private func has(_ mailbox: Mailbox, _ thread: MailThread) -> Bool { mailbox == .primary ? staleSearch?.contains(thread.id) ?? mailbox.contains(thread, folded: folded) : mailbox.contains(thread, folded: folded) }
    private(set) var userLabels: [UserLabel] = []
    func setLabels(_ names: String...) { userLabels = names.map { UserLabel(id: "id-\($0)", name: $0) } }
    let naming = Gate(), labelling = Gate()
    /// What goes wrong with each change to a label, counted from 1, and whether it goes through all the same.
    private var labelFailures: [Int: (error: any Error, works: Bool)] = [:]
    private var labelChanges = 0
    func failLabelChange(_ number: Int, with error: any Error, works: Bool = false) { labelFailures[number] = (error, works) }
    func labels() async -> [UserLabel] {
        // Decided when asked, then delayed.
        let answer = UserLabel.sorted(userLabels)
        await labelling.pass()
        return answer
    }
    func createLabel(_ name: String) async throws -> UserLabel {
        try await changeLabel(UserLabel(id: "new-\(name)", name: name))
    }
    func renameLabel(_ id: String, to name: String) async throws -> UserLabel { try await changeLabel(UserLabel(id: id, name: name)) }
    private func changeLabel(_ label: UserLabel) async throws -> UserLabel {
        labelChanges += 1
        let failure = labelFailures[labelChanges]
        await naming.pass()
        if let failure, !failure.works { throw failure.error }
        // As Gmail does.
        if userLabels.contains(where: { $0.id != label.id && $0.isNamed(label.name) }) { throw LabelProblem.taken(label.name) }
        userLabels = userLabels.filter { $0.id != label.id } + [label]
        if let failure { throw failure.error }
        return label
    }
    private var broken: String?
    func breakLookingUp(_ id: String) { broken = id }
    func thread(_ id: String) throws -> MailThread? {
        if id == broken { throw MailError.server(500) }
        return threads.first { $0.id == id }
    }
    func threads(in mailbox: Mailbox, pageToken: String?) async throws -> ThreadPage {
        // The reply is decided when asked, then delayed, as on a slow connection.
        let found = threads.filter { has(mailbox, $0) }, start = pageToken.flatMap(Int.init) ?? 0
        if start > 0, let pageError { throw pageError }
        if let listError { throw listError }
        await listing.pass()
        return ThreadPage(threads: Array(found.dropFirst(start).prefix(pageSize)), nextPageToken: found.count > start + pageSize ? "\(start + pageSize)" : nil)
    }
    func search(_ text: String, pageToken: String?) -> ThreadPage { ThreadPage(threads: threads.filter { $0.subject.contains(text) }) }
    /// Who sent each message, for those not from a@example.com.
    private var senders: [String: String] = [:]
    func setSender(_ address: String, of ids: String...) { for id in ids { senders[id] = address } }
    /// Everything from an address outside Spam and Bin, drafts left out.
    func from(_ address: String) -> [(message: MessageRef, thread: MailThread)] {
        threads.flatMap { thread in thread.messages.map { ($0, thread) } }
            .filter { senders[$0.0.id] ?? "a@example.com" == address && $0.0.labels.isDisjoint(with: ["SPAM", "TRASH", "DRAFT"]) }
    }
    let finding = Gate(), ruling = Gate()
    private(set) var searches = 0
    func messages(from address: String, before date: Date, inInbox: Bool, knowing labels: Set<String>) async throws -> [MessageRef] {
        if isOffline { throw MailError.offline }
        searches += 1
        let found = from(address).filter { $0.thread.date <= date && (!inInbox || $0.message.has("INBOX")) }.map { MessageRef(id: $0.message.id, labels: $0.message.labels.intersection(labels)) }
        await finding.pass()
        return found
    }
    private(set) var senderRules: [SenderRule] = [], ruleLog: [String] = []
    func setRules(_ rules: SenderRule...) { senderRules = rules }
    /// What goes wrong with each kind of request about rules: "list", "create" or "delete".
    private var ruleFailures: [String: MailError] = [:]
    func failRules(_ kind: String, with error: MailError?) { ruleFailures[kind] = error }
    let checkingRules = Gate()
    func rules() async throws -> [SenderRule] {
        await checkingRules.pass()
        if let error = ruleFailures["list"] { throw error }
        return senderRules
    }
    func createRule(_ rule: SenderRule) async throws -> SenderRule {
        await ruling.pass()
        ruleLog.append("create \(rule.labelID)")
        if let error = ruleFailures["create"] { throw error }
        var made = rule
        made.id = "rule-\(ruleLog.count)"
        senderRules.append(made)
        return made
    }
    func deleteRule(_ id: String) throws {
        ruleLog.append("delete \(id)")
        if let error = ruleFailures["delete"] { throw error }
        senderRules.removeAll { $0.id == id }
    }
    let history = Gate()
    private var historyError: MailError?
    func failHistory(_ error: MailError?) { historyError = error }
    func recentEmails(from address: String) async throws -> [SenderEmail] {
        let answer = from(address).prefix(10).map { SenderEmail(id: $0.message.id, subject: $0.thread.subject, date: $0.thread.date, thread: $0.thread) }, error = historyError
        await history.pass()
        if let error { throw error }
        return answer
    }
    func messages(in threadID: String) async throws -> [MailMessage] {
        reads += 1
        let answer = Result { try contents(of: threadID) }
        await reading.pass()
        return try answer.get()
    }
    private func contents(of threadID: String) throws -> [MailMessage] {
        if let messageError { throw messageError }
        if let messages = details[threadID] { return messages }
        guard let thread = threads.first(where: { $0.id == threadID }) else { throw MailError.server(404) }
        return thread.messages.map { MailMessage(id: $0.id, from: MailContact(name: "A", address: "a@example.com"), date: .now, labels: $0.labels) }
    }
    func unreadCount(in mailbox: Mailbox) async -> UnreadCount {
        reads += 1
        await counting.pass()
        return UnreadCount(value: unread(in: mailbox).count)
    }
    func unreadMessageIDs(in mailbox: Mailbox, before date: Date) throws -> [String] {
        if isOffline { throw MailError.offline }
        return unread(in: mailbox, before: date)
    }
    func unread(in mailbox: Mailbox, before date: Date = .distantFuture) -> [String] { threads.filter { $0.date <= date && (mailbox != .primary || staleSearch?.contains($0.id) != false) }.flatMap(\.messages).filter { (mailbox == .primary && staleSearch != nil || mailbox.contains($0, folded: folded)) && $0.has(GmailLabel.unread) }.map(\.id) }
    func modify(messageIDs: [String], change: LabelChange) async throws {
        if isOffline { throw MailError.offline }
        changes += 1
        let number = changes
        await changing.pass()
        if let error = failures[number] { throw error }
        #expect(messageIDs.count <= 1000)
        for index in threads.indices { _ = threads[index].apply([LabelEdit(messageIDs: Set(messageIDs), change: change)]) }
        if lostAnswers.contains(number) { throw MailError.noAnswer }
    }
    func send(_ draft: Draft) async throws { sent += 1; await sending.pass() }
    private(set) var saved: [Draft] = [], deleted: [String] = []
    private var draftError: MailError?
    func failDrafts(_ error: MailError?) { draftError = error }
    func draft(messageID: String) throws -> Draft? {
        if let draftError { throw draftError }
        guard threads.flatMap(\.messages).contains(where: { $0.id == messageID }) else { return nil }
        return Draft(to: "a@example.com", body: messageID, savedID: "saved-\(messageID)")
    }
    func save(_ draft: Draft) throws {
        if let draftError { throw draftError }
        saved.append(draft)
    }
    let deleting = Gate()
    func deleteDraft(messageID: String) async -> Bool {
        await deleting.pass()
        guard threads.contains(where: { $0.drafts.contains(messageID) }) else { return false }
        deleted.append(messageID)
        threads.removeAll { $0.drafts.contains(messageID) }
        return true
    }
}

@MainActor
struct MailStoreTests {
    private let inbox: Set<String> = ["INBOX", "CATEGORY_PERSONAL"]
    private var unread: Set<String> { inbox.union(["UNREAD"]) }

    /// All from the same moment unless a test says otherwise, so they stay in the order they are given.
    private static let today = Date.now
    private func thread(_ id: String, _ labels: Set<String>..., at date: Date = today) -> MailThread {
        MailThread(id: id, sender: id, subject: id, snippet: "", date: date, messages: labels.enumerated().map { MessageRef(id: "\(id)\($0)", labels: $1) },
                   drafts: labels.enumerated().filter { $1.contains("DRAFT") }.map { "\(id)\($0.offset)" })
    }
    @Test func theNewestIsAlwaysAtTheTop() async {
        let hour = 3600.0, dates = [2, 4, 1, 3].map { Self.today - $0 * hour }
        let service = ControlledService(zip(["a", "b", "c", "d"], dates).map { thread($0, inbox, at: $1) }), store = await opened(service)
        #expect(store.threads.map(\.id) == ["c", "a", "d", "b"])
        // One with a new reply comes up, and those from the same moment stay as they were.
        await service.setThreads([thread("b", inbox, at: Self.today), thread("a", inbox, at: dates[0]), thread("d", inbox, at: dates[0]), thread("c", inbox, at: dates[2])])
        await store.refresh()
        #expect(store.threads.map(\.id) == ["b", "c", "a", "d"])
    }

    private func opened(_ service: any MailService, _ mailbox: Mailbox = .primary) async -> MailStore {
        let store = MailStore(service: service, retryDelay: .seconds(600))
        await store.start()
        if mailbox != .primary { store.show(mailbox) }
        await store.settle()
        return store
    }
    private func ids(_ store: MailStore) -> [String] { store.threads.map(\.id) }
    private func find(_ id: String, _ store: MailStore) throws -> MailThread { try #require(store.threads.first { $0.id == id }) }

    // MARK: Speed

    @Test func goingBackToAViewShowsItAtOnce() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread), thread("s", ["INBOX", "CATEGORY_SOCIAL"])])
        let store = await opened(service)
        store.show(.social)
        #expect(store.threads.isEmpty)
        await store.settle()
        // Changed from another view, so the saved one must not show the old state.
        store.search("a")
        await store.settle()
        store.archive([try find("a", store)])
        await store.settle()
        store.show(.primary)
        #expect(ids(store) == ["b"])
        await store.settle()
        #expect(ids(store) == ["b"])
    }

    @Test func refreshingKeepsLaterPages() async {
        let all = (0..<9).map { thread("t\($0)-", inbox) }, service = ControlledService(all)
        await service.page(size: 3, error: nil)
        let store = await opened(service)
        await store.loadMore()
        #expect(store.threads.count == 6)
        await service.setThreads([thread("new-", inbox)] + all.dropFirst())
        await store.refresh()
        await store.settle()
        #expect(ids(store) == ["new-", "t1-", "t2-", "t3-", "t4-", "t5-"])
        await store.loadMore()
        #expect(ids(store).count == Set(ids(store)).count && store.threads.count == 9)
    }

    @Test func readingAnEmailAsksGmailForOneThing() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)])
        let store = await opened(service), before = await service.reads
        store.open(try find("a", store))
        await store.settle()
        #expect(await service.reads - before == 1)
        #expect(await service.changes == 1)
        #expect(store.unread?.value == 1)
    }

    @Test func emailsFetchedAheadOpenAtOnceAndStayUnread() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread), thread("c", inbox)])
        let store = await opened(service), before = await service.reads
        store.prefetch(["a", "b"])
        await eventually { await service.reads == before + 2 }
        await store.settleFetchingAhead()
        #expect(await service.unread(in: .primary) == ["a0", "b0"])
        store.open(try find("a", store))
        #expect(store.reading?.messages?.map(\.id) == ["a0"] && store.reading?.expanded == ["a0"])
        await store.settle()
        #expect(await service.unread(in: .primary) == ["b0"])
        #expect(await service.reads == before + 2)
    }

    @Test func anEmailFetchedAheadIsFetchedAgainIfAReplyArrives() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service), before = await service.reads
        store.prefetch(["a"])
        await eventually { await service.reads == before + 1 }
        await store.settleFetchingAhead()
        await service.setThreads([thread("a", inbox, unread)])
        await store.refresh()
        store.open(try find("a", store))
        #expect(store.reading?.isOutdated == true)
        await store.settle()
        #expect(store.reading?.messages?.map(\.id) == ["a0", "a1"] && store.reading?.isOutdated == false)
    }

    @Test func aReplyFetchedAheadOfTheListIsShownAndMarkedRead() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service), before = await service.reads
        // The reply arrives after the list was loaded, but before the conversation is fetched ahead.
        await service.setThreads([thread("a", inbox, unread)])
        store.prefetch(["a"])
        await eventually { await service.reads == before + 1 }
        await store.settleFetchingAhead()
        store.open(try find("a", store))
        await store.settle()
        #expect(store.reading?.expanded.contains("a1") == true)
        await eventually { await service.labels(of: "a1") == inbox }
        await store.settle()
    }

    @Test func aReplyThatArrivesWhileWritingStaysUnreadUntilYouAreBack() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service)
        store.open(try find("a", store))
        await store.settle()
        store.compose()
        await service.setThreads([thread("a", inbox, unread)])
        await store.refresh()
        await store.settle()
        #expect(store.reading?.messages?.count == 2)
        #expect(await service.labels(of: "a1") == unread)
        store.draft = nil
        await eventually { await service.labels(of: "a1") == inbox }
        await store.settle()
    }

    @Test func fetchingAheadLeavesRoomForWhatYouAskFor() async throws {
        let names = (0..<100).map { "t\($0)" }
        let service = ControlledService(names.map { thread($0, inbox) })
        let store = await opened(service), before = await service.reads, most = MailStore.mostFetchedAhead
        for start in stride(from: 0, to: 96, by: 8) {
            let already = await service.reads
            store.prefetch(Array(names[start..<(start + 8)]))
            if already - before < most { await eventually { await service.reads >= min(before + most, already + 8) } }
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await service.reads - before == most)
    }

    @Test func replacingAFetchAheadNearTheLimitIsSafe() async throws {
        let names = (0..<60).map { "t\($0)" }
        let service = ControlledService(names.map { thread($0, inbox) })
        let store = await opened(service), before = await service.reads, most = MailStore.mostFetchedAhead
        for start in stride(from: 0, to: 16, by: 8) {
            store.prefetch(Array(names[start..<(start + 8)]))
            await eventually { await service.reads == before + start + 8 }
        }
        // Each replaces the last while it is still waiting to start.
        for start in 16..<36 { store.prefetch(Array(names[start..<(start + 4)])) }
        try await Task.sleep(for: .milliseconds(400))
        store.prefetch(Array(names[40..<48]))
        try await Task.sleep(for: .milliseconds(400))
        #expect(await service.reads - before == most)
    }

    @Test func markingUnreadWinsOverAConversationStillLoading() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service), before = await service.reads
        store.prefetch(["a"])
        await eventually { await service.reads == before + 1 }
        await store.settleFetchingAhead()
        await service.setThreads([thread("a", inbox, inbox)])
        await store.refresh()
        await store.settle()
        await service.reading.close()
        store.open(try find("a", store))
        store.setRead(false, [try #require(store.openThread)])
        await service.reading.open()
        await store.settle()
        #expect(store.reading?.messages?.count == 2)
        #expect(await service.labels(of: "a1") == unread)
    }

    @Test func aLoadYouAskedForReportsItsErrorEvenDuringAQuietOne() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service)
        await service.listing.close()
        store.checkForMail()
        await service.listing.waitForArrival(2)
        await service.failListing(.offline)
        store.show(.social)
        await service.listing.open()
        await store.settle()
        #expect(store.threads.isEmpty && store.errorText != nil)
    }

    @Test func nothingIsMarkedReadWhileTheAppIsAway() async throws {
        let service = ControlledService([thread("a", unread)])
        let store = await opened(service)
        await service.reading.close()
        store.open(try find("a", store))
        store.isInFront = false
        await service.reading.open()
        await store.settle()
        #expect(await service.labels(of: "a0") == unread)
        store.isInFront = true
        await eventually { await service.labels(of: "a0") == inbox }
        await store.settle()
    }

    @Test func newMailAppearsByItself() async {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service)
        let watching = Task { await store.watchForMail(every: .milliseconds(20)) }
        await service.setThreads([thread("new", unread), thread("a", inbox)])
        await eventually { store.threads.first?.id == "new" }
        watching.cancel()
        await store.settle()
        #expect(ids(store) == ["new", "a"])
    }

    @Test func checkingForMailStaysQuietWhenItFails() async {
        let service = ControlledService((0..<3).map { thread("t\($0)-", inbox) })
        let store = await opened(service)
        await service.failListing(.offline)
        store.checkForMail()
        await store.settle()
        #expect(store.toast == nil && store.errorText == nil && store.threads.count == 3)
        await store.refresh()
        #expect(store.toast != nil)
        await store.settle()
    }

    @Test func archivingOpensTheNextEmailBesideTheList() async throws {
        let service = ControlledService([thread("a", inbox), thread("b", inbox), thread("c", inbox)])
        let store = await opened(service)
        store.open(try find("b", store))
        store.archive([try find("b", store)])
        #expect(store.openThread == nil)
        store.toast?.undo?()
        await store.settle()
        store.isBesideList = true
        store.open(try find("b", store))
        store.archive([try find("b", store)])
        #expect(store.openThread?.id == "c")
        store.bin([try find("c", store)])
        #expect(store.openThread?.id == "a")
        store.bin([try find("a", store)])
        #expect(store.openThread == nil)
        await store.settle()
    }

    @Test(arguments: [(Mailbox.bin, "TRASH"), (.spam, "SPAM")])
    func restoringOpensTheNextEmailBesideTheList(box: Mailbox, label: String) async throws {
        let service = ControlledService(["a", "b", "c"].map { thread($0, [label]) })
        let store = await opened(service, box)
        store.isBesideList = true
        store.open(try find("b", store))
        store.restore([try find("b", store)], from: box)
        #expect(ids(store) == ["a", "c"] && store.openThread?.id == "c")
        // Not the open one, so what is being read stays.
        store.restore([try find("a", store)], from: box)
        #expect(store.openThread?.id == "c")
        store.isBesideList = false
        store.restore([try find("c", store)], from: box)
        #expect(store.openThread == nil)
        await store.settle()
    }

    /// Open from Bin, and then from its sender's profile, where the buttons are for the ones that aren't in the bin.
    @Test func theSameConversationCanBeOpenedFromAnotherView() async throws {
        let service = ControlledService([thread("a", ["TRASH"], inbox)]), store = await opened(service, .bin)
        store.open(try find("a", store))
        await store.settle()
        #expect(store.openThread?.messages.map(\.id) == ["a0"] && store.openScope == .bin)
        store.showSender(MailContact(name: "A", address: "a@example.com"))
        await eventually { store.sender?.emails?.isEmpty == false }
        store.open(try #require(store.sender?.emails?.first { $0.id == "a1" }))
        await store.settle()
        #expect(store.openScope == .allMail && store.openThread?.messages.map(\.id) == ["a1"] && store.replyTarget?.id == "a1")
    }

    @Test func mailYouOnlySentCannotBeSorted() async {
        let store = await opened(ControlledService([]))
        #expect(!store.hasReceived([thread("a", ["SENT"])]) && !store.hasReceived([]))
        // What the menu goes by.
        let everything: Set<MailStore.Sorting> = [.category, .importance, .spam], notSpam: Set<MailStore.Sorting> = [.category, .importance]
        #expect(store.sorting([thread("a", ["SENT"])], in: .sent).isEmpty)
        #expect(store.sorting([thread("a", ["SENT"]), thread("b", inbox)], in: .allMail) == everything)
        #expect(store.sorting([thread("a", ["TRASH"])], in: .bin) == notSpam)
        #expect(store.sorting([thread("a", ["SPAM"])], in: .spam) == notSpam)
        #expect(store.hasReceived([thread("a", ["SENT"]), thread("b", ["SENT"], inbox)]) && store.hasReceived([thread("me", ["SENT", "INBOX"])]))
    }

    @Test func longEmailsAreMarkedReadOnlyOnceFetched() async throws {
        let service = ControlledService([thread("a", inbox, unread)])
        let stub = try JSONDecoder().decode(GmailMessage.self, from: Data("{\"id\":\"x\"}".utf8))
        await service.setMessages(["a0", "a1"].map { MailMessage(id: $0, from: .unknown, date: .now, unfinished: stub) }, in: "a")
        await service.failFinishing(.offline)
        let store = await opened(service)
        store.open(try find("a", store))
        await store.settle()
        #expect(store.reading?.failedBodies.keys.sorted() == ["a1"] && store.reading?.expanded == ["a1"])
        #expect(await service.labels(of: "a1") == unread)
        await service.failFinishing(nil)
        store.retryBodies()
        await eventually { await service.labels(of: "a1") == inbox }
        // The older one, still closed, hasn't been fetched for nothing.
        #expect(store.reading?.messages?.map(\.text) == [nil, "Long"])
        await store.settle()
        store.closeThread()
        store.open(try find("a", store))
        #expect(store.reading?.messages?.last?.text == "Long")
        await store.settle()
    }

    @Test func archivingSeveralOpensNothing() async throws {
        let service = ControlledService(["a", "b", "c", "d", "e"].map { thread($0, unread) })
        let store = await opened(service)
        store.isBesideList = true
        store.open(try find("c", store))
        await store.settle()
        store.toggleSelection(try find("a", store))
        store.toggleSelection(try find("c", store))
        store.archive(store.selectedThreads)
        await store.settle()
        #expect(store.openThread == nil)
        store.toast?.undo?()
        await store.settle()
        #expect(await service.unread(in: .primary) == ["a0", "b0", "d0", "e0"])
    }

    @Test func takingAwayAStarDoesNotOpenAnother() async throws {
        let service = ControlledService(["a", "b"].map { thread($0, unread.union(["STARRED"])) })
        let store = await opened(service, .starred)
        store.isBesideList = true
        store.open(try find("a", store))
        await store.settle()
        store.toggleStar(try find("a", store))
        await store.settle()
        #expect(store.openThread == nil && store.threads.first?.isUnread == true)
    }

    @Test func mailMovedElsewhereLeavesLaterPages() async {
        let all = (0..<9).map { thread("t\($0)-", inbox) }, service = ControlledService(all)
        await service.page(size: 3, error: nil)
        let store = await opened(service)
        await store.loadMore()
        await store.loadMore()
        #expect(store.threads.count == 9)
        await service.setThreads(all.filter { $0.id != "t4-" })
        await store.refresh()
        await store.settle()
        #expect(ids(store) == ["t0-", "t1-", "t2-", "t3-", "t5-", "t6-", "t7-", "t8-"])
        #expect(store.nextPage == nil)
    }

    @Test func anEmptiedViewIsNotRemembered() async {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service)
        store.show(.social)
        await store.settle()
        await service.setThreads([])
        store.show(.primary)
        await store.settle()
        store.show(.social)
        await store.settle()
        store.show(.primary)
        #expect(store.threads.isEmpty)
        await store.settle()
    }

    @Test func totalsStayRightWhenACountOverlapsAChange() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)])
        let store = await opened(service)
        await service.counting.close()
        let refresh = Task { await store.refresh() }
        await refresh.value
        await service.counting.waitForArrival(7)
        store.setRead(true, [try find("a", store)])
        await eventually { await service.changes == 1 }
        await service.counting.open()
        await store.settle()
        #expect(store.unread?.value == 1)
    }

    // MARK: Everyday use, on the sample mailbox

    @Test func startingSelectionDoesNotSelectOrChangeMailOnRefresh() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)])
        let store = await opened(service)
        store.beginSelecting()
        await store.refresh()
        await store.settle()
        #expect(store.isSelecting && store.selection.isEmpty && store.markReadTitle == nil)
        #expect(await service.changes == 0)
        store.toggleSelectAll()
        #expect(store.allSelected && store.markReadTitle == "Mark all as read")
        store.endSelecting()
        #expect(!store.isSelecting && store.selection.isEmpty)
        store.show(.drafts)
        await store.settle()
        store.beginSelecting()
        #expect(!store.isSelecting)
    }

    @Test func untickingTheLastRowKeepsAnExplicitSelectionOpen() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)])
        let store = await opened(service)
        let a = try find("a", store), b = try find("b", store)
        store.beginSelecting()
        store.toggleSelection(a)
        store.toggleSelection(a)
        #expect(store.isSelecting && store.selection.isEmpty && store.markReadTitle == nil)
        await store.refresh()
        await store.settle()
        // The next tap should select B, not open it and mark it read.
        if store.isSelecting { store.toggleSelection(b) } else { store.open(b) }
        await store.settle()
        #expect(store.openThread == nil && store.selection == ["b"])
        #expect(await service.changes == 0)
        store.endSelecting()
        // Holding a row to select it still lets you leave by unticking it.
        store.toggleSelection(a)
        store.toggleSelection(a)
        #expect(!store.isSelecting)
    }

    /// The email you ticked can be archived or deleted on another device while you choose more.
    @Test func losingTheOnlyTickedEmailKeepsAnExplicitSelectionOpen() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)])
        let store = await opened(service)
        store.beginSelecting()
        store.toggleSelection(try find("a", store))
        await service.setThreads([thread("b", unread)])
        await store.refresh()
        await store.settle()
        try #require(store.threads.map(\.id) == ["b"])
        #expect(store.isSelecting && store.selection.isEmpty)
        // As a tap on the row does.
        let b = try find("b", store)
        if store.isSelecting { store.toggleSelection(b) } else { store.open(b) }
        await store.settle()
        #expect(store.openThread == nil && store.selection == ["b"])
        #expect(await service.changes == 0)
        // With nothing left to choose from, it ends.
        await service.setThreads([])
        await store.refresh()
        await store.settle()
        #expect(!store.isSelecting)
    }

    @Test func aNewSelectionDoesNotReuseAnEarlierSelectAll() async {
        let service = ControlledService([thread("old", unread)])
        let store = await opened(service)
        store.beginSelecting()
        store.toggleSelectAll()
        await service.setThreads([thread("new", unread)])
        await store.refresh()
        await store.settle()
        #expect(!store.isSelecting && store.threads.map(\.id) == ["new"])
        store.beginSelecting()
        #expect(store.selection.isEmpty && store.markReadTitle == nil)
        store.markSelectedRead()
        await store.settle()
        #expect(await service.unread(in: .primary) == ["new0"])
    }

    @Test func bulkReadChangesLeaveTheInboxClear() async throws {
        let service = ControlledService(["a", "b", "c"].map { thread($0, unread) })
        let store = await opened(service)
        store.toggleSelection(try find("a", store))
        store.toggleSelection(try find("b", store))
        store.markSelectedRead()
        #expect(!store.isSelecting && store.toast == nil)
        await store.settle()
        #expect(await service.unread(in: .primary) == ["c0"])
        store.setRead(false, store.threads)
        await store.settle()
        #expect(store.toast == nil && store.threads.allSatisfy(\.isUnread))
        store.markAllRead()
        await store.settle()
        #expect(store.toast == nil && !store.threads.contains(where: \.isUnread))
    }

    @Test func bulkReadDoesNotReplaceAnArchiveUndo() async throws {
        let store = await opened(ControlledService(["a", "b", "c"].map { thread($0, unread) }))
        store.archive([try find("a", store)])
        let archive = try #require(store.toast)
        store.setRead(true, store.threads)
        await store.settle()
        #expect(store.toast?.id == archive.id)
        store.toast?.undo?()
        await store.settle()
        #expect(store.threads.filter(\.isUnread).map(\.id) == ["a"])
    }

    @Test(arguments: [true, false])
    func offlineReadNeverBorrowsAnArchiveUndo(reconnectFirst: Bool) async throws {
        let service = ControlledService(["a", "b", "c"].map { thread($0, unread) })
        let store = await opened(service)
        store.archive([try find("a", store)])
        await store.settle()
        let archive = try #require(store.toast)
        await service.setOffline(true)
        store.setRead(true, store.threads)
        await store.settle()
        #expect(store.waitingChanges == 1 && !store.threads.contains(where: \.isUnread))
        let visible = try #require(store.toast)
        #expect(visible.id == archive.id && visible.began == archive.began)
        #expect(visible.text == "Email archived" && !visible.isObvious && visible.undo != nil)
        if !reconnectFirst {
            store.dismissToast(visible.id)
            let warning = try #require(store.toast)
            #expect(warning.text.contains("Gmail") && warning.undo == nil)
        }
        await service.setOffline(false)
        await store.refresh()
        await store.settle()
        if reconnectFirst {
            store.dismissToast(visible.id)
            visible.undo?()
            await store.settle()
            #expect(await service.labels(of: "a0") == unread)
        } else {
            #expect(await !service.labels(of: "a0").contains("INBOX"))
        }
        #expect(store.waitingChanges == 0 && store.toast == nil)
        #expect(await service.labels(of: "b0") == inbox)
        #expect(await service.labels(of: "c0") == inbox)
    }

    @Test(arguments: [true, false])
    func consecutiveReadFailuresKeepTheirOwnMessages(behindUndo: Bool) async throws {
        let service = ControlledService([thread("a", inbox), thread("b", unread), thread("c", unread), thread("d", inbox)])
        let store = await opened(service)
        if behindUndo {
            store.archive([try find("a", store)])
            await store.settle()
        }
        let first = behindUndo ? 2 : 1
        await service.failChange(first, with: .server(400))
        await service.failChange(first + 1, with: .server(404))
        store.setRead(true, [try find("b", store), try find("c", store)])
        store.setRead(false, [try find("d", store)])
        await store.settle()
        #expect(store.threads.filter(\.isUnread).map(\.id) == ["b", "c"])
        if behindUndo {
            let archive = try #require(store.toast)
            #expect(archive.text == "Email archived" && !archive.isObvious && archive.undo != nil)
            store.dismissToast(archive.id)
        }
        let read = try #require(store.toast)
        #expect(read.text.contains("as read") && read.text.contains("400") && read.undo == nil)
        store.dismissToast(read.id)
        let unreadFailure = try #require(store.toast)
        #expect(unreadFailure.text.contains("as unread") && unreadFailure.text.contains("404") && unreadFailure.undo == nil)
        store.dismissToast(unreadFailure.id)
        #expect(store.toast == nil)
    }

    @Test func markingADraftOnlySearchResultUnreadExplainsWhyItCannotChange() async throws {
        var draft = thread("draft")
        draft.drafts = ["draft0"]
        let service = ControlledService([draft])
        let store = await opened(service)
        store.search("draft")
        await store.settle()
        store.setRead(false, [try find("draft", store)])
        await store.settle()
        #expect(store.toast?.text == "Drafts can't be changed here yet" && store.toast?.undo == nil)
        #expect(await service.changes == 0)
    }

    @Test func markAllReadClearsTheViewAndUndoes() async {
        let store = await opened(SampleMailService())
        #expect(store.unread?.value == 3)
        let undo = store.markAllRead()
        await store.settle()
        #expect(store.unread?.value == 0 && !store.threads.contains(where: \.isUnread))
        #expect(undo != nil && store.toast == nil)
        undo?()
        await store.settle()
        #expect(store.unread?.value == 3)
    }

    @Test func archiveAndBinSelectionThenUndo() async {
        let store = await opened(SampleMailService()), before = store.threads
        for act in [MailStore.archive, MailStore.bin] {
            store.toggleSelection(before[0])
            store.toggleSelectAll()
            #expect(store.allSelected)
            act(store)(store.selectedThreads)
            #expect(store.threads.isEmpty && !store.isSelecting)
            await store.settle()
            await store.refresh()
            #expect(store.threads.isEmpty)
            store.toast?.undo?()
            await store.settle()
            #expect(store.threads == before)
        }
    }

    @Test func labelsAreNamedInOrder() async throws {
        let store = await opened(SampleMailService(), .updates)
        let ticket = try #require(store.threads.first { $0.sender == "Rail Tickets" }), parcel = try #require(store.threads.first { $0.sender == "Parcelway" })
        #expect(store.labelNames(on: ticket) == ["Home", "Travel"] && store.labelNames(on: parcel).isEmpty)
    }

    @Test func movingChangesCategory() async {
        let store = await opened(SampleMailService())
        store.move([store.threads[0]], to: .social)
        #expect(store.threads.count == 6)
        store.show(.social)
        await store.settle()
        #expect(store.threads.contains { $0.sender == "Maya Fernandes" })
    }

    @Test func sampleMailAppearsInSent() async throws {
        let store = await opened(SampleMailService())
        try await store.send(Draft(to: "a@example.com", subject: "Hello"))
        store.show(.sent)
        await store.settle()
        #expect(store.threads.map(\.subject) == ["Hello"])
    }

    // MARK: Slow and failing connections

    @Test func slowRefreshCannotBringBackArchivedMail() async throws {
        let service = ControlledService([thread("a", inbox), thread("b", inbox)])
        let store = await opened(service)
        await service.listing.close()
        async let refresh: Void = store.refresh()
        await service.listing.waitForArrival(2)
        store.archive([try find("a", store)])
        await eventually { await !service.labels(of: "a0").contains("INBOX") }
        await service.listing.open()
        await refresh
        await store.settle()
        #expect(ids(store) == ["b"])
    }

    @Test func oneFailureLeavesOtherChangesAlone() async throws {
        let service = ControlledService([thread("a", inbox), thread("b", inbox), thread("c", inbox)])
        let store = await opened(service)
        await service.failChange(1)
        await service.changing.close()
        store.archive([try find("a", store)])
        store.bin([try find("b", store)])
        #expect(ids(store) == ["c"])
        await service.changing.open()
        await store.settle()
        #expect(ids(store) == ["a", "c"])
        #expect(await service.labels(of: "b0").contains("TRASH"))
    }

    @Test func undoBeforeGmailAnswers() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service)
        await service.changing.close()
        store.archive([try find("a", store)])
        await service.changing.waitForArrival()
        store.toast?.undo?()
        #expect(ids(store) == ["a"])
        await service.changing.open()
        await store.settle()
        #expect(ids(store) == ["a"])
        #expect(await service.labels(of: "a0") == inbox)
    }

    @Test func undoAfterFailureDoesNothing() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service)
        await service.failChange(1)
        store.archive([try find("a", store)])
        let undo = store.toast?.undo
        await store.settle()
        undo?()
        await store.settle()
        #expect(await service.changes == 1)
        #expect(ids(store) == ["a"] && store.toast?.undo == nil)
    }

    @Test func newestRequestWinsOverAnUndo() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)])
        let store = await opened(service)
        await service.changing.close()
        let undo = try #require(store.setRead(true, store.threads))
        await service.changing.waitForArrival()
        #expect(store.toast == nil)
        undo()
        #expect(store.threads[0].isUnread)
        store.setRead(true, store.threads)
        await service.changing.open()
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox)
        #expect(await service.labels(of: "b0") == inbox)
        #expect(!store.threads[0].isUnread)
    }

    @Test func undoReversesWhatReallyHappenedAfterAFailure() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service, .inbox)
        await service.failChange(1)
        await service.changing.close()
        store.move([try find("a", store)], to: .social)
        store.move([try find("a", store)], to: .updates)
        let undo = store.toast?.undo
        await service.changing.open()
        await store.settle()
        #expect(await service.labels(of: "a0") == ["INBOX", "CATEGORY_UPDATES"])
        undo?()
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox)
    }

    @Test func lostAnswerIsSentAgain() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service)
        await service.loseAnswer(to: 1)
        store.archive([try find("a", store)])
        let undo = store.toast?.undo
        await store.settle()
        #expect(store.waitingChanges == 1 && store.threads.isEmpty)
        await store.refresh()
        await store.settle()
        #expect(store.waitingChanges == 0)
        #expect(await service.changes == 2)
        undo?()
        await store.settle()
        #expect(ids(store) == ["a"])
        #expect(await service.labels(of: "a0") == inbox)
    }

    @Test func undoWorksEvenIfTheAnswerWasLost() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service)
        await service.loseAnswer(to: 1)
        store.archive([try find("a", store)])
        await store.settle()
        #expect(await service.labels(of: "a0") == ["CATEGORY_PERSONAL"])
        store.toast?.undo?()
        await store.settle()
        #expect(ids(store) == ["a"] && store.waitingChanges == 0)
        #expect(await service.labels(of: "a0") == inbox)
    }

    @Test func undoStillWorksWhenAReloadAlreadyShowsTheLostChange() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)])
        let store = await opened(service)
        await service.loseAnswer(to: 1)
        let undo = store.setRead(true, store.threads)
        #expect(undo != nil && store.toast == nil)
        await store.settle()
        store.show(.inbox)
        await store.settle()
        await store.refresh()
        await store.settle()
        #expect(store.waitingChanges == 0)
        undo?()
        await store.settle()
        #expect(await service.labels(of: "a0") == unread)
        #expect(await service.labels(of: "b0") == unread)
    }

    @Test func olderFailureKeepsTheNewerUndo() async throws {
        let service = ControlledService([thread("a", inbox), thread("b", inbox)])
        let store = await opened(service)
        await service.failChange(1)
        await service.changing.close()
        store.archive([try find("a", store)])
        store.bin([try find("b", store)])
        await service.changing.open()
        await store.settle()
        let toast = try #require(store.toast)
        #expect(toast.text == "Email deleted" && toast.undo != nil)
        store.dismissToast(toast.id)
        #expect(store.toast?.text.hasPrefix("Nothing was changed") == true)
        toast.undo?()
        await store.settle()
        #expect(await service.labels(of: "b0") == inbox)
    }

    @Test func laterRequestStandsEvenIfTheEarlierOneFails() async throws {
        let service = ControlledService([thread("a", inbox), thread("b", inbox)])
        let store = await opened(service, .inbox)
        await service.failChange(1)
        await service.changing.close()
        store.move([try find("a", store)], to: .social)
        store.move(store.threads, to: .social)
        await service.changing.open()
        await store.settle()
        #expect(await service.labels(of: "a0") == ["INBOX", "CATEGORY_SOCIAL"])
        #expect(await service.labels(of: "b0") == ["INBOX", "CATEGORY_SOCIAL"])
    }

    @Test func changesMadeOfflineAreSentLaterInOrder() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)])
        let store = await opened(service)
        await service.setOffline(true)
        store.setRead(true, [try find("a", store)])
        store.archive([try find("a", store)])
        store.bin([try find("b", store)])
        await store.settle()
        #expect(store.waitingChanges == 3 && store.threads.isEmpty && store.toast?.undo != nil)
        await service.setOffline(false)
        await store.refresh()
        await store.settle()
        #expect(store.waitingChanges == 0 && store.threads.isEmpty)
        #expect(await service.labels(of: "a0") == ["CATEGORY_PERSONAL"])
        #expect(await service.labels(of: "b0") == ["CATEGORY_PERSONAL", "UNREAD", "TRASH"])
    }

    @Test func serverTroubleDoesNotBlockForEver() async throws {
        let service = ControlledService([thread("a", inbox), thread("b", inbox)])
        let store = await opened(service)
        for number in 1...4 { await service.failChange(number, with: .server(500)) }
        store.archive([try find("a", store)])
        store.archive([try find("b", store)])
        for _ in 0..<4 { await store.refresh(); await store.settle() }
        #expect(ids(store) == ["a"] && store.waitingChanges == 0)
    }

    // MARK: Primary

    /// With the Updates tab turned off in Gmail, its email is in Primary there, so it is here too.
    @Test func primaryFollowsTheTabsInGmail() async throws {
        let updates: Set<String> = ["INBOX", "CATEGORY_UPDATES", "UNREAD"]
        let service = ControlledService([thread("a", inbox), thread("u", updates), thread("v", updates), thread("s", ["INBOX", "CATEGORY_SOCIAL", "UNREAD"])])
        await service.setFolded(["CATEGORY_UPDATES"])
        let store = await opened(service)
        #expect(ids(store) == ["a", "u", "v"] && store.unread?.value == 2)
        // A change to one doesn't make it leave, and the count follows in both places.
        store.toggleStar(try find("u", store))
        store.setRead(true, [try find("v", store)])
        #expect(ids(store) == ["a", "u", "v"] && store.unread?.value == 1)
        await store.settle()
        store.show(.updates)
        await store.settle()
        #expect(ids(store) == ["u", "v"] && store.unread?.value == 1)
        store.archive([try find("u", store)])
        store.show(.primary)
        #expect(ids(store) == ["a", "v"])
        // Moved out of what Primary covers.
        store.move([try find("v", store)], to: .social)
        #expect(ids(store) == ["a"])
        await store.settle()
        store.toast?.undo?()
        await store.settle()
        #expect(ids(store) == ["a", "v"])
        // Turned back on.
        await service.setFolded([])
        await store.refresh()
        await store.settle()
        #expect(ids(store) == ["a"])
    }

    /// The list arrives before anyone knows which tabs are turned off. Reading one of its emails mustn't make it leave.
    @Test(arguments: [false, true]) func readingBeforeTheTabsAreKnownKeepsTheEmail(isConfirmedFirst: Bool) async throws {
        let service = ControlledService([thread("a", inbox), thread("u", ["INBOX", "CATEGORY_UPDATES", "UNREAD"])])
        await service.setFolded(["CATEGORY_UPDATES"])
        await service.sorting.close()
        let store = MailStore(service: service, retryDelay: .seconds(600))
        let starting = Task { await store.start() }
        await eventually { ids(store) == ["a", "u"] }
        if !isConfirmedFirst { await service.changing.close() }
        store.open(try find("u", store))
        await eventually { store.threads.last?.isUnread == false }
        if isConfirmedFirst { await eventually { await service.changes == 1 } }
        store.toggleStar(try find("u", store))
        #expect(ids(store) == ["a", "u"] && store.openThread?.id == "u")
        await service.sorting.open()
        await service.changing.open()
        await starting.value
        await store.settle()
        #expect(ids(store) == ["a", "u"] && store.openThread?.id == "u" && store.unread?.value == 0)
        // Now that they are known, leaving Primary is noticed at once.
        store.move([try find("u", store)], to: .social)
        #expect(ids(store) == ["a"])
        await store.settle()
    }

    /// Gmail's search takes a moment to notice that something was moved.
    /// Starred, or labelled, after it was moved in and before search has noticed the move.
    @Test func changingMailJustMovedInDoesNotHideIt() async throws {
        let service = ControlledService([thread("a", unread), thread("s", ["INBOX", "CATEGORY_SOCIAL", "UNREAD"])]), store = await opened(service, .social)
        await service.freezeSearch(true)
        store.move([try find("s", store)], to: .primary)
        await store.settle()
        store.show(.primary)
        await store.refresh()
        await store.settle()
        store.toggleStar(try find("s", store))
        await store.settle()
        await store.refresh()
        await store.settle()
        #expect(Set(ids(store)) == ["a", "s"])
        // Search finds one unread email. There are two.
        #expect(store.counts[.primary]?.value == 2)
        store.markAllRead()
        await store.settle()
        #expect(await service.labels(of: "s0").contains("UNREAD") == false)
        #expect(await service.labels(of: "a0").contains("UNREAD") == false)
    }

    /// Gmail knows best what is unread. This was moved in here, then marked unread on another device.
    @Test func mailMarkedUnreadElsewhereIsStillMarkedRead() async throws {
        let service = ControlledService([thread("s", ["INBOX", "CATEGORY_SOCIAL"])]), store = await opened(service, .social)
        store.move([try find("s", store)], to: .primary)
        await store.settle()
        store.show(.primary)
        await store.settle()
        await service.setThreads([thread("s", ["INBOX", "CATEGORY_PERSONAL", "UNREAD"])])
        store.markAllRead()
        await store.settle()
        #expect(await service.labels(of: "s0") == ["INBOX", "CATEGORY_PERSONAL"])
    }

    /// Moved in here, then out again on another device, or deleted for good.
    @Test(arguments: [["CATEGORY_PERSONAL", "UNREAD"], ["INBOX", "CATEGORY_SOCIAL", "UNREAD"], ["TRASH", "CATEGORY_PERSONAL", "UNREAD"], nil] as [Set<String>?])
    func mailMovedOutElsewhereIsNotCountedOrMarkedRead(now: Set<String>?) async throws {
        let service = ControlledService([thread("a", unread), thread("s", ["INBOX", "CATEGORY_SOCIAL", "UNREAD"])]), store = await opened(service, .social)
        store.move([try find("s", store)], to: .primary)
        await store.settle()
        store.show(.primary)
        await store.settle()
        #expect(store.counts[.primary]?.value == 2)
        await service.setThreads([thread("a", unread)] + (now.map { [thread("s", $0)] } ?? []))
        await store.refresh()
        await store.settle()
        #expect(ids(store) == ["a"] && store.counts[.primary]?.value == 1)
        store.markAllRead()
        await store.settle()
        #expect(await service.labels(of: "a0").contains("UNREAD") == false)
        #expect(await service.labels(of: "s0") == now ?? [])
    }

    /// Both opening and explicitly marking mail update the rows without covering the list.
    @Test func readingOneEmailOffersNoUndo() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread), thread("c", unread)]), store = await opened(service)
        store.open(try find("a", store))
        await store.settle()
        #expect(!store.hasJustClosed)
        store.closeThread()
        #expect(store.hasJustClosed && store.toast == nil)
        // It passes, and changing view with nothing open doesn't count as closing an email.
        try await Task.sleep(for: .seconds(0.85))
        #expect(!store.hasJustClosed)
        store.show(.social)
        store.show(.primary)
        await store.settle()
        #expect(!store.hasJustClosed)
        #expect(await !service.labels(of: "a0").contains("UNREAD"))
        store.setRead(true, [try find("b", store)])
        store.setRead(false, [try find("a", store)])
        await store.settle()
        #expect(store.toast == nil)
        #expect(await service.labels(of: "a0").contains("UNREAD"))
        #expect(await !service.labels(of: "b0").contains("UNREAD"))
        let undo = store.setRead(true, [try find("a", store), try find("c", store)])
        #expect(store.toast == nil && undo != nil && !store.threads.contains(where: \.isUnread))
        await store.settle()
    }

    @Test func undoCountsDownFromWhenItCameUp() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)]), store = await opened(service)
        store.archive([try find("a", store)])
        let toast = try #require(store.toast), began = toast.began
        #expect(toast.timeLeft(of: 10, at: began) == 10 && toast.timeLeft(of: 10, at: began + 3) == 7 && toast.timeLeft(of: 10, at: began + 60) == 0 && toast.timeLeft(of: 10, at: began - 60) == 10)
        // Opening an email draws it again, but it is the same one, with the same time left.
        store.open(try find("b", store))
        await store.settle()
        #expect(store.toast?.id == toast.id && store.toast?.began == began)
    }

    /// Someone's emails finished moving while the Undo for something else was up. Its own time starts when it can be seen.
    @Test func anUndoThatWaitedGetsItsWholeTime() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)]), store = await opened(service)
        await service.finding.close()
        store.moveAll(from: MailContact(name: "A", address: "a@example.com"), to: .social)
        await service.finding.waitForArrival()
        store.archive([try find("a", store)])
        await service.finding.open()
        await store.settle()
        let first = try #require(store.toast)
        #expect(first.text == "Email archived")
        try await Task.sleep(for: .milliseconds(60))
        let seen = Date.now
        store.dismissToast(first.id)
        #expect(store.toast?.undo != nil && store.toast.map { $0.began >= seen } == true)
    }

    /// Moved out, but search still counts it.
    @Test func mailJustMovedOutIsNotCounted() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)]), store = await opened(service)
        await service.freezeSearch(true)
        store.move([try find("a", store)], to: .social)
        await store.settle()
        await store.refresh()
        await store.settle()
        #expect(store.counts[.primary]?.value == 1)
    }

    /// None of a sender's mail was loaded, so only finding it says that it is unread.
    @Test func markingAllReadIncludesASendersMailJustMovedIn() async throws {
        let service = ControlledService([thread("a", ["INBOX", "CATEGORY_SOCIAL", "UNREAD"])]), store = await opened(service)
        await service.freezeSearch(true)
        store.moveAll(from: MailContact(name: "A", address: "a@example.com"), to: .primary)
        await store.settle()
        store.markAllRead()
        await store.settle()
        #expect(await service.labels(of: "a0") == ["INBOX", "CATEGORY_PERSONAL"])
    }

    @Test func aSlowSearchDoesNotBringMailBackOrHideIt() async throws {
        let social: Set<String> = ["INBOX", "CATEGORY_SOCIAL", "UNREAD"]
        let service = ControlledService([thread("a", unread), thread("b", unread), thread("s", social)]), store = await opened(service)
        await service.freezeSearch(true)
        store.move([try find("a", store)], to: .social)
        await store.settle()
        await store.refresh()
        await store.settle()
        #expect(ids(store) == ["b"])
        // Marking everything here read leaves the one that has gone.
        store.markAllRead()
        await store.settle()
        #expect(await service.unread(in: .social) == ["a0", "s0"])
        // Moved in, and not found there yet.
        store.show(.social)
        await store.settle()
        store.move([try find("s", store)], to: .primary)
        await store.settle()
        store.show(.primary)
        await store.refresh()
        await store.settle()
        #expect(Set(ids(store)) == ["b", "s"])
        await service.freezeSearch(false)
        await store.refresh()
        await store.settle()
        #expect(Set(ids(store)) == ["b", "s"])
    }

    // MARK: Mark all read

    @Test func markAllReadKeepsToTheViewItWasPressedIn() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread), thread("s", ["INBOX", "CATEGORY_SOCIAL", "UNREAD"])])
        let store = await opened(service)
        await service.changing.close()
        store.archive([try find("a", store)])
        store.markAllRead()
        store.show(.inbox)
        await service.changing.open()
        await store.settle()
        #expect(await service.labels(of: "b0").contains("UNREAD") == false)
        #expect(await service.labels(of: "s0").contains("UNREAD"))
    }

    @Test func markAllReadLeavesMailThatArrivesLater() async {
        let service = ControlledService([thread("a", unread)])
        let store = await opened(service)
        await service.setOffline(true)
        store.markAllRead()
        await store.settle()
        #expect(store.waitingChanges == 1)
        await service.setThreads([thread("a", unread, at: .now.addingTimeInterval(-60)), thread("new", unread, at: .now.addingTimeInterval(60))])
        await service.setOffline(false)
        await store.refresh()
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox)
        #expect(await service.labels(of: "new0") == unread)
    }

    @Test func halfFinishedMarkAllReadCanBeUndone() async {
        let service = ControlledService((0..<1500).map { thread("t\($0)-", unread) })
        let store = await opened(service)
        await service.failChange(2)
        store.markAllRead()
        await store.settle()
        #expect(await service.unread(in: .primary).count == 500)
        #expect(store.toast?.text.hasPrefix("Only 1000 messages") == true)
        await service.listing.close()
        async let failing: Void = store.refresh()
        await service.listing.open()
        await failing
        store.toast?.undo?()
        await store.settle()
        #expect(await service.unread(in: .primary).count == 1500)
    }

    // MARK: Conversations with several messages

    @Test func binWorksWhenPartIsAlreadyBinned() async throws {
        let service = ControlledService([thread("a", ["TRASH", "CATEGORY_PERSONAL"], inbox)])
        let store = await opened(service)
        store.bin([try find("a", store)])
        await store.settle()
        #expect(store.threads.isEmpty)
        store.toast?.undo?()
        await store.settle()
        #expect(await service.labels(of: "a0") == ["TRASH", "CATEGORY_PERSONAL"])
        #expect(await service.labels(of: "a1") == inbox)
    }

    @Test(arguments: [(Mailbox.spam, "SPAM"), (.bin, "TRASH")])
    func movingRescuesMail(from mailbox: Mailbox, label: String) async throws {
        let service = ControlledService([thread("a", [label, "CATEGORY_PROMOTIONS"])])
        let store = await opened(service, mailbox)
        store.move([try find("a", store)], to: .primary)
        await store.settle()
        #expect(store.threads.isEmpty)
        #expect(await service.labels(of: "a0") == inbox)
    }

    @Test(arguments: [(Mailbox.bin, "TRASH", "Email restored"), (.spam, "SPAM", "Email marked as not spam")])
    func puttingMailBack(from box: Mailbox, label: String, says text: String) async throws {
        let service = ControlledService([thread("a", [label, "CATEGORY_PERSONAL"], [label, "SENT"])])
        let store = await opened(service, box)
        store.restore([try find("a", store)], from: box)
        #expect(store.threads.isEmpty && store.toast?.text == text)
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox)
        #expect(await service.labels(of: "a1") == ["SENT"])
        store.toast?.undo?()
        await store.settle()
        #expect(await service.labels(of: "a0") == [label, "CATEGORY_PERSONAL"])
        #expect(await service.labels(of: "a1") == [label, "SENT"])
        #expect(ids(store) == ["a"])
    }

    // Each of these is checked while Gmail has yet to answer, so nothing depends on a refresh.

    @Test func undoShowsTheEmailAtOnceEvenAfterTheListRefreshed() async throws {
        let now = Date.now
        let service = ControlledService([thread("a", inbox, at: now), thread("b", inbox, at: now - 10), thread("c", inbox, at: now - 20)])
        let store = await opened(service)
        store.bin([try find("b", store)])
        await store.settle()
        await store.refresh()
        #expect(ids(store) == ["a", "c"])
        await service.listing.close()
        await service.changing.close()
        store.toast?.undo?()
        #expect(ids(store) == ["a", "b", "c"])
        await service.changing.open()
        await service.listing.open()
        await store.settle()
        #expect(ids(store) == ["a", "b", "c"])
    }

    @Test func aRestoredEmailIsInTheInboxAtOnce() async throws {
        let now = Date.now
        let service = ControlledService([thread("a", inbox, at: now), thread("b", inbox.subtracting(["INBOX"]).union(["TRASH"]), at: now - 10), thread("c", inbox, at: now - 20)])
        let store = await opened(service)
        #expect(ids(store) == ["a", "c"])
        store.show(.bin)
        await store.settle()
        await service.changing.close()
        store.restore([try find("b", store)], from: .bin)
        #expect(store.threads.isEmpty)
        let asked = await service.listing.arrivals
        store.show(.primary)
        #expect(ids(store) == ["a", "b", "c"])
        // Gmail's list, asked for before the change got there, doesn't have it yet.
        await service.listing.waitForArrival(asked + 1)
        await eventually { !store.isLoading }
        #expect(ids(store) == ["a", "b", "c"])
        await service.changing.open()
        await store.settle()
        #expect(ids(store) == ["a", "b", "c"])
    }

    @Test func aDeletedEmailIsInTheBinBeforeGmailAnswers() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service)
        await service.changing.close()
        store.bin([try find("a", store)])
        store.show(.bin)
        await eventually { !store.isLoading }
        #expect(ids(store) == ["a"])
        await service.changing.open()
        await store.settle()
        #expect(ids(store) == ["a"])
    }

    @Test func aRefusedRestoreDoesNotStayInTheInbox() async throws {
        let service = ControlledService([thread("a", inbox), thread("b", ["TRASH", "CATEGORY_PERSONAL"])])
        await service.failChange(1)
        let store = await opened(service)
        store.show(.bin)
        await store.settle()
        await service.changing.close()
        store.restore([try find("b", store)], from: .bin)
        store.show(.primary)
        #expect(Set(ids(store)) == ["a", "b"])
        await service.changing.open()
        await store.settle()
        #expect(ids(store) == ["a"])
    }

    @Test func aRestoredEmailOlderThanThePageWaitsForItsOwnPage() async throws {
        let now = Date.now
        let service = ControlledService([thread("a", inbox, at: now), thread("b", inbox, at: now - 10), thread("c", inbox, at: now - 20), thread("z", ["TRASH", "CATEGORY_PERSONAL"], at: now - 90)])
        await service.page(size: 2, error: nil)
        let store = await opened(service)
        store.show(.bin)
        await store.settle()
        store.restore([try find("z", store)], from: .bin)
        store.show(.primary)
        await store.settle()
        #expect(ids(store) == ["a", "b"])
        await store.loadMore()
        #expect(ids(store) == ["a", "b", "c", "z"])
    }

    private var binned: Set<String> { ["TRASH", "CATEGORY_PERSONAL"] }

    @Test func restoringNeverStopsHalfway() async throws {
        let service = ControlledService([thread("a", binned, binned)])
        await service.failChange(2)
        let store = await opened(service, .bin)
        store.restore([try find("a", store)], from: .bin)
        await store.settle()
        #expect(await service.changes == 1)
        #expect(await service.labels(of: "a0") == inbox)
        #expect(await service.labels(of: "a1") == inbox)
    }

    @Test func aRestoredEmailArchivedElsewhereDoesNotComeBack() async throws {
        let now = Date.now
        let service = ControlledService([thread("b", binned, at: now), thread("a", inbox, at: now - 10)])
        let store = await opened(service)
        store.show(.bin)
        await store.settle()
        store.restore([try find("b", store)], from: .bin)
        await store.settle()
        store.show(.primary)
        await store.settle()
        #expect(ids(store) == ["b", "a"])
        await service.setThreads([thread("b", ["CATEGORY_PERSONAL"], at: now), thread("a", inbox, at: now - 10)])
        await store.refresh()
        #expect(ids(store) == ["a"])
        await service.failListing(.offline)
        for box in [Mailbox.bin, .inbox, .primary] {
            store.show(box)
            #expect(!ids(store).contains("b"))
            await store.settle()
            #expect(!ids(store).contains("b"))
        }
    }

    @Test func aRestoredEmailKeepsItsPlaceWhilePagesLoad() async throws {
        let now = Date.now
        func mail(_ b: Set<String>, c: Set<String>) -> [MailThread] {
            [thread("a", inbox, at: now), thread("b", b, at: now - 10), thread("c", c, at: now - 20), thread("d", inbox, at: now - 30), thread("e", inbox, at: now - 40)]
        }
        let service = ControlledService(mail(binned, c: ["CATEGORY_PERSONAL"]))
        await service.page(size: 2, error: nil)
        let store = await opened(service)
        #expect(ids(store) == ["a", "d"])
        store.show(.bin)
        await store.settle()
        // Someone puts c back from another device, and the restore of b is still on its way when the list is asked for.
        await service.setThreads(mail(binned, c: inbox))
        await service.changing.close()
        store.restore([try find("b", store)], from: .bin)
        await service.changing.waitForArrival()
        let asked = await service.listing.arrivals
        await service.listing.close()
        store.show(.primary)
        #expect(ids(store) == ["a", "b", "d"])
        await service.listing.waitForArrival(asked + 1)
        await service.changing.open()
        await eventually { await service.labels(of: "b0").contains("INBOX") }
        await service.listing.open()
        await store.settle()
        #expect(ids(store).prefix(3) == ["a", "b", "c"])
        while store.nextPage != nil {
            await store.loadMore()
            #expect(ids(store).prefix(3) == ["a", "b", "c"])
        }
        #expect(ids(store) == ["a", "b", "c", "d", "e"])
    }

    @Test func undoReversesAChangeWhoseAnswerWasLostEvenIfTheNextTryIsRefused() async throws {
        let service = ControlledService([thread("a", inbox)])
        await service.loseAnswer(to: 1)
        await service.failChange(2)
        let store = await opened(service)
        store.bin([try find("a", store)])
        await store.settle()
        #expect(await service.labels(of: "a0").contains("TRASH"))
        await service.changing.close()
        let undo = store.toast?.undo
        store.checkForMail()
        await service.changing.waitForArrival(2)
        undo?()
        await service.changing.open()
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox)
        #expect(ids(store) == ["a"])
    }

    @Test func movedMailShowsOfflineInAnEmptyOrUnseenList() async throws {
        let service = ControlledService([thread("a", binned)])
        let store = await opened(service)
        #expect(store.threads.isEmpty)
        store.show(.bin)
        await store.settle()
        await service.failListing(.offline)
        await service.setOffline(true)
        store.restore([try find("a", store)], from: .bin)
        store.show(.primary)
        #expect(ids(store) == ["a"])
        await store.settle()
        #expect(ids(store) == ["a"])
        // Never opened before.
        store.show(.inbox)
        #expect(ids(store) == ["a"])
        await store.settle()
        #expect(ids(store) == ["a"])
    }

    @Test func restoringANewerEmailUpdatesAConversationAlreadyListed() async throws {
        let now = Date.now
        let service = ControlledService([thread("x", inbox, at: now - 10), thread("a", inbox, at: now - 20)])
        let store = await opened(service)
        #expect(ids(store) == ["x", "a"])
        await service.setThreads([thread("a", inbox, binned.union(["UNREAD"]), at: now), thread("x", inbox, at: now - 10)])
        store.show(.bin)
        await store.settle()
        await service.failListing(.offline)
        store.restore([try find("a", store)], from: .bin)
        store.show(.primary)
        #expect(ids(store) == ["a", "x"])
        #expect(store.threads.first?.isUnread == true && store.threads.first?.messages.count == 2)
        await store.settle()
        #expect(ids(store) == ["a", "x"])
    }

    @Test func undoWorksForMoreThanTheUsualNumberAtOnce() async throws {
        let names = (0..<300).map { "t\($0)" }, now = Date.now
        let service = ControlledService(names.enumerated().map { thread($1, inbox, at: now - Double($0)) })
        await service.page(size: 400, error: nil)
        let store = await opened(service)
        store.bin(store.threads)
        await store.settle()
        let undo = store.toast?.undo
        await store.refresh()
        #expect(store.threads.isEmpty)
        await service.changing.close()
        undo?()
        #expect(ids(store) == names)
        await service.changing.open()
        await store.settle()
        #expect(ids(store) == names)
    }

    /// Whole inbox having lost it means Primary has too. Primary having lost it says nothing about All mail.
    @Test(arguments: [(Mailbox.inbox, Mailbox.primary, false), (.primary, .allMail, true)])
    func mailArchivedElsewhereLeavesOnlyTheListsItMustHaveLeft(refreshed: Mailbox, other: Mailbox, stays: Bool) async throws {
        let now = Date.now
        let service = ControlledService([thread("b", binned, at: now), thread("a", inbox, at: now - 10)])
        let store = await opened(service, .bin)
        store.restore([try find("b", store)], from: .bin)
        await store.settle()
        for box in [other, refreshed] {
            store.show(box)
            await store.settle()
            #expect(ids(store) == ["b", "a"])
        }
        await service.setThreads([thread("b", ["CATEGORY_PERSONAL"], at: now), thread("a", inbox, at: now - 10)])
        await store.refresh()
        #expect(ids(store) == ["a"])
        await service.failListing(.offline)
        store.show(other)
        await store.settle()
        #expect(ids(store) == (stays ? ["b", "a"] : ["a"]))
    }

    @Test func anOlderListCannotHideAnEmailThatWasDeletedWithItsConversation() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service)
        await service.listing.close()
        store.checkForMail()
        await service.listing.waitForArrival(2)
        // A reply arrives, and is found by opening the conversation before the list hears of it.
        await service.setThreads([thread("a", inbox, inbox)])
        store.open(try find("a", store))
        await eventually { store.openThread?.messages.count == 2 }
        store.bin([try #require(store.openThread)])
        await eventually { await service.labels(of: "a1").contains("TRASH") }
        await service.listing.open()
        await store.settle()
        await service.failListing(.offline)
        store.show(.bin)
        #expect(store.threads.first?.messages.count == 2)
        store.restore([try find("a", store)], from: .bin)
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox)
        #expect(await service.labels(of: "a1") == inbox)
    }

    @Test(arguments: [(Mailbox.bin, "alice@example.com"), (.primary, "bob@example.com")])
    func replyAnswersTheEmailInTheListYouOpened(from box: Mailbox, to address: String) async throws {
        let service = ControlledService([thread("a", binned, inbox)])
        await service.setMessages([
            MailMessage(id: "a0", from: MailContact(name: "Alice", address: "alice@example.com"), date: .now - 60, labels: binned),
            MailMessage(id: "a1", from: MailContact(name: "Bob", address: "bob@example.com"), date: .now, labels: inbox),
        ], in: "a")
        let store = await opened(service, box)
        store.open(try find("a", store))
        #expect(store.replyTarget == nil)
        await store.settle()
        store.reply(to: try #require(store.replyTarget), all: false)
        #expect(store.draft?.to == address)
    }

    @Test func tappingADraftCarriesOnWritingTheNewestOne() async throws {
        let service = ControlledService([thread("a", inbox, ["DRAFT"], ["DRAFT"])])
        let store = await opened(service, .drafts)
        store.open(try find("a", store))
        #expect(store.openingDraft == "a")
        await eventually { store.draft != nil }
        #expect(store.draft?.savedID == "saved-a2" && store.openingDraft == nil)
        // It is for writing, not reading, so there is nothing to reply to or mark.
        #expect(store.reading == nil && store.replyTarget == nil)
        await store.settle()
        #expect(await service.changes == 0)
    }

    @Test func aDraftThatHasGoneSaysSo() async throws {
        let service = ControlledService([thread("d", ["DRAFT"])])
        let store = await opened(service, .drafts), draft = try find("d", store)
        await service.setThreads([])
        store.open(draft)
        await eventually { store.toast != nil }
        await store.settle()
        #expect(store.draft == nil && store.threads.isEmpty && store.toast?.text == "This draft has changed or gone")
    }

    @Test func aDraftThatCannotBeSavedSaysWhy() async throws {
        let service = ControlledService([])
        let store = await opened(service)
        await service.failDrafts(.offline)
        await #expect(throws: MailError.offline) { try await store.save(Draft(body: "x")) }
        #expect(store.toast?.text != "Draft saved")
        await service.failDrafts(nil)
        try await store.save(Draft(body: "x"))
        #expect(store.toast?.text == "Draft saved")
        #expect(await service.saved.map(\.body) == ["x"])
    }

    @Test func deletingADraftRemovesOnlyThatOne() async throws {
        let service = ControlledService([thread("d", ["DRAFT"]), thread("e", ["DRAFT"])])
        let store = await opened(service, .drafts)
        store.deleteDraft(try find("d", store))
        await eventually { store.toast?.text == "Draft deleted" }
        await eventually { ids(store) == ["e"] }
        #expect(await service.deleted == ["d0"])
        store.toggleSelection(try find("e", store))
        #expect(!store.isSelecting)
        await store.settle()
    }

    /// The question was about the draft on screen then, not whatever has replaced it since.
    @Test func deletingADraftSparesANewerVersion() async throws {
        let service = ControlledService([thread("d", ["DRAFT"])])
        let store = await opened(service, .drafts), asked = try find("d", store)
        var newer = asked
        newer.messages = [MessageRef(id: "new", labels: ["DRAFT"])]
        newer.drafts = ["new"]
        await service.setThreads([newer])
        await store.refresh()
        await store.settle()
        store.deleteDraft(asked)
        await eventually { store.toast?.text == "This draft has changed or gone" }
        await store.settle()
        let deleted = await service.deleted, left = await service.threads
        #expect(deleted.isEmpty && left == [newer])
    }

    @Test func markingReadComesFromSelecting() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread), thread("c", inbox), thread("d", unread)])
        let store = await opened(service)
        #expect(store.markReadTitle == nil)
        store.toggleSelection(try find("c", store))
        #expect(store.markReadTitle == nil)
        store.toggleSelection(try find("a", store))
        #expect(store.markReadTitle == "Mark all as read")
        store.toggleSelection(try find("c", store))
        #expect(store.markReadTitle == "Mark as read")
        store.markSelectedRead()
        #expect(!store.isSelecting)
        await store.settle()
        #expect(await service.unread(in: .primary) == ["b0", "d0"])
        store.toggleSelection(try find("b", store))
        store.toggleSelectAll()
        #expect(store.markReadTitle == "Mark all as read")
        store.markSelectedRead()
        await store.settle()
        #expect(await service.unread(in: .primary).isEmpty)
    }

    /// Only "Select all" reaches mail that hasn't loaded, never ones chosen by hand, even if that is every one on screen.
    @Test(arguments: [(["a"], true, [String]()), (["a", "b"], false, ["c0", "d0"]), (["a", "b", "x"], false, ["c0", "d0"])])
    func selectAllCoversMailFurtherDown(chosen: [String], all: Bool, left: [String]) async throws {
        let service = ControlledService(["a", "b", "x", "c", "d"].map { thread($0, $0 == "x" ? inbox : unread) })
        await service.page(size: 3, error: nil)
        let store = await opened(service)
        #expect(ids(store) == ["a", "b", "x"] && store.nextPage != nil)
        for id in chosen { store.toggleSelection(try find(id, store)) }
        if all { store.toggleSelectAll() }
        store.markSelectedRead()
        await store.settle()
        #expect(await service.unread(in: .primary) == left)
    }

    /// More of the list can load, or new mail arrive, between "Select all" and the next tap.
    @Test func selectAllMeansTheListAsItWasThen() async throws {
        let old = ["a", "b", "x", "c", "d", "e", "f"].map { thread($0, $0 == "x" ? inbox : unread, at: .now.addingTimeInterval(-60)) }, service = ControlledService(old)
        await service.page(size: 3, error: nil)
        let store = await opened(service)
        store.toggleSelection(try find("a", store))
        store.toggleSelectAll()
        await store.loadMore()
        await service.setThreads([thread("new", unread, at: .now.addingTimeInterval(60))] + old)
        await store.refresh()
        await store.settle()
        #expect(store.threads.count > store.selection.count && store.selection == ["a", "b", "x"])
        #expect(store.markReadTitle == "Mark all as read")
        store.markSelectedRead()
        await store.settle()
        #expect(await service.unread(in: .primary) == ["new0"])
    }

    /// The same when every email had loaded, where only a reply in a chosen conversation can be new.
    @Test func selectAllLeavesAReplyThatCameLater() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)]), store = await opened(service)
        store.toggleSelection(try find("a", store))
        store.toggleSelectAll()
        await service.setThreads([thread("a", unread, unread), thread("b", unread)])
        await store.refresh()
        #expect(store.allSelected)
        store.markSelectedRead()
        await store.settle()
        #expect(await service.unread(in: .primary) == ["a1"])
    }

    /// Undo stands alone when you saw what it is for, and never when something went wrong.
    @Test func undoHasWordsOnlyWhenTheyAreNeeded() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)]), store = await opened(service)
        store.archive([try find("a", store)])
        #expect(store.toast?.isObvious == true && store.toast?.undo != nil)
        await store.settle()
        await service.setOffline(true)
        store.archive([try find("b", store)])
        await store.settle()
        #expect(store.toast?.isObvious == false && store.toast?.text.hasPrefix("Can't reach Gmail") == true)
        await service.setOffline(false)
        await store.refresh()
        await store.settle()
        store.dismissToast(try #require(store.toast).id)
        store.moveAll(from: MailContact(name: "A", address: "a@example.com"), to: .social)
        #expect(store.toast?.isObvious == false)
        await store.settle()
    }

    /// Finding every unread email can take a while. Until then it mustn't look as if nothing happened.
    @Test func markingAllReadShowsAtOnce() async throws {
        let service = ControlledService(["a", "b", "c"].map { thread($0, unread) })
        await service.page(size: 2, error: nil)
        let store = await opened(service)
        await service.setOffline(true)
        store.toggleSelection(try find("a", store))
        store.toggleSelectAll()
        store.markSelectedRead()
        #expect(store.threads.filter(\.isUnread).isEmpty)
        await store.settle()
        #expect(store.waitingChanges == 1 && !store.threads.contains(where: \.isUnread))
        let failure = try #require(store.toast)
        #expect(failure.text.contains("Gmail"))
        store.dismissToast(failure.id)
        await service.setOffline(false)
        await store.refresh()
        await store.settle()
        #expect(await service.unread(in: .primary).isEmpty)
        #expect(store.toast == nil && store.unread?.value == 0)
    }

    /// Gmail's search can miss an email that has only just come, though it is there to see.
    @Test func markingAllReadIncludesEmailsThatSearchMissed() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread, at: .now.addingTimeInterval(60))]), store = await opened(service)
        let undo = store.markAllRead()
        await store.settle()
        #expect(await service.unread(in: .primary).isEmpty)
        #expect(undo != nil && store.toast == nil)
        undo?()
        await store.settle()
        #expect(await service.unread(in: .primary) == ["a0", "b0"])
    }

    /// Read, or put in Bin, somewhere else since the list was loaded. Neither is this change's to make, or to undo.
    @Test func markingAllReadLeavesWhatChangedElsewhere() async throws {
        let service = ControlledService(["a", "b", "c"].map { thread($0, unread) }), store = await opened(service)
        await service.setThreads([thread("a", inbox), thread("b", ["TRASH", "UNREAD"]), thread("c", unread)])
        let undo = store.markAllRead()
        await store.settle()
        #expect(await service.labels(of: "c0") == inbox)
        #expect(await service.labels(of: "b0") == ["TRASH", "UNREAD"])
        #expect(undo != nil && store.toast == nil)
        undo?()
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox)
        #expect(await service.labels(of: "c0") == unread)
    }

    /// Moved into Primary here, and then to Bin somewhere else, before Gmail's search had noticed either.
    @Test func markingAllReadChecksWhatWasJustMovedIn() async throws {
        let service = ControlledService([thread("s", ["INBOX", "CATEGORY_SOCIAL", "UNREAD"]), thread("a", unread)]), store = await opened(service, .social)
        store.move([try find("s", store)], to: .primary)
        await store.settle()
        store.show(.primary)
        await store.settle()
        await service.setThreads([thread("s", ["TRASH", "UNREAD"]), thread("a", unread)])
        store.markAllRead()
        await store.settle()
        #expect(await service.labels(of: "s0") == ["TRASH", "UNREAD"])
        #expect(await service.labels(of: "a0") == inbox)
        // The list has caught up as well.
        #expect(ids(store) == ["a"])
    }

    /// Many at once, before Gmail's search has noticed any of them.
    @Test func markingAllReadIncludesManyJustMovedIn() async throws {
        let service = ControlledService((0..<120).map { thread("s\($0)-", ["INBOX", "CATEGORY_SOCIAL", "UNREAD"]) })
        await service.page(size: 200, error: nil)
        let store = await opened(service, .social)
        #expect(store.threads.count == 120)
        await service.freezeSearch(true)
        store.move(store.threads, to: .primary)
        await store.settle()
        store.show(.primary)
        await store.settle()
        store.markAllRead()
        await store.settle()
        #expect(await service.unread(in: .allMail).isEmpty)
    }

    @Test func oneThatCannotBeLookedUpDoesNotStopTheRest() async throws {
        let late = Date.now.addingTimeInterval(60), service = ControlledService([thread("a", unread, at: late), thread("b", unread, at: late), thread("c", unread)]), store = await opened(service)
        await service.breakLookingUp("a")
        store.markAllRead()
        await store.settle()
        #expect(await service.unread(in: .primary) == ["a0"])
        #expect(store.threads.filter(\.isUnread).map(\.id) == ["a"])
    }

    /// Dealt with on another device. They are left alone, and the list shows it.
    @Test func markingAllReadCatchesUpWithManyReadElsewhere() async throws {
        let all = (0..<40).map { "t\($0)-" }, service = ControlledService(all.map { thread($0, unread) }), store = await opened(service)
        await service.setThreads(all.map { thread($0, inbox) } + [thread("z", unread)])
        let undo = store.markAllRead()
        await store.settle()
        #expect(await service.unread(in: .primary).isEmpty)
        #expect(store.threads.filter(\.isUnread).isEmpty)
        #expect(undo != nil && store.toast == nil)
        undo?()
        await store.settle()
        #expect(await service.unread(in: .primary) == ["z0"])
    }

    @Test func undoGetsItsWordsBackInAnotherView() async throws {
        let service = ControlledService([thread("a", unread)]), store = await opened(service)
        store.archive([try find("a", store)])
        #expect(store.toast?.isObvious == true)
        store.show(.social)
        #expect(store.toast?.isObvious == false)
        await store.settle()
    }

    /// Delayed success should not cover another view either.
    @Test func markingAllReadStaysQuietInAnotherView() async throws {
        let service = ControlledService([thread("a", unread)]), store = await opened(service)
        await service.changing.close()
        store.markAllRead()
        store.show(.social)
        await service.changing.open()
        await store.settle()
        #expect(store.toast == nil && store.mailbox == .social)
        #expect(await service.labels(of: "a0") == inbox)
    }

    /// A change can have to wait for a while, and new mail shouldn't have to wait with it.
    @Test func newMailShowsWhileAChangeWaits() async throws {
        let service = ControlledService([thread("a", unread)]), store = await opened(service)
        for number in 1...3 { await service.failChange(number, with: .busy) }
        store.setRead(true, store.threads)
        await store.settle()
        #expect(store.waitingChanges == 1)
        await service.setThreads([thread("new", unread), thread("a", unread)])
        store.checkForMail()
        await store.settle()
        #expect(store.threads.map(\.id) == ["new", "a"] && store.threads.filter(\.isUnread).map(\.id) == ["new"])
    }

    /// Gmail's limit passes by itself, however long it takes, so nothing is given up on because of it.
    @Test func beingLimitedNeverLosesAChange() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)]), store = await opened(service)
        for number in 1...8 { await service.failChange(number, with: .busy) }
        store.setRead(true, store.threads)
        for _ in 0..<8 {
            await store.settle()
            #expect(store.waitingChanges == 1 && !store.threads.contains(where: \.isUnread))
            await store.refresh()
        }
        await store.settle()
        #expect(store.waitingChanges == 0)
        #expect(await service.unread(in: .primary).isEmpty)
    }

    @Test func aSecondViewCanBeMarkedReadBeforeTheFirstFinishes() async throws {
        let social: Set<String> = ["INBOX", "CATEGORY_SOCIAL", "UNREAD"]
        let service = ControlledService([thread("a", unread), thread("b", unread), thread("s", social), thread("t", social)])
        await service.page(size: 1, error: nil)
        let store = await opened(service)
        await service.changing.close()
        for (box, id) in [(Mailbox.primary, "a"), (.social, "s")] {
            store.show(box)
            await eventually { store.threads.contains { $0.id == id } }
            store.toggleSelection(try find(id, store))
            store.toggleSelectAll()
            store.toggleSelectAll()
            store.markSelectedRead()
        }
        await service.changing.open()
        await store.settle()
        #expect(await service.unread(in: .allMail).isEmpty)
    }

    @Test func markUnreadTouchesOnlyTheNewestReceivedMessage() async throws {
        let service = ControlledService([thread("a", inbox, inbox, ["SENT"])])
        let store = await opened(service)
        store.setRead(false, [try find("a", store)])
        await store.settle()
        #expect(await service.unread(in: .allMail) == ["a1"])
        #expect(await service.labels(of: "a2") == ["SENT"])
    }

    @Test func unreadTotalsCountMessages() async throws {
        let service = ControlledService([thread("a", unread, unread, unread), thread("b", unread)])
        let store = await opened(service)
        #expect(store.unread?.value == 4)
        await service.changing.close()
        store.archive([try find("a", store)])
        #expect(store.unread?.value == 1)
        await service.changing.open()
        await store.settle()
        #expect(store.unread?.value == 1)
    }

    @Test func draftsAndTheEmailsAroundThemAreLeftAlone() async throws {
        let service = ControlledService([thread("a", unread)])
        await service.setMessages([MailMessage(id: "a0", from: .unknown, date: .now), MailMessage(id: "d", from: .unknown, date: .now, isDraft: true)], in: "a")
        let store = await opened(service)
        // Gmail lists the conversation under Drafts because of a draft that isn't among its messages here.
        await service.setThreads([thread("a", unread.union(["DRAFT"]))])
        store.show(.drafts)
        await store.settle()
        let row = try find("a", store)
        store.bin([row])
        store.open(row)
        await eventually { store.draft != nil }
        await store.settle()
        // The draft opens for writing. The emails around it aren't opened, marked read or put in the bin.
        #expect(store.draft?.savedID == "saved-a0" && store.reading == nil)
        #expect(await service.labels(of: "a0") == unread.union(["DRAFT"]))
        #expect(await service.changes == 0)
    }

    @Test func starsInBinAreLeftAlone() async throws {
        let service = ControlledService([thread("a", inbox.union(["STARRED"]), ["TRASH", "STARRED"])])
        let store = await opened(service)
        store.toggleStar(try find("a", store))
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox)
        #expect(await service.labels(of: "a1") == ["TRASH", "STARRED"])
    }

    @Test func searchingDoesNotWidenActionsOnAnOpenEmail() async throws {
        let service = ControlledService([thread("a", ["TRASH", "CATEGORY_PERSONAL"], inbox)])
        let store = await opened(service, .bin)
        store.open(try find("a", store))
        await store.settle()
        store.search("zzz")
        store.move([try #require(store.openThread)], to: .social)
        await store.settle()
        #expect(await service.labels(of: "a0") == ["INBOX", "CATEGORY_SOCIAL"])
        #expect(await service.labels(of: "a1") == inbox)
    }

    @Test func unreadMailInBinDoesNotMakeAnInboxRowBold() async throws {
        let store = await opened(ControlledService([thread("a", inbox, ["TRASH", "UNREAD"])]))
        #expect(try !find("a", store).isUnread)
    }

    // MARK: Marking read only what was seen

    @Test func markingTheOpenEmailUnreadSticks() async throws {
        let service = ControlledService([thread("a", inbox), thread("b", inbox)])
        let store = await opened(service)
        store.open(try find("a", store))
        await store.settle()
        store.toggleSelection(try find("a", store))
        store.setRead(false, store.selectedThreads)
        await store.settle()
        await store.settleFetchingAhead()
        await store.settle()
        #expect(store.openThread?.isUnread == true)
        #expect(await service.labels(of: "a0") == unread)
    }

    @Test func anOlderEmailMadeUnreadElsewhereIsShownBeforeItIsMarkedRead() async throws {
        let service = ControlledService([thread("a", inbox, inbox, inbox, inbox)])
        let store = await opened(service)
        store.open(try find("a", store))
        await store.settle()
        #expect(store.reading?.expanded == ["a3"])
        store.closeThread()
        await service.setThreads([thread("a", unread, inbox, inbox, inbox)])
        await store.refresh()
        await store.settle()
        store.open(try find("a", store))
        await store.settle()
        #expect(store.reading?.expanded == ["a0", "a3"])
        #expect(await service.labels(of: "a0") == inbox)
    }

    @Test func closingAnEmailWhileItLoadsLeavesItUnread() async throws {
        let service = ControlledService([thread("a", unread)])
        let stub = try JSONDecoder().decode(GmailMessage.self, from: Data("{\"id\":\"x\"}".utf8))
        let message = MailMessage(id: "a0", from: .unknown, date: .now, unfinished: stub)
        await service.setMessages([message], in: "a")
        await service.finishing.close()
        let store = await opened(service)
        store.open(try find("a", store))
        await service.finishing.waitForArrival()
        store.toggleExpanded(message)
        await service.finishing.open()
        await store.settle()
        #expect(store.reading?.messages?.first?.text == "Long")
        #expect(await service.labels(of: "a0") == unread)
        store.toggleExpanded(message)
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox)
    }

    @Test func aSlowAnswerCannotHideANewerEmail() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service)
        await service.reading.close()
        store.open(try find("a", store))
        await service.reading.waitForArrival()
        await service.setThreads([thread("a", inbox, unread)])
        let refresh = Task { await store.refresh() }
        await refresh.value
        await service.reading.open()
        await store.settle()
        #expect(store.reading?.messages?.map(\.id) == ["a0", "a1"] && store.reading?.isOutdated == false)
    }

    @Test func actionsCoverEveryEmailShown() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service)
        await service.setThreads([thread("a", inbox, unread)])
        store.open(try find("a", store))
        await store.settle()
        store.archive([try #require(store.openThread)])
        await store.settle()
        #expect(await service.labels(of: "a0") == ["CATEGORY_PERSONAL"])
        #expect(await service.labels(of: "a1") == ["CATEGORY_PERSONAL"])
    }

    /// The email is still on screen while it slides away. Taking its images back then would load it again.
    @Test func goingBackLeavesTheImagesInTheDepartingEmail() async throws {
        let store = await opened(ControlledService([thread("a", inbox)]))
        store.open(try find("a", store))
        await store.settle()
        let departing = try #require(store.reading)
        departing.imagesAllowed = ["a0"]
        store.closeThread()
        #expect(store.reading == nil && departing.imagesAllowed == ["a0"])
        store.open(try find("a", store))
        #expect(store.reading === departing && departing.imagesAllowed.isEmpty)
        await store.settle()
    }

    @Test func imagesAreAllowedForOneVisit() async throws {
        let store = await opened(ControlledService([thread("a", inbox), thread("b", inbox)]))
        store.open(try find("a", store))
        await store.settle()
        store.reading?.imagesAllowed = ["a0"]
        store.open(try find("b", store))
        await store.settle()
        store.open(try find("a", store))
        #expect(store.reading?.messages != nil && store.reading?.imagesAllowed.isEmpty == true)
        await store.settle()
    }

    @Test func askingTwiceStandsEvenIfTheFirstFails() async throws {
        let service = ControlledService([thread("a", inbox)])
        let store = await opened(service, .inbox)
        await service.failChange(1)
        await service.changing.close()
        store.move([try find("a", store)], to: .social)
        store.move([try find("a", store)], to: .social)
        await service.changing.open()
        await store.settle()
        #expect(await service.labels(of: "a0") == ["INBOX", "CATEGORY_SOCIAL"])
    }

    // MARK: Reading, searching, signing in, sending

    @Test func newEmailInTheOpenConversationAppears() async throws {
        let service = ControlledService([thread("a", unread)])
        let store = await opened(service)
        store.open(try find("a", store))
        await store.settle()
        await service.setThreads([thread("a", inbox, unread)])
        await store.refresh()
        await store.settle()
        #expect(store.reading?.messages?.map(\.id) == ["a0", "a1"])
        #expect(await service.labels(of: "a1") == inbox)
    }

    @Test func hiddenEmailIsNotMarkedReadUntilItIsBack() async throws {
        let service = ControlledService([thread("a", unread), thread("b", inbox)])
        let store = await opened(service)
        store.open(try find("a", store))
        await store.settle()
        store.toggleSelection(try find("b", store))
        await service.setThreads([thread("a", inbox, unread), thread("b", inbox)])
        await store.refresh()
        await store.settle()
        #expect(store.reading?.messages?.count == 2)
        #expect(await service.labels(of: "a1") == unread)
        store.endSelecting()
        await eventually { await service.labels(of: "a1") == inbox }
        await store.settle()
    }

    @Test func cannotAnswerAnOutdatedEmail() async throws {
        let service = ControlledService([thread("a", unread)])
        let store = await opened(service)
        store.open(try find("a", store))
        await store.settle()
        await service.setThreads([thread("a", inbox, unread)])
        await service.failMessages(.offline)
        await store.refresh()
        await store.settle()
        #expect(store.reading?.isOutdated == true && store.reading?.errorText != nil && store.reading?.messages?.count == 1)
        await service.failMessages(nil)
        store.loadMessages()
        await store.settle()
        #expect(store.reading?.isOutdated == false && store.reading?.messages?.count == 2)
    }

    @Test func onlyEmailsThatArrivedAreMarkedRead() async throws {
        let service = ControlledService([thread("a", unread, unread)])
        await service.setMessages([MailMessage(id: "a0", from: .unknown, date: .now)], in: "a")
        let store = await opened(service)
        store.open(try find("a", store))
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox)
        #expect(await service.labels(of: "a1") == unread)
    }

    @Test func readingAndStarringKeepTheSelection() async throws {
        let store = await opened(ControlledService([thread("a", unread), thread("b", inbox)]))
        store.open(try find("a", store))
        store.toggleSelection(try find("b", store))
        await store.settle()
        store.toggleStar(try find("a", store))
        await store.settle()
        #expect(store.isSelecting && store.selectedThreads.map(\.id) == ["b"])
    }

    @Test func loadingCarriesOnWhenEverythingShownIsArchived() async {
        let service = ControlledService((0..<5).map { thread("t\($0)-", inbox) })
        await service.page(size: 3, error: nil)
        let store = await opened(service)
        // Gmail hears of it only after the next page, so that page is the one after these three.
        await service.changing.close()
        store.archive(store.threads)
        #expect(store.threads.isEmpty && store.nextPage != nil)
        await store.loadMore()
        #expect(ids(store) == ["t3-", "t4-"])
        await service.changing.open()
        await store.settle()
    }

    @Test func onlyMarksReadOnceItHasLoaded() async throws {
        let service = ControlledService([thread("a", unread)])
        let store = await opened(service)
        await service.failMessages(.badResponse)
        store.open(try find("a", store))
        await store.settle()
        #expect(store.reading?.errorText != nil && store.openThread?.isUnread == true)
        await service.failMessages(nil)
        store.loadMessages()
        await store.settle()
        #expect(store.reading?.messages?.count == 1 && store.openThread?.isUnread == false && ids(store) == ["a"])
        #expect(await service.labels(of: "a0") == inbox)
    }

    @Test func expiredSignInIsReported() async {
        let service = ControlledService([thread("a", unread)])
        let store = await opened(service)
        await service.failChange(1, with: .signInExpired)
        store.archive(store.threads)
        await store.settle()
        #expect(store.needsSignIn && store.waitingChanges == 1)
        store.signedInAgain(using: service)
        await store.settle()
        #expect(!store.needsSignIn && store.threads.isEmpty)
        #expect(await !service.labels(of: "a0").contains("INBOX"))
    }

    @Test func failedPagingCanBeRetried() async {
        let service = ControlledService((0..<5).map { thread("t\($0)-", inbox) })
        await service.page(size: 3, error: .offline)
        let store = await opened(service)
        await store.loadMore()
        #expect(store.loadMoreFailed && store.threads.count == 3)
        await service.page(size: 3, error: nil)
        await store.loadMore()
        #expect(!store.loadMoreFailed && store.threads.count == 5)
    }

    @Test func endingSearchReturnsToTheView() async {
        let service = ControlledService([thread("a", inbox), thread("b", inbox)])
        let store = await opened(service)
        store.searchText = "a"
        store.search("a")
        await store.settle()
        #expect(ids(store) == ["a"])
        store.endSearch()
        await store.settle()
        #expect(ids(store) == ["a", "b"] && store.searchText.isEmpty)
    }

    @Test func doubleTapSendsOnce() async throws {
        let service = ControlledService([]), draft = Draft(to: "a@example.com")
        let store = await opened(service)
        await service.sending.close()
        let first = Task { try await store.send(draft) }
        await service.sending.waitForArrival()
        let second = Task { try await store.send(draft) }
        await store.settleFetchingAhead()
        await service.sending.open()
        try await first.value
        try await second.value
        #expect(await service.sent == 1)
    }
}
