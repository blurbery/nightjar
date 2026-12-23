import Foundation
import Observation

struct Toast: Identifiable {
    let id = UUID()
    let text: String
    var undo: (@MainActor () -> Void)?
}

/// The conversation on screen. It lives here, not in a view, so folding the Duo keeps your place.
@MainActor @Observable
final class Reading {
    let threadID: String
    fileprivate(set) var messages: [MailMessage]?
    fileprivate(set) var errorText: String?
    /// A newer email exists here that hasn't loaded, so replying would answer the wrong one.
    fileprivate(set) var isOutdated = false
    fileprivate(set) var expanded: Set<String> = []
    /// Emails that have been on screen, as opposed to only fetched ahead.
    @ObservationIgnored fileprivate var presented: Set<String> = []
    /// Marked unread by you on this visit, so nothing marks them read again.
    @ObservationIgnored fileprivate var keptUnread: Set<String> = []
    /// Long emails whose text couldn't be fetched, and why.
    fileprivate(set) var failedBodies: [String: String] = [:]
    var imagesAllowed: Set<String> = []
    /// Emails to mark read once you've seen them: those unread when you opened the conversation, or that came
    /// in since. One you mark unread yourself is taken out, so it stays unread.
    @ObservationIgnored fileprivate var markWhenSeen: Set<String> = []
    /// Whether "Mark as read when opened" was on when it was opened. Turning it on later is for what you open next.
    @ObservationIgnored fileprivate var marksRead = true
    @ObservationIgnored fileprivate var fetching: Set<String> = []
    /// How tall each email was at each width, so it doesn't jump when it comes back.
    @ObservationIgnored var heights: [String: CGFloat] = [:]

    init(threadID: String) { self.threadID = threadID }
}

/// The state of one signed-in mailbox.
///
/// It keeps what Gmail last said (`base`) apart from the changes you have made (`operations`), and shows one laid
/// over the other. So a slow reply can't bring back something you archived, a failed change disappears without
/// disturbing the others, and undo reverses only what really changed.
///
/// A label change is safe to repeat. When Gmail doesn't answer, the change waits and is sent again, because it may
/// or may not have gone through. Only a clear refusal makes the app give up on it.
@MainActor @Observable
final class MailStore {
    private(set) var address: String
    private(set) var labels: [UserLabel] = []
    private(set) var photo: Data?
    private(set) var mailbox: Mailbox = .primary
    private(set) var threads: [MailThread] = []
    private(set) var counts: [Mailbox: UnreadCount] = [:]
    private(set) var isLoading = true
    /// Some of the first page is showing while the rest arrives.
    private(set) var isFillingIn = false
    /// Identifies the next page still to load, if there is one.
    private(set) var nextPage: String?
    private(set) var errorText: String?
    private(set) var loadMoreFailed = false
    private(set) var activeSearch: String?
    private(set) var openThread: MailThread?
    private(set) var reading: Reading?
    private(set) var isSelecting = false {
        // The open conversation comes back into view, with anything that arrived meanwhile.
        didSet {
            if oldValue, !isSelecting { Task { markShownAsRead() } }
            if isSelecting { received.cancel() }
        }
    }
    private(set) var selection: Set<String> = []
    /// Changes held back until Gmail can be reached again.
    private(set) var waitingChanges = 0
    /// Every change Gmail hasn't confirmed, including those being sent right now. Signing out could lose any of them.
    var unconfirmedChanges: Int { queuedChanges + directChanges }
    private var queuedChanges = 0
    /// Those that don't wait in the queue, such as deleting a draft.
    private var directChanges = 0
    var needsSignIn = false
    var searchText = ""
    var isSearching = false
    private(set) var toast: Toast?
    /// Here, not in a view, so folding the Duo keeps Settings open.
    var isShowingSettings = false {
        // The open conversation comes back into view, with anything that arrived meanwhile.
        didSet {
            if oldValue, !isShowingSettings { markShownAsRead() }
            // Nothing should open over it.
            if isShowingSettings { received.cancel() }
        }
    }
    let settings: AppSettings
    var draft: Draft? {
        // The open conversation comes back into view, with anything that arrived while you were writing.
        didSet {
            if oldValue != nil, draft == nil { markShownAsRead() }
            // Nothing should open over what you are writing.
            if draft != nil { received.cancel() }
        }
    }
    /// Files from the open email that are being fetched or shown.
    let received: ReceivedFiles
    /// Emails on screen now, whose contents are worth having ready.
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    /// The saved draft being fetched.
    private(set) var openingDraft: String?
    /// Waiting for you to confirm.
    var draftToDelete: MailThread?
    @ObservationIgnored private var fetchedAhead: [Date] = []
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    /// A long email being made ready to forward.
    @ObservationIgnored private var forwardTask: Task<Void, Never>?
    /// Whether the app is on screen. Nothing is marked read while it isn't.
    @ObservationIgnored var isInFront = true {
        didSet { if isInFront, !oldValue { markShownAsRead() } }
    }
    /// Opens the next email after the open one is archived or binned. For layouts that show the list beside it.
    @ObservationIgnored var opensNext = false
    /// The email at the top of the screen when each view was last scrolled.
    @ObservationIgnored var topEmails: [Mailbox: String] = [:]

    /// What you asked for, on its way to Gmail. It says how things should end up, not what differs right now,
    /// so it still means the same thing if an earlier change fails.
    private struct Operation {
        enum Kind { case change, undo, markAllRead(Mailbox, pressed: Date) }
        let id: Int
        let kind: Kind
        var steps: [LabelEdit]
        /// Messages finished so far in each step, for carrying on after an interruption.
        var sent: [Int: Set<String>] = [:]
        var applied: [LabelEdit] = []
        /// Sent, but Gmail never answered, so it may have gone through. Kept exactly as first sent: by the next
        /// try Gmail may already show the result, and then there would seem to be nothing to undo.
        var uncertain: (step: Int, ids: [String], edits: [LabelEdit])?
        var isCancelled = false
        var serverErrors = 0

        var isMarkAllRead: Bool { if case .markAllRead = kind { true } else { false } }
        var isUndo: Bool { if case .undo = kind { true } else { false } }
    }

    private struct Entry {
        var thread: MailThread
        /// Gmail's own list decides what belongs in a view until you change something.
        var isChanged = false
        /// How the list shows it when no change is on its way. Worked out once, because most rows never change.
        var shown: MailThread?
    }

    /// A view as you left it, to show at once when you come back.
    private struct SavedView { let base: [Entry], asOf: Int, hasMore: Bool }

    private struct Moved {
        var thread: MailThread
        /// The number of the last confirmed change to it. A list Gmail sent before that doesn't know about it.
        var lastChange = 0
    }

    private struct Confirmed { let number: Int, edits: [LabelEdit], unread: [Mailbox: Int] }

    @ObservationIgnored private var service: any MailService
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private var savedViews: [Mailbox: SavedView] = [:]
    @ObservationIgnored private var recentViews: [Mailbox] = []
    /// Conversations you changed lately, so they show at once wherever they belong now, even in a list that
    /// was loaded without them.
    @ObservationIgnored private var moved: [String: Moved] = [:]
    @ObservationIgnored private var recentlyMoved: [String] = []
    /// How many changes Gmail had confirmed when this list was asked for. Nil until it has loaded.
    @ObservationIgnored private var listAsOf: Int?
    /// Whether Gmail has older mail than this list shows.
    @ObservationIgnored private var listHasMore = false
    /// Conversations opened lately, so going back to one is instant.
    @ObservationIgnored private var readings: [String: Reading] = [:]
    @ObservationIgnored private var recentReadings: [String] = []
    @ObservationIgnored private var staleCounts: Set<Mailbox> = []
    @ObservationIgnored private var accountTask: Task<Void, Never>?
    @ObservationIgnored private var base: [Entry] = []
    /// How many of `base`, from the top, Gmail has confirmed since the last refresh. The rest were loaded earlier and
    /// stay on screen while they are checked.
    @ObservationIgnored private var verified = 0
    /// Only part of the first page has arrived, so this isn't worth keeping.
    @ObservationIgnored private var isIncomplete = false
    @ObservationIgnored private var openBase: Entry?
    /// Goes up when there is news about the open conversation, to spot a reply that was already on its way.
    @ObservationIgnored private var openNews = 0
    /// The view the open conversation came from, which decides what its actions touch even if you start a search.
    @ObservationIgnored private(set) var openScope: Mailbox = .primary
    @ObservationIgnored private var baseCounts: [Mailbox: (count: UnreadCount, asOf: Int)] = [:]
    /// Every message's labels as Gmail last confirmed them, in any view.
    @ObservationIgnored private var confirmedLabels: [String: Set<String>] = [:]
    @ObservationIgnored private var operations: [Operation] = [] {
        didSet { if queuedChanges != operations.count { queuedChanges = operations.count } }
    }
    /// Changes Gmail has confirmed, kept for a while because a reply requested earlier won't include them.
    @ObservationIgnored private var confirmed: [Confirmed] = []
    @ObservationIgnored private var confirmedCount = 0
    /// What each finished change really did, for its Undo.
    @ObservationIgnored private var applied: [Int: [LabelEdit]] = [:]
    @ObservationIgnored private var nextOperationID = 0
    @ObservationIgnored private var nextPageToken: String? { didSet { nextPage = nextPageToken.map { "\(generation) \($0)" } } }
    @ObservationIgnored private var toastOperation: Int?
    /// Shown once the current message goes, so it doesn't take someone's Undo away.
    @ObservationIgnored private var laterToast: Toast?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var moreTask: Task<Void, Never>?
    @ObservationIgnored private var countTask: Task<Void, Never>?
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var sendingDrafts: Set<UUID> = []

    init(service: any MailService, address: String = "", settings: AppSettings? = nil, retryDelay: Duration = .seconds(15), received: ReceivedFiles = ReceivedFiles()) {
        self.service = service
        self.settings = settings ?? AppSettings()
        self.address = address
        self.retryDelay = retryDelay
        self.received = received
        received.say = { [weak self] text in self?.show(Toast(text: text)) }
        received.askToSignIn = { [weak self] in
            guard let self, !needsSignIn else { return false }
            needsSignIn = true
            return true
        }
        received.didClose = { [weak self] in self?.markShownAsRead() }
    }

    /// Reaching this conversation starts the next page loading, a little before the end.
    var prefetchID: String? { nextPage != nil && threads.count > 8 ? threads[threads.count - 8].id : nil }
    /// When "Select all" was tapped, until something is chosen or left out by hand.
    private var selectedAllAt: Date?
    var allSelected: Bool { !threads.isEmpty && selection.count == threads.count }
    var unread: UnreadCount? { counts[mailbox] }
    var selectedThreads: [MailThread] { threads.filter { selection.contains($0.id) } }

    /// Search results span the whole mailbox, so they follow the same rules as All mail.
    var scope: Mailbox { activeSearch == nil ? mailbox : .allMail }

    /// Your own labels on a conversation, in the order they are listed.
    func labelNames(on thread: MailThread) -> [String] { labels.filter { thread.has($0.id) }.map(\.name) }

    // MARK: Loading

    func start() async { await refresh() }

    /// Finds the account's address and labels alongside the mail, not before it.
    private func loadAccount() {
        guard accountTask == nil else { return }
        accountTask = Task { [service] in
            do {
                async let labels = service.labels()
                if address.isEmpty { address = try await service.address() }
                self.labels = try await labels
                if photo == nil { photo = await service.photo() }
            } catch { report(error) }
            accountTask = nil
        }
    }

    /// Stops everything, when signing out or changing account.
    func stop() {
        isStopped = true
        isShowingSettings = false
        generation += 1
        [accountTask, loadTask, moreTask, countTask, readTask, runner, retry, prefetchTask, checkTask].forEach { $0?.cancel() }
        operations = []
        received.stop()
    }

    func show(_ mailbox: Mailbox) {
        if mailbox == self.mailbox, activeSearch == nil, !isSearching {
            Task { await refresh() }
            return
        }
        saveView()
        self.mailbox = mailbox
        activeSearch = nil
        searchText = ""
        isSearching = false
        closeThread()
        reload()
    }

    private func saveView() {
        guard activeSearch == nil, !isIncomplete, let listAsOf else { return }
        savedViews[mailbox] = SavedView(base: base, asOf: listAsOf, hasMore: listHasMore)
        recentViews.removeAll { $0 == mailbox }
        recentViews.append(mailbox)
        if recentViews.count > 8 { savedViews[recentViews.removeFirst()] = nil }
    }

    /// Brings back a view as you left it, with everything that has been changed since.
    private func restoreView() {
        let saved = activeSearch == nil ? savedViews[mailbox] : nil
        base = (saved?.base ?? []).map(upToDate)
        nextPageToken = nil
        verified = 0
        listAsOf = saved?.asOf
        listHasMore = saved?.hasMore ?? false
        includeMoved()
        // Not seen before, so these few are only the start of it.
        isIncomplete = saved == nil && !base.isEmpty
        isFillingIn = isIncomplete
    }

    /// Gives a conversation the labels Gmail last confirmed.
    private func upToDate(_ entry: Entry) -> Entry {
        var entry = entry
        for index in entry.thread.messages.indices {
            guard let labels = confirmedLabels[entry.thread.messages[index].id], labels != entry.thread.messages[index].labels else { continue }
            entry.thread.messages[index].labels = labels
            entry.isChanged = true
        }
        entry.shown = shown(entry)
        return entry
    }

    private func ids(_ edits: [LabelEdit]) -> Set<String> { edits.filter(\.change.movesMail).reduce(into: []) { $0.formUnion($1.messageIDs) } }

    private func rememberMoved(_ steps: [LabelEdit]) {
        let changed = ids(steps)
        guard !changed.isEmpty else { return }
        var batch: Set<String> = []
        for entry in base + [openBase].compactMap(\.self) where entry.thread.messages.contains(where: { changed.contains($0.id) }) {
            moved[entry.thread.id] = Moved(thread: entry.thread, lastChange: moved[entry.thread.id]?.lastChange ?? 0)
            batch.insert(entry.thread.id)
        }
        recentlyMoved.removeAll(where: batch.contains)
        recentlyMoved += batch
        // The latest ones can still be undone, and any on their way are still needed, however many there are.
        let waiting = ids(operations.flatMap(\.steps))
        var extra = recentlyMoved.count - 200
        guard extra > 0 else { return }
        recentlyMoved.removeAll { id in
            guard extra > 0, !batch.contains(id), moved[id]?.thread.messages.contains(where: { waiting.contains($0.id) }) != true else { return false }
            extra -= 1
            moved[id] = nil
            return true
        }
    }

    /// Conversations changed since Gmail was asked for this list, so its answer can't be right about them.
    private func newsForList() -> [String: MailThread] {
        guard !moved.isEmpty else { return [:] }
        // Including any being undone: Gmail may have had the change, and not yet its reversal.
        let waiting = ids(operations.flatMap(\.steps)), asOf = listAsOf ?? -1
        return moved.filter { $0.value.lastChange > asOf || $0.value.thread.messages.contains { waiting.contains($0.id) } }.mapValues(\.thread)
    }

    /// Puts conversations you moved into this list, in date order, if they belong here and it was loaded without them.
    private func includeMoved() {
        // Only Gmail can say what matches a search.
        guard activeSearch == nil, mailbox.query == nil, mailbox != .drafts else { return }
        let news = newsForList()
        guard !news.isEmpty else { return }
        let edits = pendingEdits, listed = Dictionary(base.enumerated().map { ($1.thread.id, $0) }) { first, _ in first }
        // A copy from before newer emails arrived in the conversation gives way to the one that has them.
        let outdated = Set(news.values.filter { thread in
            listed[thread.id].map { Set(base[$0].thread.messages.map(\.id)).isStrictSubset(of: thread.messages.map(\.id)) } ?? false
        }.map(\.id))
        verified -= base.prefix(verified).count { outdated.contains($0.thread.id) }
        if !outdated.isEmpty { base.removeAll { outdated.contains($0.thread.id) } }
        for thread in news.values where listed[thread.id] == nil || outdated.contains(thread.id) {
            let entry = upToDate(Entry(thread: thread, isChanged: true))
            guard visible(entry, edits, in: mailbox) != nil else { continue }
            let place = base.firstIndex { $0.thread.date < thread.date } ?? base.count
            // Older than everything loaded, so it comes with a later page.
            if place == base.count, listHasMore { continue }
            base.insert(entry, at: place)
            if place < verified || (place == verified && !listHasMore) { verified += 1 }
        }
    }

    /// Stops vouching for mail that Gmail's newer list says has gone, because it was moved somewhere else since.
    private func forgetMovedElsewhere(asOf: Int, page: ThreadPage, below newest: Date = .distantFuture) {
        guard activeSearch == nil, mailbox.query == nil, !moved.isEmpty else { return }
        let listed = Set(page.threads.map(\.id)), waiting = ids(operations.flatMap(\.steps)), oldest = page.nextPageToken == nil ? .distantPast : page.threads.last?.date ?? .distantFuture
        for (id, item) in moved where item.lastChange <= asOf && !listed.contains(id) && item.thread.date > oldest && item.thread.date < newest && !item.thread.messages.contains(where: { waiting.contains($0.id) }) {
            guard mailbox.contains(upToDate(Entry(thread: item.thread)).thread) else { continue }
            moved[id] = nil
            // It has gone from any list that holds only some of this one's mail. It may still belong in others, such as All mail.
            for (box, view) in savedViews where box.query == nil && Set(mailbox.labelIDs).isSubset(of: box.labelIDs) && view.base.contains(where: { $0.thread.id == id }) {
                savedViews[box] = SavedView(base: view.base.filter { $0.thread.id != id }, asOf: view.asOf, hasMore: view.hasMore)
            }
        }
        recentlyMoved.removeAll { moved[$0] == nil }
    }

    func search(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = text.isEmpty ? nil : text
        guard next != activeSearch else { return }
        saveView()
        activeSearch = next
        reload()
    }

    func endSearch() {
        searchText = ""
        isSearching = false
        search("")
    }

    private func reload() {
        restoreView()
        errorText = nil
        loadMoreFailed = false
        endSelecting()
        rebuild()
        startLoading()
    }

    /// Replaces any load still running, so flicking between views doesn't use up Gmail's limits.
    @discardableResult private func startLoading(quietly: Bool = false) -> Task<Void, Never> {
        loadTask?.cancel()
        moreTask?.cancel()
        moreTask = nil
        generation += 1
        isLoading = true
        let task = Task { [generation] in await load(generation, quietly: quietly) }
        loadTask = task
        return task
    }

    func refresh() async {
        guard !isStopped else { return }
        resume()
        loadAccount()
        await startLoading().value
    }

    private func load(_ current: Int, quietly: Bool) async {
        let asOf = confirmedCount
        do {
            let page = try await firstPage { [weak self] threads in await self?.showFirst(threads, of: current, asOf: asOf) }
            guard current == generation else { return }
            guard remembersChanges(since: asOf) else { startLoading(quietly: quietly); return }
            isFillingIn = false
            isIncomplete = false
            verified = 0
            listAsOf = asOf
            forgetMovedElsewhere(asOf: asOf, page: page)
            add(entries(page.threads, asOf: asOf), nextPageToken: page.nextPageToken)
            errorText = nil
            loadMoreFailed = false
            if let open = openBase, let fresh = base.first(where: { $0.thread.id == open.thread.id }) { updateOpen(fresh) }
            rebuild()
        } catch {
            guard current == generation else { return }
            if isFillingIn { loadMoreFailed = true }
            isFillingIn = false
            if !quietly || (error as? MailError)?.needsSignIn == true { report(error) }
        }
        isLoading = false
        refreshCounts(Set(Mailbox.main + [mailbox]))
        checkLaterPages()
    }

    /// After a refresh, asks again for pages loaded before, so mail moved elsewhere doesn't linger further down.
    /// It costs little: conversations that haven't changed aren't fetched again.
    private func checkLaterPages() {
        guard verified < base.count, nextPageToken != nil, moreTask == nil else { return }
        moreTask = Task {
            while !Task.isCancelled, verified < base.count, nextPageToken != nil, !loadMoreFailed { await loadNextPage() }
            if !Task.isCancelled { moreTask = nil }
        }
    }

    private func firstPage(soFar: @escaping @Sendable ([MailThread]) async -> Void) async throws -> ThreadPage {
        if let activeSearch { return try await service.search(activeSearch, pageToken: nil) }
        return try await service.threads(in: mailbox, pageToken: nil, soFar: soFar)
    }

    /// Shows the first emails while the rest of the page arrives, unless the view already has something to show.
    private func showFirst(_ threads: [MailThread], of current: Int, asOf: Int) {
        guard current == generation, base.isEmpty || isFillingIn, remembersChanges(since: asOf) else { return }
        isFillingIn = true
        isIncomplete = true
        base = entries(threads, asOf: asOf)
        listHasMore = true
        includeMoved()
        rebuild()
    }

    /// Adds a page from Gmail after those already confirmed. Older rows below stay until their own page is checked.
    private func add(_ page: [Entry], nextPageToken token: String?) {
        let above = base.prefix(verified), known = Set(above.map(\.thread.id))
        let new = page.filter { !known.contains($0.thread.id) }, ids = Set(page.map(\.thread.id))
        // These find their own place again below, because the page may have changed what is around them.
        let news = newsForList()
        var below = base.dropFirst(verified).filter { news[$0.thread.id] == nil }[...]
        if token == nil { below = [] }
        else if let last = page.last?.thread.id, let end = below.firstIndex(where: { $0.thread.id == last }) { below = below[(end + 1)...] }
        base = above + new + below.filter { !ids.contains($0.thread.id) }
        verified = above.count + new.count
        nextPageToken = token
        listHasMore = token != nil
        includeMoved()
    }

    /// Loads the next page. The store owns the request, so scrolling away from the end doesn't cancel it.
    func loadMore() async {
        if nextPageToken == nil, loadMoreFailed { return await startLoading().value }
        await loadTask?.value
        if moreTask == nil {
            moreTask = Task {
                await loadNextPage()
                if !Task.isCancelled { moreTask = nil }
            }
        }
        await moreTask?.value
    }

    private func loadNextPage() async {
        guard let token = nextPageToken else { return }
        let current = generation, asOf = confirmedCount
        isLoading = true
        loadMoreFailed = false
        do {
            let page = try await page(after: token)
            guard current == generation else { return }
            guard remembersChanges(since: asOf) else { startLoading(); return }
            if verified > 0, let listAsOf { forgetMovedElsewhere(asOf: listAsOf, page: page, below: base[verified - 1].thread.date) }
            add(entries(page.threads, asOf: asOf), nextPageToken: page.nextPageToken)
            rebuild()
        } catch {
            guard current == generation else { return }
            loadMoreFailed = true
            report(error)
        }
        isLoading = false
    }

    private func page(after token: String?) async throws -> ThreadPage {
        if let activeSearch { return try await service.search(activeSearch, pageToken: token) }
        return try await service.threads(in: mailbox, pageToken: token)
    }

    private func remembersChanges(since number: Int) -> Bool { number >= (confirmed.first?.number ?? 1) - 1 }

    /// Brings a reply up to date with changes confirmed after it was requested.
    private func entries(_ threads: [MailThread], asOf: Int) -> [Entry] {
        let later = confirmed.filter { $0.number > asOf }.flatMap(\.edits), waiting = ids(operations.flatMap(\.steps))
        return threads.map { thread in
            var entry = Entry(thread: thread)
            entry.isChanged = entry.thread.apply(later)
            for message in entry.thread.messages { confirmedLabels[message.id] = message.labels }
            entry.shown = shown(entry)
            if let known = moved[thread.id] {
                // An older answer can be missing an email that was found, and moved, after it was asked for.
                let isOlder = (asOf < known.lastChange || known.thread.messages.contains { waiting.contains($0.id) }) && Set(thread.messages.map(\.id)).isStrictSubset(of: known.thread.messages.map(\.id))
                if !isOlder { moved[thread.id]?.thread = entry.thread }
            }
            return entry
        }
    }

    /// Takes in news about the open conversation, and fetches any email that has just arrived in it.
    private func updateOpen(_ fresh: Entry) {
        if fresh.thread.messages.map(\.id) != openBase?.thread.messages.map(\.id) { openNews += 1 }
        openBase = fresh
        guard let shown = reading?.messages, openScope != .drafts else { return }
        if Set(shown.filter { !$0.isDraft }.map(\.id)) != Set(fresh.thread.messages.map(\.id)) {
            reading?.isOutdated = true
            loadMessages()
        }
    }

    /// Asks Gmail for unread totals. After your own changes the app already knows them, except for the "99+" ones.
    private func refreshCounts(_ boxes: Set<Mailbox>) {
        staleCounts.formUnion(boxes)
        guard !staleCounts.isEmpty else { return }
        countTask?.cancel()
        countTask = Task { [service] in
            let main = Mailbox.main.filter { $0 != mailbox }
            for box in ([mailbox] + main).filter(staleCounts.contains) + staleCounts.subtracting(Mailbox.main + [mailbox]) {
                let asOf = confirmedCount, wasBusy = !operations.isEmpty
                let count = try? await service.unreadCount(in: box)
                guard !Task.isCancelled else { return }
                guard let count else { continue }
                // A change that was on its way may or may not be in this total. It is asked for again afterwards.
                let isClear = !wasBusy && operations.isEmpty && asOf == confirmedCount
                if isClear { staleCounts.remove(box) } else if baseCounts[box] != nil { continue }
                baseCounts[box] = (count, confirmedCount)
                rebuildCounts()
            }
        }
    }

    // MARK: What is shown

    private var pendingEdits: [LabelEdit] { operations.filter { !$0.isCancelled }.flatMap(\.steps) }

    private func rebuild() {
        let edits = pendingEdits, affected = edits.reduce(into: Set<String>()) { $0.formUnion($1.messageIDs) }
        threads = affected.isEmpty ? base.compactMap(\.shown) : base.compactMap { entry in
            entry.thread.messages.contains { affected.contains($0.id) } ? visible(entry, edits, in: scope) : entry.shown
        }
        if isSelecting {
            selection.formIntersection(threads.map(\.id))
            if selection.isEmpty { isSelecting = false }
        }
        openThread = openBase.flatMap { visible($0, edits, in: openScope) }
        if openThread == nil, reading != nil { closeThread() }
        rebuildCounts()
    }

    private func shown(_ entry: Entry) -> MailThread? { visible(entry, [], in: scope) }

    /// A conversation stays listed after a read, star or label change, and leaves when it no longer belongs here.
    private func visible(_ entry: Entry, _ edits: [LabelEdit], in box: Mailbox) -> MailThread? {
        var thread = entry.thread
        if thread.apply(edits) || entry.isChanged, !box.contains(thread) { return nil }
        return box.scoped(thread)
    }

    private func rebuildCounts() {
        let pending = unreadDelta(pendingEdits)
        for (box, base) in baseCounts {
            var count = base.count
            if !count.hasMore {
                count.value += confirmed.filter { $0.number > base.asOf }.reduce(0) { $0 + ($1.unread[box] ?? 0) }
                count.value = max(0, count.value + (pending[box] ?? 0))
            }
            if counts[box] != count { counts[box] = count }
        }
    }

    /// How edits change the unread totals, counting messages as Gmail does.
    private func unreadDelta(_ edits: [LabelEdit]) -> [Mailbox: Int] {
        var delta: [Mailbox: Int] = [:]
        for id in edits.reduce(into: Set<String>(), { $0.formUnion($1.messageIDs) }) {
            guard let labels = confirmedLabels[id] else { continue }
            let before = MessageRef(id: id, labels: labels)
            let after = MessageRef(id: id, labels: edits.reduce(labels) { $1.messageIDs.contains(id) ? $1.change.applied(to: $0) : $0 })
            for box in baseCounts.keys where box.query == nil {
                let was = before.has(GmailLabel.unread) && box.contains(before), isNow = after.has(GmailLabel.unread) && box.contains(after)
                if was != isNow { delta[box, default: 0] += isNow ? 1 : -1 }
            }
        }
        return delta
    }

    private static func isCancellation(_ error: any Error) -> Bool { error is CancellationError || (error as? URLError)?.code == .cancelled }

    private func report(_ error: any Error) {
        if Self.isCancellation(error) || isStopped { return }
        if (error as? MailError)?.needsSignIn == true { needsSignIn = true }
        errorText = error.localizedDescription
        // With mail on screen there is no room for a full error page, so say it in passing, but never over an Undo.
        if !threads.isEmpty, toast?.undo == nil { show(Toast(text: error.localizedDescription)) }
    }

    /// Carries on after signing in again to the same account.
    func signedInAgain(using service: any MailService) {
        self.service = service
        photo = nil
        needsSignIn = false
        errorText = nil
        if reading?.errorText != nil || reading?.failedBodies.isEmpty == false { loadMessages() }
        Task { await refresh() }
    }

    // MARK: Reading

    func open(_ thread: MailThread) {
        if scope == .drafts { return openDraft(thread) }
        guard reading?.threadID != thread.id else { return }
        leaveFiles()
        openBase = base.first { $0.thread.id == thread.id } ?? Entry(thread: thread)
        openScope = scope
        openThread = thread
        reading?.imagesAllowed = []
        let key = openScope == .drafts ? "drafts " + thread.id : thread.id, saved = readings[key]
        var isCurrent = false
        if let saved, let messages = saved.messages, openScope != .drafts {
            isCurrent = Set(messages.map(\.id)) == Set((openBase?.thread.messages ?? []).map(\.id))
            saved.isOutdated = Set(messages.map(\.id)) != Set((openBase?.thread.messages ?? []).map(\.id))
        }
        reading = saved ?? Reading(threadID: thread.id)
        reading?.keptUnread = []
        reading?.marksRead = settings.marksReadWhenOpened
        reading?.markWhenSeen = Set(thread.messages.filter { $0.has(GmailLabel.unread) }.map(\.id))
        readings[key] = reading
        recentReadings.removeAll { $0 == key }
        recentReadings.append(key)
        if recentReadings.count > 40 { readings[recentReadings.removeFirst()] = nil }
        if isCurrent, let reading {
            // An email's contents never change, so there is nothing to ask Gmail for.
            readTask?.cancel()
            reading.expanded.formUnion(reading.markWhenSeen)
            if let last = reading.messages?.last { reading.expanded.insert(last.id) }
            reading.presented.formUnion(reading.messages?.map(\.id) ?? [])
            markShownAsRead()
            Task { await finishBodies(in: reading) }
        } else { loadMessages() }
        prefetchAround(thread)
    }

    /// Fetches conversations before they are asked for, so opening one is instant. Never marks anything read.
    func prefetch(_ ids: [String]) {
        guard !needsSignIn, waitingChanges == 0, mailbox != .drafts else { return }
        let candidates = ids.filter { id in
            guard let thread = threads.first(where: { $0.id == id }), !thread.messages.isEmpty else { return false }
            return readings[id]?.messages.map { Set($0.map(\.id)) != Set(confirmedMessageIDs(id)) } ?? true
        }
        prefetchTask?.cancel()
        let wanted = candidates.prefix(8)
        guard !wanted.isEmpty else { return }
        prefetchTask = Task { [service] in
            // Let a quick scroll or tap go first.
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            await withTaskGroup(of: (String, [MailMessage]).self) { group in
                // Three at a time, so it never crowds out what you ask for.
                var waiting = Array(wanted)[...]
                for _ in 0..<3 {
                    guard !waiting.isEmpty, mayFetchAhead(), let id = waiting.popFirst() else { break }
                    group.addTask { (id, (try? await service.messages(in: id)) ?? []) }
                }
                while let (id, messages) = await group.next(), !Task.isCancelled {
                    keep(messages.filter { !$0.isDraft }, for: id)
                    if !waiting.isEmpty, mayFetchAhead(), let next = waiting.popFirst() { group.addTask { (next, (try? await service.messages(in: next)) ?? []) } }
                }
            }
        }
    }

    /// Gmail limits how much can be asked for each minute, and what you ask for yourself comes first.
    private func mayFetchAhead() -> Bool {
        fetchedAhead.removeAll { $0 < .now - 60 }
        guard !Task.isCancelled, fetchedAhead.count < 60 else { return false }
        fetchedAhead.append(.now)
        return true
    }

    private func prefetchAround(_ thread: MailThread) {
        guard let index = threads.firstIndex(where: { $0.id == thread.id }) else { return }
        prefetch([index + 1, index - 1, index + 2].filter(threads.indices.contains).map { threads[$0].id })
    }

    private func confirmedMessageIDs(_ id: String) -> [String] { base.first { $0.thread.id == id }?.thread.messages.map(\.id) ?? [] }

    private func keep(_ messages: [MailMessage], for id: String) {
        // The open conversation looks after itself.
        guard !isStopped, !messages.isEmpty, reading?.threadID != id else { return }
        let reading = readings[id] ?? Reading(threadID: id)
        let known = Dictionary((reading.messages ?? []).map { ($0.id, $0) }) { first, _ in first }
        reading.messages = messages.map { $0.unfinished != nil ? known[$0.id] ?? $0 : $0 }
        readings[id] = reading
        recentReadings.removeAll { $0 == id }
        recentReadings.append(id)
        if recentReadings.count > 40 { readings[recentReadings.removeFirst()] = nil }
    }

    // MARK: New mail

    /// Looks for new mail every so often while the app is open.
    func watchForMail(every interval: Duration = .seconds(20)) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, !isStopped else { return }
            checkForMail()
        }
    }

    /// A refresh nobody asked for, so it stays quiet if it fails and never interrupts anything.
    func checkForMail() {
        guard !isLoading, moreTask == nil, !needsSignIn, operations.isEmpty else { return resume() }
        startLoading(quietly: true)
    }

    /// Opens or closes one email in the conversation, fetching it first if it is a long one.
    func toggleExpanded(_ message: MailMessage) {
        guard let reading else { return }
        if reading.expanded.remove(message.id) != nil { return }
        reading.expanded.insert(message.id)
        markShownAsRead()
        Task { await finishBodies(in: reading) }
    }

    /// Fetches the long emails you can see, newest first.
    private func finishBodies(in reading: Reading) async {
        for message in (reading.messages ?? []).reversed() where message.unfinished != nil && reading.expanded.contains(message.id) {
            guard reading.fetching.insert(message.id).inserted else { continue }
            defer { reading.fetching.remove(message.id) }
            reading.failedBodies[message.id] = nil
            do {
                let finished = try await service.finish(message)
                guard !isStopped, let index = reading.messages?.firstIndex(where: { $0.id == message.id }) else { return }
                reading.messages?[index] = finished
                if self.reading === reading { markShownAsRead() }
            } catch {
                guard !Self.isCancellation(error) else { return }
                reading.failedBodies[message.id] = error.localizedDescription
                if (error as? MailError)?.needsSignIn == true { needsSignIn = true }
            }
        }
    }

    func retryBodies() {
        guard let reading else { return }
        Task { await finishBodies(in: reading) }
    }

    /// Files belong to the email they came with, so leaving it stops them.
    private func leaveFiles() {
        received.cancel()
        received.forgetThumbnails()
    }

    /// Opens or saves files that came with an email. This never changes the email or marks it read.
    func use(_ files: [MailAttachment], of message: MailMessage, for action: ReceivedFiles.Action) { received.start(action, files, of: message, using: service) }

    func closeThread() {
        readTask?.cancel()
        leaveFiles()
        // Images are allowed for one visit, not for good: loading them again would tell the sender again.
        reading?.imagesAllowed = []
        openBase = nil
        openThread = nil
        reading = nil
    }

    /// Loads the open conversation, and marks as read only the emails that really arrived on screen.
    func loadMessages() {
        guard let reading else { return }
        reading.errorText = nil
        readTask?.cancel()
        let news = openNews
        readTask = Task { [service] in
            do {
                let all = try await service.messages(in: reading.threadID)
                guard !Task.isCancelled, self.reading === reading else { return }
                let drafts = all.filter(\.isDraft), real = all.filter { !$0.isDraft }
                let known = Dictionary((reading.messages ?? []).map { ($0.id, $0) }) { first, _ in first }
                // Keep any long email that has already been fetched.
                let messages = (openScope == .drafts || real.isEmpty ? drafts : real).map { $0.unfinished != nil ? known[$0.id] ?? $0 : $0 }
                let listed = Set(openThread?.messages.map(\.id) ?? [])
                if openScope != .drafts { adopt(real) }
                let unread = Set(openThread?.messages.filter { $0.has(GmailLabel.unread) }.map(\.id) ?? [])
                for message in messages where !reading.presented.contains(message.id) {
                    if !reading.keptUnread.contains(message.id), reading.messages != nil || !listed.contains(message.id) { reading.markWhenSeen.insert(message.id) }
                    if message.id == messages.last?.id { reading.expanded.insert(message.id) }
                }
                reading.expanded.formUnion(unread.intersection(reading.markWhenSeen).intersection(messages.map(\.id)))
                reading.messages = messages
                reading.presented.formUnion(messages.map(\.id))
                // If the list has heard of a newer email since this was asked for, this answer is already old.
                let isOld = news != openNews && openScope != .drafts && !Set(openThread?.messages.map(\.id) ?? []).isSubset(of: messages.map(\.id))
                reading.isOutdated = isOld
                markShownAsRead()
                if isOld { return loadMessages() }
                await finishBodies(in: reading)
            } catch {
                guard !Task.isCancelled, self.reading === reading else { return }
                if reading.messages == nil || reading.isOutdated { reading.errorText = error.localizedDescription }
                if (error as? MailError)?.needsSignIn == true { needsSignIn = true }
            }
        }
    }

    /// Takes the messages in the open conversation from its full contents, which can be newer than the list, so
    /// that archiving or binning it covers everything you can see.
    private func adopt(_ messages: [MailMessage]) {
        guard var entry = openBase, messages.allSatisfy({ $0.labels != nil }), !messages.isEmpty else { return }
        let known = Dictionary(entry.thread.messages.map { ($0.id, $0) }) { first, _ in first }
        let refs = messages.map { known[$0.id] ?? MessageRef(id: $0.id, labels: $0.labels ?? []) }
        // Anything the list knows that this doesn't may be newer still.
        guard refs.map(\.id) != entry.thread.messages.map(\.id), Set(known.keys).isSubset(of: refs.map(\.id)) else { return }
        for ref in refs where known[ref.id] == nil { confirmedLabels[ref.id] = ref.labels }
        entry.thread.messages = refs
        entry.thread.count = refs.count
        openBase = entry
        if let index = base.firstIndex(where: { $0.thread.id == entry.thread.id }) {
            base[index].thread = entry.thread
            base[index].shown = shown(base[index])
        }
        rebuild()
    }

    /// Marks as read only emails you can see: opened out, fully loaded, and not hidden while you're writing, selecting others, looking at a file or in Settings.
    private func markShownAsRead() {
        guard isInFront, !isStopped, !isSelecting, !isShowingSettings, draft == nil, received.shown == nil, let reading, let messages = reading.messages, let openThread else { return }
        let seen = Set(messages.filter { $0.unfinished == nil && reading.expanded.contains($0.id) }.map(\.id)).intersection(reading.markWhenSeen)
        let unread = openThread.messages.filter { $0.has(GmailLabel.unread) && seen.contains($0.id) }
        reading.markWhenSeen.subtract(seen)
        // Still counted as seen, so turning the setting back on doesn't mark what you left unread.
        guard reading.marksRead, settings.marksReadWhenOpened else { return }
        if !unread.isEmpty { enqueue(.change, [LabelEdit(messageIDs: Set(unread.map(\.id)), change: LabelChange(remove: [GmailLabel.unread]))]) }
    }

    /// Whether an email's images load without asking. Never for one in Spam or Bin, even inside another conversation.
    func loadsImagesUnasked(in message: MailMessage) -> Bool {
        guard settings.images == .always, !openScope.includesSpamAndBin else { return false }
        // Either can be the older one, so both have to agree, and there has to be at least one.
        let known = [confirmedLabels[message.id], message.labels].compactMap(\.self)
        return !known.isEmpty && known.allSatisfy { $0.isDisjoint(with: [GmailLabel.spam, GmailLabel.trash]) }
    }

    // MARK: Messages in passing

    private func show(_ new: Toast, for operation: Int? = nil) {
        toast = new
        toastOperation = operation
    }

    /// Takes a message away, and shows any that was waiting behind it.
    func dismissToast(_ id: UUID) {
        guard toast?.id == id else { return }
        toast = laterToast
        toastOperation = nil
        laterToast = nil
    }

    /// Reports a change that failed, without taking away the Undo for a newer one.
    private func showFailure(_ text: String, of operation: Int, canUndo: Bool) {
        if toast?.undo != nil, toastOperation != operation { laterToast = Toast(text: text, undo: canUndo ? undoAction(for: operation) : nil) }
        else if canUndo { showUndo(text, for: operation) }
        else { show(Toast(text: text)) }
    }

    // MARK: Writing

    func compose() { draft = Draft().signed(settings.signatureToAdd) }

    /// The newest email here that belongs to the list it was opened from. In Bin, that is the newest one in the bin,
    /// not a later reply from someone else that is still in the inbox. Nil while a newer one is loading.
    var replyTarget: MailMessage? {
        guard let reading, !reading.isOutdated, let openThread else { return nil }
        let here = Set(openThread.messages.map(\.id))
        return reading.messages?.last { here.contains($0.id) }
    }

    func reply(to message: MailMessage, all: Bool) {
        guard let openThread, reading?.isOutdated == false else { return }
        draft = .reply(to: message, subject: openThread.subject, threadID: openThread.id, ownAddress: address, all: all).signed(settings.signatureToAdd)
    }

    /// Starts a new conversation with this email's words, design and files in it.
    func forward(_ message: MailMessage) {
        guard let openThread, reading?.isOutdated == false, message.unfinished == nil else { return }
        let subject = openThread.subject, isLong = (message.source?.utf8.count ?? 0) > 40_000
        guard isLong else { return draft = .forward(message, subject: subject).signed(settings.signatureToAdd) }
        guard forwardTask == nil else { return }
        forwardTask = Task { [reading] in
            let ready = await Draft.prepareForward(message, subject: subject)
            forwardTask = nil
            // Only if nothing else has been opened meanwhile.
            guard !isStopped, draft == nil, !isShowingSettings, self.reading === reading else { return }
            draft = ready.signed(settings.signatureToAdd)
        }
    }

    var isPreparingForward: Bool { forwardTask != nil }

    /// A file for the email being written.
    func fetch(_ file: MailAttachment, of messageID: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        guard !isStopped else { throw MailError.signInExpired }
        do { return try await service.attachment(file, of: messageID, progress: progress) } catch {
            if (error as? MailError)?.needsSignIn == true { needsSignIn = true }
            throw error
        }
    }

    func canReplyAll(to message: MailMessage) -> Bool {
        let people = Draft.recipients(replyingTo: message, ownAddress: address)
        return people.to.count + people.others.count > 1
    }

    // MARK: Drafts

    /// Opens a saved draft to carry on writing. A conversation can hold more than one, and the list shows the newest.
    private func openDraft(_ thread: MailThread) {
        guard openingDraft == nil, draft == nil, let id = thread.drafts.last else { return }
        openingDraft = thread.id
        Task { [service] in
            defer { openingDraft = nil }
            do {
                let found = try await service.draft(messageID: id)
                guard !isStopped, draft == nil, mailbox == .drafts else { return }
                if let found { draft = found } else {
                    show(Toast(text: "This draft has changed or gone"))
                    await refresh()
                }
            } catch { report(error) }
        }
    }

    func save(_ draft: Draft) async throws {
        guard !isStopped else { throw MailError.signInExpired }
        do { try await service.save(draft) } catch {
            if (error as? MailError)?.needsSignIn == true { needsSignIn = true }
            throw error
        }
        show(Toast(text: "Draft saved"))
        Task { await refresh() }
    }

    /// Asks first, because a deleted draft can't be brought back.
    func deleteDraft(_ thread: MailThread) {
        guard let id = thread.drafts.last else { return }
        directChanges += 1
        Task { [service] in
            defer { directChanges -= 1 }
            do {
                // Only the one that was asked about, never a newer version of it.
                show(Toast(text: try await service.deleteDraft(messageID: id) ? "Draft deleted" : "This draft has changed or gone"))
            } catch { report(error) }
            await refresh()
        }
    }

    /// Sends an email once. A second request for the same draft is ignored while the first is running.
    func send(_ draft: Draft) async throws {
        guard !isStopped else { throw MailError.signInExpired }
        guard sendingDrafts.insert(draft.id).inserted else { return }
        defer { sendingDrafts.remove(draft.id) }
        do { try await service.send(draft) } catch {
            if (error as? MailError)?.needsSignIn == true { needsSignIn = true }
            throw error
        }
        show(Toast(text: "Email sent"))
        if draft.threadID != nil, draft.threadID == reading?.threadID { loadMessages() }
        Task { await refresh() }
    }

    // MARK: Selecting

    func toggleSelection(_ thread: MailThread) {
        // Gmail doesn't allow changes to several drafts at once.
        guard scope != .drafts else { return }
        selectedAllAt = nil
        if selection.remove(thread.id) == nil { selection.insert(thread.id) }
        isSelecting = !selection.isEmpty
    }

    func toggleSelectAll() {
        selectedAllAt = allSelected ? nil : .now
        selection = allSelected ? [] : Set(threads.map(\.id))
    }

    /// "Select all" means the whole list as it was then, including unread mail further down that hasn't loaded yet or
    /// has loaded since. Choosing every email on screen by hand means only those.
    private var selectsWholeList: Bool { selectedAllAt != nil && isSelecting && activeSearch == nil && (listHasMore || isIncomplete || !allSelected) }

    /// What to call marking the selected emails read. Nil if there is nothing unread among them.
    var markReadTitle: String? {
        guard isSelecting, scope != .drafts, selectedThreads.contains(where: \.isUnread) || (selectsWholeList && (unread?.value ?? 0) > 0) else { return nil }
        return selection.count == 1 && !selectsWholeList ? "Mark as read" : "Mark all as read"
    }

    func markSelectedRead() {
        guard selectsWholeList, let selectedAllAt else { return setRead(true, selectedThreads) }
        endSelecting()
        markAllRead(before: selectedAllAt)
    }

    func endSelecting() {
        isSelecting = false
        selection = []
        selectedAllAt = nil
    }

    // MARK: Actions

    /// Emails that came to you, leaving out your own replies in the same conversation.
    private func received(_ thread: MailThread) -> [MessageRef] { thread.messages.filter { !$0.has(GmailLabel.sent) || $0.has(GmailLabel.inbox) } }

    /// Whether any of it came to you. Mail you only sent can't be sorted, marked important or reported.
    func hasReceived(_ threads: [MailThread]) -> Bool { threads.contains { !received($0).isEmpty } }

    func archive(_ threads: [MailThread]) { change(threads, "archived", LabelChange(remove: [GmailLabel.inbox]), thenNext: true, to: \.messages) }

    func bin(_ threads: [MailThread]) {
        change(threads, "deleted", LabelChange(add: [GmailLabel.trash], remove: [GmailLabel.inbox, GmailLabel.spam]), thenNext: true, to: \.messages)
    }

    /// Takes mail out of Bin or Spam and puts it back in the inbox. Your own replies go back to Sent, not the inbox.
    func restore(_ threads: [MailThread], from box: Mailbox) {
        let all = threads.flatMap(\.messages), incoming = Set(threads.flatMap(received).map(\.id))
        // Marking something as not spam shouldn't bring it back if it has been deleted somewhere else since.
        let out: Set = box == .spam ? [GmailLabel.spam] : [GmailLabel.trash, GmailLabel.spam]
        endSelecting()
        guard !all.isEmpty else { return }
        let position = placeOfOpen(threads)
        let id = enqueue(.change, [
            // In one step, so a dropped connection can't leave it out of Bin but not in the inbox.
            LabelEdit(messageIDs: incoming, change: LabelChange(add: [GmailLabel.inbox], remove: out)),
            LabelEdit(messageIDs: Set(all.map(\.id)).subtracting(incoming), change: LabelChange(remove: out)),
        ].filter { !$0.messageIDs.isEmpty })
        showUndo((threads.count == 1 ? "Email " : "\(threads.count) emails ") + (box == .spam ? "marked as not spam" : "restored"), for: id)
        openNext(at: position)
    }

    func setRead(_ read: Bool, _ threads: [MailThread]) {
        if read {
            change(threads, "marked as read", LabelChange(remove: [GmailLabel.unread]), to: \.messages)
        } else {
            // Like Gmail, only the newest message becomes unread, not the whole history.
            if let open = threads.first(where: { $0.id == openThread?.id }) {
                reading?.markWhenSeen.subtract(open.messages.map(\.id))
                reading?.keptUnread.formUnion(open.messages.map(\.id))
            }
            change(threads, "marked as unread", LabelChange(add: [GmailLabel.unread])) { (self.received($0).last ?? $0.messages.last).map { [$0] } ?? [] }
        }
    }

    func setImportant(_ important: Bool, _ threads: [MailThread]) {
        let change = important ? LabelChange(add: [GmailLabel.important]) : LabelChange(remove: [GmailLabel.important])
        self.change(threads, important ? "marked important" : "marked not important", change, to: received)
    }

    func toggleStar(_ thread: MailThread) {
        if thread.isStarred { change([thread], nil, LabelChange(remove: [GmailLabel.starred]), to: \.messages) }
        else { change([thread], nil, LabelChange(add: [GmailLabel.starred])) { $0.messages.last.map { [$0] } ?? [] } }
    }

    /// Moves mail to an inbox category, bringing it out of Bin or Spam if that's where it was.
    func move(_ threads: [MailThread], to mailbox: Mailbox) {
        guard let category = mailbox.category else { return }
        let others = Set(GmailLabel.categories).subtracting([category])
        change(threads, "moved to \(mailbox.title)", LabelChange(add: [GmailLabel.inbox, category], remove: others.union([GmailLabel.spam, GmailLabel.trash])), thenNext: true, to: received)
    }

    func addLabel(_ label: UserLabel, to threads: [MailThread]) { change(threads, "labelled \(label.name)", LabelChange(add: [label.id]), to: \.messages) }

    func reportSpam(_ threads: [MailThread]) {
        change(threads, "reported as spam", LabelChange(add: [GmailLabel.spam], remove: [GmailLabel.inbox]), thenNext: true, to: received)
    }

    /// Marks every unread message in the current view as read, including those not loaded yet.
    /// Several can wait their turn, such as one view after another.
    func markAllRead(before pressed: Date = .now) {
        guard activeSearch == nil else { return }
        enqueue(.markAllRead(mailbox, pressed: pressed), [])
    }

    private func change(_ targets: [MailThread], _ text: String?, _ change: LabelChange, thenNext: Bool = false, to messages: (MailThread) -> [MessageRef]) {
        guard !targets.isEmpty else { return }
        let affected = targets.flatMap(messages)
        // A star is its own small action, and shouldn't throw away what you were selecting.
        if text != nil { endSelecting() }
        // It may look right only because of an earlier change that could still fail.
        guard affected.contains(where: { !change.effective(on: $0.labels).isEmpty || !change.effective(on: confirmedLabels[$0.id] ?? $0.labels).isEmpty }) else {
            if text != nil { show(Toast(text: targets.allSatisfy(\.messages.isEmpty) ? "Drafts can't be changed here yet" : "Nothing to change")) }
            return
        }
        let count = targets.count
        let position = thenNext ? placeOfOpen(targets) : nil
        // Every one of them, even any that already look right: an earlier change that made them so could still fail.
        let id = enqueue(.change, [LabelEdit(messageIDs: Set(affected.map(\.id)), change: change)])
        if let text { showUndo((count == 1 ? "Email " : "\(count) emails ") + text, for: id) }
        openNext(at: position)
    }

    /// Where the open email is in the list, if it is the one being changed. After several at once there is no obvious
    /// next email, and opening one would mark it read.
    private func placeOfOpen(_ targets: [MailThread]) -> Int? {
        targets.count == 1 && targets[0].id == openThread?.id ? threads.firstIndex { $0.id == targets[0].id } : nil
    }

    private func openNext(at position: Int?) {
        if opensNext, settings.afterMoving == .next, openThread == nil, let position, !threads.isEmpty { open(threads[min(position, threads.count - 1)]) }
    }

    // MARK: Sending changes to Gmail

    @discardableResult
    private func enqueue(_ kind: Operation.Kind, _ steps: [LabelEdit], first: Bool = false) -> Int {
        nextOperationID += 1
        let operation = Operation(id: nextOperationID, kind: kind, steps: steps)
        if first { operations.insert(operation, at: 0) } else { operations.append(operation) }
        if case .change = kind { rememberMoved(steps) }
        if operation.isUndo { includeMoved() }
        rebuild()
        resume()
        return operation.id
    }

    /// Starts sending, or carries on after waiting for a connection or a new sign-in.
    private func resume() {
        guard runner == nil, !operations.isEmpty, !isStopped else { return }
        retry?.cancel()
        retry = nil
        runner = Task {
            // One at a time, in order, so nothing can overtake the change it depends on.
            while !Task.isCancelled, let next = operations.first, await run(next.id) {}
            guard !isStopped else { return }
            runner = nil
            waitingChanges = operations.count
            if !operations.isEmpty { waitAndRetry() }
        }
    }

    private func waitAndRetry() {
        retry = Task { [retryDelay] in
            try? await Task.sleep(for: retryDelay)
            if !Task.isCancelled, !needsSignIn { resume() }
        }
    }

    private func update(_ id: Int, _ work: (inout Operation) -> Void) {
        if let index = operations.firstIndex(where: { $0.id == id }) { work(&operations[index]) }
    }

    private func operation(_ id: Int) -> Operation? { operations.first { $0.id == id } }

    /// Sends one operation. Returns false if it has to wait.
    private func run(_ id: Int) async -> Bool {
        do {
            if let current = operation(id), !current.isCancelled, case .markAllRead(let box, let pressed) = current.kind, current.steps.isEmpty {
                let ids = Set(try await service.unreadMessageIDs(in: box, before: pressed))
                guard !isStopped else { return false }
                // Known to be unread, even if never loaded, so undo can restore them.
                for id in ids { confirmedLabels[id, default: []].insert(GmailLabel.unread) }
                update(id) { $0.steps = [LabelEdit(messageIDs: ids, change: LabelChange(remove: [GmailLabel.unread]))] }
            }
            for (number, step) in (operation(id)?.steps ?? []).enumerated() {
                while true {
                    guard let current = operation(id), !current.isCancelled else { return finishCancelled(id) }
                    let chunk: [String], edits: [LabelEdit]
                    if let earlier = current.uncertain, earlier.step == number {
                        (chunk, edits) = (earlier.ids, earlier.edits)
                    } else {
                        chunk = Array(step.messageIDs.subtracting(current.sent[number] ?? []).prefix(1000))
                        edits = LabelEdit.edits(for: chunk.map { MessageRef(id: $0, labels: confirmedLabels[$0] ?? []) }, step.change)
                    }
                    if chunk.isEmpty { break }
                    do {
                        try await service.modify(messageIDs: chunk, change: step.change)
                    } catch {
                        if (error as? MailError)?.mayHaveWorked == true { update(id) { $0.uncertain = (number, chunk, edits) } }
                        throw error
                    }
                    guard !isStopped else { return false }
                    update(id) {
                        $0.sent[number, default: []].formUnion(chunk)
                        $0.uncertain = nil
                    }
                    confirm(id, edits)
                }
            }
            return finish(id)
        } catch {
            guard !isStopped, !Self.isCancellation(error) else { return false }
            let mail = error as? MailError
            if mail?.needsSignIn == true { needsSignIn = true }
            if case .server = mail { update(id) { $0.serverErrors += 1 } }
            // Gmail may be back in a moment, but one bad change mustn't hold up the rest for ever.
            if mail?.isRefusal != true, (operation(id)?.serverErrors ?? 0) < 4 {
                if operation(id)?.isCancelled == true { return finishCancelled(id) }
                if waitingChanges == 0, mail?.needsSignIn != true { show(Toast(text: "Can't reach Gmail. Your changes will be sent when it's back.", undo: toast?.undo), for: toastOperation) }
                return false
            }
            // An earlier try may have gone through, so undoing still has to reverse it.
            if operation(id)?.isCancelled == true { return finishCancelled(id) }
            return finish(id, failure: error)
        }
    }

    /// Undone before Gmail answered. Anything that may have gone through is reversed too, which does no harm if it didn't.
    private func finishCancelled(_ id: Int) -> Bool {
        if let uncertain = operation(id)?.uncertain { confirm(id, uncertain.edits) }
        return finish(id)
    }

    /// Records what Gmail has just agreed to.
    private func confirm(_ id: Int, _ edits: [LabelEdit]) {
        confirmedCount += 1
        let unread = unreadDelta(edits)
        confirmed.append(Confirmed(number: confirmedCount, edits: edits, unread: unread))
        staleCounts.formUnion(unread.keys.filter { baseCounts[$0]?.count.hasMore == true })
        if confirmed.count > 500 {
            confirmed.removeFirst()
            let expired = baseCounts.filter { !remembersChanges(since: $0.value.asOf) }.keys
            staleCounts.formUnion(expired)
            for box in expired { baseCounts[box]?.asOf = confirmedCount; baseCounts[box]?.count = counts[box] ?? UnreadCount(value: 0) }
        }
        for edit in edits { for id in edit.messageIDs { confirmedLabels[id] = edit.change.applied(to: confirmedLabels[id] ?? []) } }
        for index in base.indices where base[index].thread.apply(edits) {
            base[index].isChanged = true
            base[index].shown = shown(base[index])
        }
        if openBase?.thread.apply(edits) == true { openBase?.isChanged = true }
        let changed = ids(edits)
        if !changed.isEmpty { for (key, item) in moved where item.thread.messages.contains(where: { changed.contains($0.id) }) { moved[key]?.lastChange = confirmedCount } }
        update(id) { $0.applied += edits }
        rebuild()
    }

    private func finish(_ id: Int, failure: (any Error)? = nil) -> Bool {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return true }
        let operation = operations.remove(at: index)
        applied[id] = operation.applied
        applied[id - 200] = nil
        let done = operation.applied.reduce(0) { $0 + $1.messageIDs.count }

        if operation.isCancelled {
            // Goes ahead of anything asked for since, so the latest request still wins.
            if done > 0 { enqueue(.undo, operation.applied.reversed().map(\.inverse), first: true) }
        } else if let failure {
            let reason = failure.localizedDescription
            let what = done > 0 && !operation.isUndo ? "Only \(done) messages were changed. "
                : operation.isUndo ? "Couldn't undo everything. " : operation.uncertain == nil ? "Nothing was changed. " : "Gmail didn't confirm that change. "
            showFailure(what + reason, of: id, canUndo: done > 0 && !operation.isUndo)
        } else if operation.isMarkAllRead, done > 0 {
            showUndo("\(done) marked as read", for: id)
        }
        waitingChanges = min(waitingChanges, operations.count)
        rebuild()
        // An undone conversation may have left the list since, so ask Gmail for it again.
        if failure != nil || operation.isUndo { startLoading() } else if operations.isEmpty { refreshCounts(operation.isMarkAllRead ? Set(Mailbox.main + [mailbox]) : []) }
        return true
    }

    private func showUndo(_ text: String, for id: Int) { show(Toast(text: text, undo: undoAction(for: id)), for: id) }

    private func undoAction(for id: Int) -> @MainActor () -> Void {
        { [weak self] in
            guard let self else { return }
            if self.operation(id) != nil {
                // Still on its way: hide it now, and reverse whatever got through when it finishes.
                self.update(id) { $0.isCancelled = true }
                self.includeMoved()
                self.rebuild()
                self.resume()
            } else if let edits = self.applied.removeValue(forKey: id), !edits.isEmpty {
                self.enqueue(.undo, edits.reversed().map(\.inverse))
            }
        }
    }

    /// Waits for emails being fetched ahead. Used by tests.
    func settleFetchingAhead() async { await prefetchTask?.value }

    /// Waits until nothing is loading, and everything is sent or waiting for a connection. Used by tests.
    func settle() async {
        var read: Task<Void, Never>?
        repeat {
            await accountTask?.value
            await runner?.value
            read = readTask
            await read?.value
            await loadTask?.value
            await moreTask?.value
            await countTask?.value
            await Task.yield()
            // Reading a conversation can start another read, if it changed meanwhile.
        } while runner != nil || isLoading || readTask != read
    }
}
