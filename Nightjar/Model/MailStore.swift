import Accessibility
import Foundation
import Observation

struct Toast: Identifiable {
    let id = UUID()
    let text: String
    var undo: (@MainActor () -> Void)?
    /// You have just seen it happen, so Undo is enough. VoiceOver still says the words.
    var isObvious = false
    /// Keeps a delayed result and its Undo tied to the change that produced it.
    fileprivate var operation: Int?
    /// When it came up. Kept here, because opening an email or folding draws it again, and that mustn't start its time over.
    fileprivate(set) var began = Date.now

    func timeLeft(of lasts: TimeInterval, at now: Date = .now) -> TimeInterval { min(max(began.addingTimeInterval(lasts).timeIntervalSince(now), 0), lasts) }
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
    /// Emails shown as they were designed, although dark mode would redraw them.
    var keepsColours: Set<String> = []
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

/// Someone's profile while it is open. It lives here for the same reason.
@MainActor @Observable
final class SenderProfile: Identifiable {
    let contact: MailContact
    /// As shown, with changes still on their way laid over them.
    fileprivate(set) var emails: [SenderEmail]?
    fileprivate(set) var errorText: String?
    /// As Gmail last confirmed them.
    @ObservationIgnored fileprivate var loaded: [SenderEmail]?

    fileprivate init(_ contact: MailContact) { self.contact = contact }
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
    /// The checkmark starts at zero and stays active if you untick the last row.
    @ObservationIgnored private var selectedWithCheckmark = false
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
            if oldValue, !isShowingSettings { naming = nil; markShownAsRead() }
            // Nothing should open over it.
            if isShowingSettings { received.cancel() }
        }
    }
    /// Whose profile is open, if anyone's. Nothing is marked read behind it.
    var sender: SenderProfile? {
        didSet {
            // Nothing should open over it.
            if sender != nil { received.cancel() }
            guard oldValue != nil, sender == nil else { return }
            senderTask?.cancel()
            naming = nil
            markShownAsRead()
        }
    }
    /// An email to write once the profile has gone, because two sheets can't change places at once.
    @ObservationIgnored private var nextDraft: Draft?
    @ObservationIgnored private var senderTask: Task<Void, Never>?
    /// The sender rules Gmail has. Nil until they have loaded.
    private(set) var rules: [SenderRule]?
    private(set) var rulesError: String?
    private(set) var isChangingRules = false
    @ObservationIgnored private var ruleTask: Task<Void, Never>?
    /// What was done to someone's rules along with moving their mail, for its Undo.
    @ObservationIgnored private var ruleChanges: [Int: RuleChange] = [:]
    /// A label being named, if any.
    var naming: LabelNaming?
    let settings: AppSettings
    var draft: Draft? {
        // The open conversation comes back into view, with anything that arrived while you were writing.
        didSet {
            if oldValue != nil, draft == nil {
                unfinished?.clear(for: address)
                markShownAsRead()
            }
            // Nothing should open over what you are writing.
            if draft != nil { received.cancel() }
        }
    }
    /// The last email that was sent or saved. It can stay on screen for a moment, but mustn't be kept again.
    @ObservationIgnored private var finishedDraft: UUID?
    @ObservationIgnored private let unfinished: UnfinishedEmail?
    /// Where changes are kept until Gmail has them, and whether those from last time have been read.
    @ObservationIgnored private let waiting: WaitingChanges?
    @ObservationIgnored private var hasFoundWaiting = false
    @ObservationIgnored private var keptReads: [WaitingRead] = []
    /// Files from the open email that are being fetched or shown.
    let received: ReceivedFiles
    /// Emails on screen now, whose contents are worth having ready.
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    /// People you have written to, offered as you type an address.
    private(set) var addressBook = AddressBook()
    @ObservationIgnored private var peopleTask: Task<Void, Never>?
    /// The next of your sent emails to look at, and how many more pages to read.
    @ObservationIgnored private var sentPages: (next: String?, left: Int) = (nil, 4)
    @ObservationIgnored private var closedAt: ContinuousClock.Instant?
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
    /// Whether an open email has the list beside it. What follows when it is archived or binned is chosen for each.
    @ObservationIgnored var isBesideList = false
    /// The email at the top of the screen when each view was last scrolled, or none if that was the top of the list.
    @ObservationIgnored var topEmails: [Mailbox: String] = [:]

    /// What you asked for, on its way to Gmail. It says how things should end up, not what differs right now,
    /// so it still means the same thing if an earlier change fails.
    fileprivate struct Operation {
        enum Kind { case change, undo, markAllRead(Mailbox, pressed: Date), moveSender(String, to: Mailbox, pressed: Date) }
        let id: Int
        let kind: Kind
        var steps: [LabelEdit]
        /// For marking everything read: the unread messages that were on the list, by conversation. They show as read while Gmail finds the rest.
        var expected: [String: Set<String>] = [:]
        /// Messages finished so far in each step, for carrying on after an interruption.
        var sent: [Int: Set<String>] = [:]
        var applied: [LabelEdit] = []
        /// Sent, but Gmail never answered, so it may have gone through. Kept exactly as first sent: by the next
        /// try Gmail may already show the result, and then there would seem to be nothing to undo.
        var uncertain: (step: Int, ids: [String], edits: [LabelEdit])?
        var isCancelled = false
        var serverErrors = 0
        var asked = Date.now
        /// From before the app was closed. There is no Undo for it any more, and nothing to say when it is done.
        var isRestored = false
        /// For marking everything read after the app was closed: what isn't to be marked again.
        var alreadyDone: Set<String> = []
        /// Gmail had something different from what is on screen.
        var needsReload = false
        /// For an Undo: which change it is for, and everything that change did.
        /// `also` is what an earlier Undo left alone for the sake of that change.
        var undoing: (id: Int, edits: [LabelEdit], also: [LabelEdit])?

        /// What to show while it is on its way.
        var pending: [LabelEdit] { steps.isEmpty && !expected.isEmpty ? [LabelEdit(messageIDs: expected.values.reduce(into: []) { $0.formUnion($1) }, change: LabelChange(remove: [GmailLabel.unread]))] : steps }
        var isMarkAllRead: Bool { if case .markAllRead = kind { true } else { false } }
        var isSenderMove: Bool { if case .moveSender = kind { true } else { false } }
        var isUndo: Bool { if case .undo = kind { true } else { false } }
    }

    private struct RuleChange {
        let contact: MailContact
        var made: SenderRule?
        var removed: [SenderRule] = []
        /// Every rule for them once it was done. If Gmail has others by the time it is undone, those stand.
        var after: Set<String> = []
        var isEmpty: Bool { made == nil && removed.isEmpty }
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
        /// When a change last decided whether it belongs in Primary. Gmail's search may not have noticed yet.
        var sortedAt: ContinuousClock.Instant?
    }

    private struct Confirmed { let number: Int, edits: [LabelEdit], unread: [Mailbox: Int], at = ContinuousClock.now }

    @ObservationIgnored private var service: any MailService
    @ObservationIgnored private let retryDelay: Duration
    /// How long Gmail's search is given to notice a change made here.
    @ObservationIgnored private let searchDelay: Duration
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
    /// Categories that Gmail shows in Primary, because their tabs are turned off there.
    @ObservationIgnored private var folded: Set<String> = []
    /// Whether each category's tab is turned off, for notifications. Only those Gmail could tell, and nil until it has.
    private(set) var tabs: [String: Bool]?
    /// Goes up each time a label is made or renamed, to spot a list of labels asked for before that.
    @ObservationIgnored private var labelChanges = 0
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
        didSet {
            if queuedChanges != operations.count { queuedChanges = operations.count }
            keepWaiting()
        }
    }
    /// Changes Gmail has confirmed, kept for a while because a reply requested earlier won't include them.
    @ObservationIgnored private var confirmed: [Confirmed] = []
    @ObservationIgnored private var confirmedCount = 0
    /// What each finished change really did, for its Undo.
    @ObservationIgnored private var applied: [Int: [LabelEdit]] = [:]
    /// What was asked for lately, whether or not it changed anything, so undoing something older leaves it alone.
    @ObservationIgnored private var asked: [Int: [LabelEdit]] = [:]
    /// Each Undo that has begun, so what it does can't change any more: which change it is for, and what that change did.
    @ObservationIgnored private var startedUndos: [Int: (id: Int, edits: [LabelEdit])] = [:]
    @ObservationIgnored private var nextOperationID = 0
    @ObservationIgnored private var nextPageToken: String? { didSet { nextPage = nextPageToken.map { "\(generation) \($0)" } } }
    /// Changes can fail in succession while an unrelated Undo is on screen.
    @ObservationIgnored private var laterToasts: [Toast] = []
    /// The runner pauses on one operation at a time. Drop its warning when it resumes.
    @ObservationIgnored private var connectionWarning: (operation: Int, id: UUID, previous: Toast?)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var moreTask: Task<Void, Never>?
    @ObservationIgnored private var countTask: Task<Void, Never>?
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var sendingDrafts: Set<UUID> = []

    init(service: any MailService, address: String = "", settings: AppSettings? = nil, retryDelay: Duration = .seconds(15), received: ReceivedFiles = ReceivedFiles(), searchDelay: Duration = .seconds(120), unfinished: UnfinishedEmail? = nil, waiting: WaitingChanges? = nil) {
        self.service = service
        self.unfinished = unfinished
        self.waiting = waiting
        self.searchDelay = searchDelay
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
    /// When "Select all" was tapped and the messages listed then, until something is chosen or left out by hand.
    private var selectedAll: (at: Date, messages: Set<String>)?
    var allSelected: Bool { !threads.isEmpty && selection.count == threads.count }
    var unread: UnreadCount? { counts[mailbox] }
    var selectedThreads: [MailThread] { threads.filter { selection.contains($0.id) } }

    /// Search results span the whole mailbox, so they follow the same rules as All mail.
    var scope: Mailbox { activeSearch == nil ? mailbox : .allMail }

    /// Your own labels on a conversation, in the order they are listed.
    func labelNames(on thread: MailThread) -> [String] { labels.filter { thread.has($0.id) }.map(\.name) }

    // MARK: Loading

    func start() async {
        findWaiting()
        // The email comes back before any mail has loaded, and even without a connection.
        if let unfinished, !address.isEmpty, var found = await unfinished.find(for: address), draft == nil, !isStopped {
            found.isRestored = true
            draft = found
        }
        await refresh()
    }

    /// Keeps what is being written, in case iOS closes the app. Nil when there is nothing worth keeping. Its place among
    /// other saves is settled at once, and the saving itself is the task.
    @discardableResult func keepUnfinished(_ draft: Draft?) -> Task<Void, Never>? {
        guard let unfinished, !address.isEmpty, !isStopped, let id = self.draft?.id, id != finishedDraft else { return nil }
        guard let draft else {
            unfinished.clear(for: address)
            return nil
        }
        let turn = unfinished.nextTurn(for: address)
        return Task { [address] in await unfinished.keep(draft, of: address, turn: turn) }
    }

    /// Sent or saved, so there is nothing to bring back, even if iOS closes the app before the page has gone.
    private func finished(_ draft: Draft) {
        finishedDraft = draft.id
        unfinished?.clear(for: address)
    }

    /// An email is being written or sent, or is about to be.
    var isWriting: Bool { draft != nil || nextDraft != nil || !sendingDrafts.isEmpty }

    /// What to say before going somewhere that would lose changes, if there are any.
    var lossWarning: String? { Self.lossWarning(unconfirmedChanges) }
    static func lossWarning(_ changes: Int) -> String? {
        guard changes > 0 else { return nil }
        return "Gmail hasn't confirmed \(changes == 1 ? "1 change, which" : "\(changes) changes, which") could be lost. To keep \(changes == 1 ? "it" : "them"), wait a moment first."
    }

    /// Gives changes on their way a moment to reach Gmail, before going to another account. Those waiting for a connection
    /// are tried once more.
    func finishChanges(within limit: Duration) async {
        if !needsSignIn { resume() }
        let end = ContinuousClock.now + limit
        // Once nothing is being sent, the rest can't go, and waiting longer won't help.
        while !isStopped, runner != nil || directChanges > 0, ContinuousClock.now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// Waits for anything on its way to Gmail. For when the app has left the screen.
    func finishSending() async {
        await runner?.value
        while !Task.isCancelled, !sendingDrafts.isEmpty || directChanges > 0 { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Finds the account's address and labels alongside the mail, not before it.
    private func loadAccount() {
        guard accountTask == nil else { return }
        accountTask = Task { [service] in
            do {
                async let labels: Void = loadLabels(), tabs = try? service.foldedCategories()
                if address.isEmpty { address = try await service.address() }
                if let tabs = await tabs, !isStopped {
                    // One with no email says nothing, so what was known about it stands.
                    let now = folded.subtracting(tabs.filter { !$0.value }.keys).union(tabs.filter(\.value).keys)
                    self.tabs = (self.tabs ?? [:]).merging(tabs) { $1 }
                    if now != folded {
                        folded = now
                        for index in base.indices { base[index].shown = shown(base[index]) }
                        rebuild()
                        // Counted by the old rule.
                        refreshCounts([.primary])
                    }
                }
                try await labels
                if photo == nil { photo = await service.photo() }
            } catch { report(error) }
            accountTask = nil
        }
    }

    private func loadLabels() async throws {
        while true {
            let before = labelChanges, found = try await service.labels()
            guard !isStopped else { return }
            // One made or renamed meanwhile may be missing from this answer.
            guard before == labelChanges else { continue }
            return labels = found
        }
    }

    /// Stops everything, when signing out or changing account. Changing account keeps what belongs to this one on the device.
    func stop(forgetting: Bool = true) {
        isStopped = true
        if forgetting {
            unfinished?.clear(for: address)
            waiting?.clear(for: address)
        }
        isShowingSettings = false
        sender = nil
        naming = nil
        generation += 1
        [accountTask, loadTask, moreTask, countTask, readTask, runner, retry, prefetchTask, checkTask, senderTask, ruleTask, peopleTask].forEach { $0?.cancel() }
        operations = []
        addressBook = AddressBook()
        received.stop()
    }

    func show(_ mailbox: Mailbox) {
        if mailbox == self.mailbox, activeSearch == nil, !isSearching {
            Task { await refresh() }
            return
        }
        saveView()
        // Away from where it happened, Undo has to say what it is for.
        toast?.isObvious = false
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
            if !labels.symmetricDifference(entry.thread.messages[index].labels).isDisjoint(with: mailbox.decidingLabels) { entry.isChanged = true }
            entry.thread.messages[index].labels = labels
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
            moved[entry.thread.id] = Moved(thread: entry.thread, lastChange: moved[entry.thread.id]?.lastChange ?? 0, sortedAt: moved[entry.thread.id]?.sortedAt)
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
        return moved.filter { $0.value.lastChange > asOf || mailbox.isFoundBySearch && isRecent($0.value.sortedAt) || $0.value.thread.messages.contains { waiting.contains($0.id) } }.mapValues(\.thread)
    }

    /// Puts conversations you moved into this list, in date order, if they belong here and it was loaded without them.
    private func includeMoved() {
        // Only Gmail can say what matches a search.
        guard activeSearch == nil, !mailbox.isKnownOnlyToGmail, mailbox != .drafts else { return }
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

    /// Mail that came into Primary a moment ago can be missing because search hasn't noticed, or because it has left again
    /// on another device. Only asking about it by itself can tell. If it has left, nothing vouches for it any more.
    private func askAboutMissing(from page: ThreadPage) async {
        guard activeSearch == nil, mailbox.isFoundBySearch else { return }
        let box = mailbox, listed = Set(page.threads.map(\.id)), waiting = ids(operations.flatMap(\.steps))
        let missing = moved.filter { id, item in
            isRecent(item.sortedAt) && !listed.contains(id) && !item.thread.messages.contains { waiting.contains($0.id) } && box.contains(upToDate(Entry(thread: item.thread)).thread, folded: folded)
        }
        for (id, item) in missing.sorted(by: { $0.value.thread.date > $1.value.thread.date }).prefix(5) {
            let messages: [MailMessage]
            do { messages = try await service.messages(in: id) } catch MailError.server(404) { messages = [] } catch { return }
            guard !Task.isCancelled else { return }
            let isHere = messages.contains { message in !message.isDraft && box.contains(MessageRef(id: message.id, labels: message.labels ?? []), folded: folded) }
            // Unless it was changed here again meanwhile.
            guard !isHere, let known = moved[id], known.sortedAt == item.sortedAt, known.lastChange == item.lastChange else { continue }
            guard ids(operations.flatMap(\.steps)).isDisjoint(with: known.thread.messages.map(\.id)) else { continue }
            moved[id]?.sortedAt = nil
            // What it had here no longer holds, or it would still be counted, and marked as read with the rest.
            let labels = Dictionary(messages.map { ($0.id, $0.labels ?? []) }) { first, _ in first }
            for message in known.thread.messages { confirmedLabels[message.id] = labels[message.id] ?? [] }
        }
    }

    /// Stops vouching for mail that Gmail's newer list says has gone, because it was moved somewhere else since.
    private func forgetMovedElsewhere(asOf: Int, page: ThreadPage, below newest: Date = .distantFuture) {
        guard activeSearch == nil, !mailbox.isKnownOnlyToGmail, !moved.isEmpty else { return }
        let listed = Set(page.threads.map(\.id)), waiting = ids(operations.flatMap(\.steps)), oldest = page.nextPageToken == nil ? .distantPast : page.threads.last?.date ?? .distantFuture
        for (id, item) in moved where item.lastChange <= asOf && !(mailbox.isFoundBySearch && isRecent(item.sortedAt)) && !listed.contains(id) && item.thread.date > oldest && item.thread.date < newest && !item.thread.messages.contains(where: { waiting.contains($0.id) }) {
            guard mailbox.contains(upToDate(Entry(thread: item.thread)).thread, folded: folded) else { continue }
            moved[id] = nil
            // It has gone from any list that holds only some of this one's mail. It may still belong in others, such as All mail.
            for (box, view) in savedViews where !box.isKnownOnlyToGmail && mailbox.covers(box) && view.base.contains(where: { $0.thread.id == id }) {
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
        toast?.isObvious = false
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
        findWaiting()
        resume()
        loadAccount()
        await startLoading().value
    }

    private func load(_ current: Int, quietly: Bool) async {
        let asOf = confirmedCount
        do {
            let page = try await firstPage { [weak self] threads in await self?.showFirst(threads, of: current, asOf: asOf) }
            await askAboutMissing(from: page)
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
        else if let last = new.last?.thread.id, let end = below.firstIndex(where: { $0.thread.id == last }) { below = below[(end + 1)...] }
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
            await askAboutMissing(from: page)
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
        let later = confirmed.filter { $0.number > asOf }.flatMap(\.edits), waiting = ids(operations.flatMap(\.steps)), box = scope
        // Its labels are right, but search may still be listing it here for the ones it had before.
        let unnoticed = box.isFoundBySearch ? confirmed.filter { isRecent($0.at) }.flatMap(\.edits) : []
        return threads.map { thread in
            var entry = Entry(thread: thread)
            _ = entry.thread.apply(later)
            entry.isChanged = Self.decide(later, thread, in: box) || Self.decide(unnoticed, thread, in: box)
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
                var count = try? await service.unreadCount(in: box)
                if let found = count, !found.hasMore, box.isFoundBySearch, !recentlySorted(for: box).isEmpty {
                    // Search counts some that have just left, and misses some that have just come. Which ones takes a list.
                    let ids = try? await service.unreadMessageIDs(in: box, before: .now)
                    count = ids.map { unreadNow(Set($0), in: box).count }.map { UnreadCount(value: min($0, 99), hasMore: $0 > 99) }
                }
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

    private var pendingEdits: [LabelEdit] { operations.filter { !$0.isCancelled }.flatMap(\.pending) }

    private func rebuild() {
        let edits = pendingEdits, affected = edits.reduce(into: Set<String>()) { $0.formUnion($1.messageIDs) }
        threads = affected.isEmpty ? base.compactMap(\.shown) : base.compactMap { entry in
            entry.thread.messages.contains { affected.contains($0.id) } ? visible(entry, edits, in: scope) : entry.shown
        }
        // By the time each row shows, which can be your own reply's. A draft shows the time of the email it answers.
        if mailbox != .drafts || activeSearch != nil { threads = Self.newestFirst(threads) }
        // A selection started with the checkmark stays open when its last email leaves the list,
        // or the next tap would open an email instead of choosing it. A previous Select all must
        // expire if every chosen row has disappeared.
        if isSelecting, !selection.isEmpty || threads.isEmpty {
            selection.formIntersection(threads.map(\.id))
            if selection.isEmpty, !selectedWithCheckmark || selectedAll != nil || threads.isEmpty { endSelecting() }
        }
        openThread = openBase.flatMap { visible($0, edits, in: openScope) }
        if openThread == nil, reading != nil { closeThread() }
        rebuildCounts()
        showSenderEmails()
    }

    /// Those from the same moment stay as they were.
    static func newestFirst(_ threads: [MailThread]) -> [MailThread] {
        guard zip(threads, threads.dropFirst()).contains(where: { $0.date < $1.date }) else { return threads }
        return threads.enumerated().sorted { ($0.element.date, $1.offset) > ($1.element.date, $0.offset) }.map(\.element)
    }

    private func shown(_ entry: Entry) -> MailThread? { visible(entry, [], in: scope) }

    /// A conversation stays listed after a read, star or label change, and leaves when it no longer belongs here.
    private func visible(_ entry: Entry, _ edits: [LabelEdit], in box: Mailbox) -> MailThread? {
        var thread = entry.thread
        _ = thread.apply(edits)
        if entry.isChanged || Self.decide(edits, thread, in: box), !box.contains(thread, folded: folded) { return nil }
        return box.scoped(thread)
    }

    /// Whether any of these edits can change if a conversation belongs in a view. Reading an email never does.
    private static func decide(_ edits: [LabelEdit], _ thread: MailThread, in box: Mailbox) -> Bool {
        edits.contains { edit in
            !edit.change.add.union(edit.change.remove).isDisjoint(with: box.decidingLabels) && thread.messages.contains { edit.messageIDs.contains($0.id) }
        }
    }

    private func isRecent(_ time: ContinuousClock.Instant?) -> Bool { time.map { .now - $0 < searchDelay } ?? false }

    /// Messages whose place in a view changed so recently that Gmail's search may not have noticed.
    private func recentlySorted(for box: Mailbox) -> Set<String> {
        guard box.isFoundBySearch else { return [] }
        return ids(confirmed.filter { isRecent($0.at) }.flatMap(\.edits).filter { !$0.change.add.union($0.change.remove).isDisjoint(with: box.decidingLabels) })
    }

    /// The unread messages Gmail found in a view, without any that have just left it, and with any that have just come.
    private func unreadNow(_ found: Set<String>, in box: Mailbox) -> Set<String> {
        let sorted = recentlySorted(for: box)
        return found.subtracting(sorted).union(sorted.filter { id in
            let labels = confirmedLabels[id] ?? []
            return (found.contains(id) || labels.contains(GmailLabel.unread)) && box.contains(MessageRef(id: id, labels: labels), folded: folded)
        })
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
            for box in baseCounts.keys where !box.isKnownOnlyToGmail {
                let was = before.has(GmailLabel.unread) && box.contains(before, folded: folded), isNow = after.has(GmailLabel.unread) && box.contains(after, folded: folded)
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
        if !threads.isEmpty, toast?.undo == nil, toast?.operation == nil { show(Toast(text: error.localizedDescription)) }
    }

    /// Carries on after signing in again to the same account.
    func signedInAgain(using service: any MailService) {
        self.service = service
        photo = nil
        needsSignIn = false
        errorText = nil
        // Whatever still asks with the old sign-in would be told that it has ended, and ask for another.
        let wasReading = readTask != nil && reading?.messages == nil, hadSender = sender?.emails == nil
        [accountTask, readTask, senderTask, countTask, prefetchTask].forEach { $0?.cancel() }
        accountTask = nil
        if sender != nil, sender?.errorText != nil || hadSender { loadSender() }
        if rulesError != nil || sender != nil { loadRules() }
        if wasReading || reading?.errorText != nil || reading?.failedBodies.isEmpty == false { loadMessages() }
        Task { await refresh() }
    }

    // MARK: Reading

    /// `box` is the view it is opened from, when that isn't the list on screen.
    /// `isFresh` if it has only just come from Gmail, so it may have an email the list doesn't know of.
    func open(_ thread: MailThread, in box: Mailbox? = nil, isFresh: Bool = false) {
        let box = box ?? scope
        if box == .drafts { return openDraft(thread) }
        // The same conversation can be open from another view, where its buttons are for other emails in it.
        guard reading?.threadID != thread.id || openScope != box else { return }
        leaveFiles()
        openBase = (isFresh ? nil : base.first { $0.thread.id == thread.id }) ?? Entry(thread: thread)
        openScope = box
        let thread = box.scoped(thread)
        openThread = thread
        let key = openScope == .drafts ? "drafts " + thread.id : thread.id, saved = readings[key]
        var isCurrent = false
        if let saved, let messages = saved.messages, openScope != .drafts {
            isCurrent = Set(messages.map(\.id)) == Set((openBase?.thread.messages ?? []).map(\.id))
            saved.isOutdated = Set(messages.map(\.id)) != Set((openBase?.thread.messages ?? []).map(\.id))
        }
        reading = saved ?? Reading(threadID: thread.id)
        // Images are allowed for one visit, not for good: loading them again would tell the sender again. This waits until
        // the next visit because the email is still on screen as it slides away, and would load again without them.
        reading?.imagesAllowed = []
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

    /// Opens a conversation from a notification, which may not be in the list on screen, or in any list yet.
    func openAlerted(_ id: String) async {
        guard draft == nil, nextDraft == nil else { return }
        isShowingSettings = false
        sender = nil
        do {
            guard let thread = try await service.thread(id), !isStopped, draft == nil, nextDraft == nil else { return }
            endSelecting()
            open(thread, in: scope == .primary || scope == .inbox ? scope : .primary, isFresh: true)
            await refresh()
        } catch { report(error) }
    }

    /// Fetches conversations before they are asked for, so opening one is instant. Never marks anything read.
    func prefetch(_ ids: [String]) {
        // Moving everything from a sender needs most of what Gmail allows.
        guard !needsSignIn, waitingChanges == 0, mailbox != .drafts, !operations.contains(where: { $0.isSenderMove || $0.isMarkAllRead }) else { return }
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
                    group.addTask { (id, (try? await service.messagesAhead(in: id)) ?? []) }
                }
                while let (id, messages) = await group.next(), !Task.isCancelled {
                    keep(messages.filter { !$0.isDraft }, for: id)
                    if !waiting.isEmpty, mayFetchAhead(), let next = waiting.popFirst() { group.addTask { (next, (try? await service.messagesAhead(in: next)) ?? []) } }
                }
            }
        }
    }

    /// Gmail allows 6,000 units a minute, and a whole conversation costs 120. This uses well under half, because what you
    /// ask for yourself comes first.
    static let mostFetchedAhead = 20

    private func mayFetchAhead() -> Bool {
        fetchedAhead.removeAll { $0 < .now - 60 }
        guard !Task.isCancelled, fetchedAhead.count < Self.mostFetchedAhead else { return false }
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
        guard !isLoading, moreTask == nil, !needsSignIn, operations.isEmpty || waitingChanges > 0 else { return resume() }
        // Changes that have to wait, which can be for a while, mustn't keep new mail from showing.
        resume()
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

    // MARK: Senders

    func showSender(_ contact: MailContact) {
        guard MailContact.isAddress(contact.address) else { return }
        sender = SenderProfile(contact)
        settings.finish(.sender)
        loadSender()
        loadRules()
    }

    func loadSender() {
        guard let sender else { return }
        sender.errorText = nil
        senderTask?.cancel()
        senderTask = Task { [service] in
            do {
                while true {
                    let asOf = confirmedCount, found = try await service.recentEmails(from: sender.contact.address)
                    guard !Task.isCancelled, self.sender === sender else { return }
                    guard remembersChanges(since: asOf) else { continue }
                    sender.loaded = found.map { email in
                        var email = email
                        email.thread = entries([email.thread], asOf: asOf)[0].thread
                        return email
                    }
                    return showSenderEmails()
                }
            } catch {
                guard !Self.isCancellation(error), !Task.isCancelled, self.sender === sender else { return }
                if (error as? MailError)?.needsSignIn == true { needsSignIn = true }
                sender.errorText = error.localizedDescription
            }
        }
    }

    private func showSenderEmails() {
        guard let sender, let loaded = sender.loaded else { return }
        let edits = pendingEdits
        sender.emails = loaded.map { email in
            var email = email
            _ = email.thread.apply(edits)
            return email
        }.filter { $0.labels.isDisjoint(with: [GmailLabel.spam, GmailLabel.trash]) }
    }

    /// Opens one of a sender's recent emails. It can be anywhere, so it follows the rules of All mail, not of the list.
    func open(_ email: SenderEmail) {
        guard let thread = sender?.loaded?.first(where: { $0.id == email.id })?.thread else { return }
        endSelecting()
        open(thread, in: .allMail)
        reading?.expanded.insert(email.id)
        sender = nil
        retryBodies()
    }

    func composeToSender() {
        guard let sender else { return }
        nextDraft = Draft(to: sender.contact.address).signed(settings.signatureToAdd)
        self.sender = nil
    }

    /// The profile has finished closing.
    func leftSender() {
        guard let next = nextDraft else { return }
        nextDraft = nil
        draft = next
    }

    // MARK: Sender rules

    /// Whether rules can be used without asking Google for more first.
    var canSetRules: Bool { !service.asksBeforeRules || settings.allowsRules }

    func rules(for address: String) -> [SenderRule] { rules?.filter { $0.isFor(address) } ?? [] }

    /// Where a rule sends email, in words.
    func place(of rule: SenderRule) -> String {
        if case .label(let id) = rule.box, !labels.contains(where: { $0.id == id }) { return "A label that has been deleted" }
        let name = title(of: rule.box)
        // The other way round was made in Gmail.
        return rule.skipsInbox == (rule.box.category == nil) ? name : rule.skipsInbox ? "\(name), out of the inbox" : "\(name), and kept in the inbox"
    }

    /// Whether these are emails you sent. Rules and moving are for other people's.
    func isOwn(_ profile: SenderProfile) -> Bool { isOwn(profile.contact) || profile.emails?.contains { $0.labels.contains(GmailLabel.sent) } == true }
    private func isOwn(_ contact: MailContact) -> Bool { address.isEmpty || contact.isAt(address) }

    /// One thing at a time, so an answer can't be older than a change made after it.
    /// `counts` is for changes not counted elsewhere, from when they are asked for, so signing out can warn about them.
    @discardableResult private func inTurn(counts: Bool = false, _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        if counts { directChanges += 1 }
        let task = Task { [earlier = ruleTask] in
            await earlier?.value
            if !isStopped { await work() }
            if counts { directChanges -= 1 }
        }
        ruleTask = task
        return task
    }

    func loadRules() {
        guard canSetRules else { return }
        rulesError = nil
        inTurn { await self.fetchRules() }
    }

    /// The rules for someone once they are known, such as just after Google allowed them.
    func knownRules(for address: String) async -> [SenderRule] {
        if rules == nil {
            loadRules()
            await ruleTask?.value
        }
        return rules(for: address)
    }

    private func fetchRules() async {
        do {
            rules = try await service.rules().sorted { $0.address.localizedStandardCompare($1.address) == .orderedAscending }
            rulesError = nil
        } catch { rulesError = ruleProblem(error) }
    }

    private func ruleProblem(_ error: any Error) -> String {
        // Taken away in the Google Account, so the next use asks for it again.
        if error as? MailError == .rulesNotAllowed { settings.allowsRules = false }
        if (error as? MailError)?.needsSignIn == true { needsSignIn = true }
        return error.localizedDescription
    }

    /// Sends someone's new emails somewhere from now on, and the ones already here too if asked. `old` is the rule this
    /// takes the place of, if there is one. Returns what went wrong, if anything.
    func setRule(for contact: MailContact, to box: Mailbox, replacing old: SenderRule? = nil, movingExisting: Bool, pressed: Date = .now) async -> String? {
        guard !isOwn(contact), let rule = SenderRule(from: contact.address, to: box) else { return MailError.ruleRefused.errorDescription }
        return await changeRules(for: contact, from: old, to: rule) { [self] change in
            if movingExisting { move(from: contact, to: box, with: change, pressed: pressed) }
            else { showRuleUndo("New emails from \(contact.name) will go to \(title(of: box))", for: change) }
        }
    }

    func remove(_ rule: SenderRule, for contact: MailContact) async -> String? {
        await changeRules(for: contact, from: rule, to: nil) { [self] change in showRuleUndo("Rule removed", for: change) }
    }

    private func showRuleUndo(_ text: String, for change: RuleChange) {
        var toast = Toast(text: text)
        if !change.isEmpty { toast.undo = { [weak self] in self?.undoRule(change, movedMail: false) } }
        show(toast)
    }

    private func changeRules(for contact: MailContact, from old: SenderRule?, to rule: SenderRule?, then: @escaping @MainActor (RuleChange) -> Void) async -> String? {
        guard !isChangingRules else { return "Another rule is still being saved. Try again in a moment." }
        isChangingRules = true
        directChanges += 1
        defer { directChanges -= 1 }
        var problem: String?
        await inTurn { [self] in
            var change = RuleChange(contact: contact)
            do {
                // Asked again every time, because rules can be changed in Gmail too.
                let before = try await service.rules().filter { $0.isFor(contact.address) }, kept = rule.flatMap { rule in before.first { $0.does(rule) } }
                // Only the one that was chosen is ever replaced or removed. Any other was never shown, or has changed.
                if let old { guard before.contains(old) else { throw MailError.ruleChanged } }
                else { guard before.isEmpty || kept != nil else { throw MailError.ruleChanged } }
                if let rule, kept == nil { change.made = try await service.createRule(rule) }
                // Gmail can't change a filter. The old one goes only once the new one is there, so there is always one.
                if let old, old.id != kept?.id {
                    try await service.deleteRule(old.id)
                    change.removed.append(old)
                }
                change.after = Set(before.map(\.id)).union([change.made?.id].compactMap(\.self)).subtracting(change.removed.map(\.id))
                await fetchRules()
                then(change)
            } catch {
                let reason = ruleProblem(error)
                problem = change.made == nil ? reason : "The new rule is on, but the old one is still there too. \(reason)"
                if canSetRules { await fetchRules() }
            }
        }.value
        isChangingRules = false
        return problem
    }

    /// Puts someone's rules back as they were before a change.
    private func undoRule(_ change: RuleChange, movedMail: Bool) {
        let name = change.contact.name
        inTurn(counts: true) { [self] in
            isChangingRules = true
            defer { isChangingRules = false }
            do {
                let now = try await service.rules().filter { $0.isFor(change.contact.address) }
                // Changed again since, here or in Gmail, so that stands.
                guard Set(now.map(\.id)) == change.after else {
                    await fetchRules()
                    return tell("The rule for \(name) has changed since, so it stays" + (movedMail ? ". Their emails are moving back" : ""))
                }
                for old in change.removed where !now.contains(where: { $0.does(old) }) { _ = try await service.createRule(old) }
                if let made = change.made { try await service.deleteRule(made.id) }
                await fetchRules()
                tell(change.removed.isEmpty ? "The rule for \(name) is removed" + (movedMail ? ", and their emails are moving back" : "")
                    : "New emails from \(name) go to \(change.removed.map(place).formatted()) again" + (movedMail ? ", and the others are moving back" : ""))
            } catch {
                tell((movedMail ? "Their emails are moving back, but the rule is still on. " : "The rule couldn't be put back. ") + ruleProblem(error))
                if canSetRules { await fetchRules() }
            }
        }
    }

    /// Moves every email from someone, once, without a rule.
    func moveAll(from contact: MailContact, to box: Mailbox) { move(from: contact, to: box, with: RuleChange(contact: contact), pressed: .now) }

    private func move(from contact: MailContact, to box: Mailbox, with change: RuleChange, pressed: Date) {
        guard !isOwn(contact), MailContact.isAddress(contact.address), box.move != nil else { return }
        let id = enqueue(.moveSender(contact.address, to: box, pressed: pressed), [])
        if !change.isEmpty { ruleChanges[id] = change }
        showUndo("Moving emails from \(contact.name) to \(title(of: box))…", for: id)
    }

    /// Finds the emails to move, and what each is labelled now, so Undo can put every one back exactly.
    private func findMoves(_ id: Int, from address: String, to box: Mailbox, pressed: Date) async throws {
        guard let change = box.move else { return }
        let known = change.add.union(change.remove).union([GmailLabel.inbox, GmailLabel.unread])
        // Nothing should be fetched ahead meanwhile. This needs most of what Gmail allows.
        prefetchTask?.cancel()
        let found = try await service.messages(from: address, before: pressed, inInbox: box.category != nil, knowing: known)
        guard !isStopped else { return }
        for message in found { confirmedLabels[message.id] = (confirmedLabels[message.id] ?? []).subtracting(known).union(message.labels.intersection(known)) }
        let steps = [LabelEdit(messageIDs: Set(found.map(\.id)), change: change)]
        update(id) { $0.steps = steps }
        noteAsked(steps, by: id)
        rememberMoved(steps)
        includeMoved()
        rebuild()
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
        // Changing view closes whatever is open, which is often nothing.
        if openThread != nil { closedAt = .now }
        openBase = nil
        openThread = nil
        reading = nil
    }

    /// Whether an email was closed a moment ago. Swiping back twice would otherwise mark one in the list as read.
    var hasJustClosed: Bool { closedAt.map { .now - $0 < .seconds(0.8) } ?? false }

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

    /// Marks as read only emails you can see: opened out, fully loaded, and not hidden while you're writing, selecting others, looking at a file, in Settings or on a profile.
    private func markShownAsRead() {
        guard isInFront, !isStopped, !isSelecting, !isShowingSettings, sender == nil, draft == nil, nextDraft == nil, received.shown == nil, let reading, let messages = reading.messages, let openThread else { return }
        let seen = Set(messages.filter { $0.unfinished == nil && reading.expanded.contains($0.id) }.map(\.id)).intersection(reading.markWhenSeen)
        let unread = openThread.messages.filter { $0.has(GmailLabel.unread) && seen.contains($0.id) }
        reading.markWhenSeen.subtract(seen)
        // Still counted as seen, so turning the setting back on doesn't mark what you left unread.
        guard reading.marksRead, settings.marksReadWhenOpened else { return }
        if !unread.isEmpty { enqueue(.change, [LabelEdit(messageIDs: Set(unread.map(\.id)), change: LabelChange(remove: [GmailLabel.unread]))]) }
    }

    /// Whether an email's images load without asking. Never for one in Spam or Bin, even inside another conversation.
    func loadsImagesUnasked(in message: MailMessage) -> Bool {
        // Either can be the older one, so both have to agree, and there has to be at least one.
        let known = [confirmedLabels[message.id], message.labels].compactMap(\.self)
        guard isOutsideSpamAndBin(known) else { return false }
        if settings.trustsImages(from: message.from.address) { return true }
        switch settings.images {
        case .ask: return false
        case .always: return true
        case .important:
            // As in Primary, but an email that has been archived since is still one that came there.
            let elsewhere = GmailLabel.otherCategories.subtracting((tabs ?? [:]).filter(\.value).keys)
            return known.allSatisfy { $0.contains(GmailLabel.important) || $0.isDisjoint(with: elsewhere) }
        }
    }

    private func isOutsideSpamAndBin(_ known: [Set<String>]) -> Bool {
        !openScope.includesSpamAndBin && !known.isEmpty && known.allSatisfy { $0.isDisjoint(with: [GmailLabel.spam, GmailLabel.trash]) }
    }

    /// Someone asked for this email's images. That is for its sender from now on, except in Spam or Bin, where it is only for
    /// this one.
    func loadImages(in message: MailMessage) {
        reading?.imagesAllowed.insert(message.id)
        guard isOutsideSpamAndBin([confirmedLabels[message.id], message.labels].compactMap(\.self)), MailContact.isAddress(message.from.address), !settings.trustsImages(from: message.from.address) else { return }
        settings.trustImages(from: message.from.address)
        if toast?.undo == nil { show(Toast(text: "Images from \(message.from.name) will load from now on")) }
    }

    // MARK: Messages in passing

    private func show(_ new: Toast) { toast = new }

    /// Takes a message away, and shows any that was waiting behind it.
    func dismissToast(_ id: UUID) {
        guard toast?.id == id else { return }
        toast = laterToasts.isEmpty ? nil : laterToasts.removeFirst()
        // It has only been waiting until now.
        toast?.began = .now
    }

    private func tell(_ text: String) { tell(Toast(text: text)) }

    /// A result can replace its own progress message. Other results get their turn in order.
    private func tell(_ new: Toast) {
        if let current = toast, current.undo != nil || current.operation != nil,
           new.operation == nil || new.operation != current.operation {
            toast?.isObvious = false
            laterToasts.append(new)
        } else { show(new) }
    }

    private func showConnectionWarning(for id: Int) {
        let previous = toast?.operation == id ? toast : nil
        let keepOpen = operations.contains { $0.waitingRead(except: []) == nil }
        let text = "Can't reach Gmail. Your changes will be sent when it's back." + (keepOpen ? " Keep \(AppIdentity.name) open until then." : "")
        let warning = Toast(text: text, undo: previous?.undo, operation: id)
        connectionWarning = (id, warning.id, previous)
        tell(warning)
    }

    private func clearConnectionWarning(for id: Int) {
        guard let warning = connectionWarning, warning.operation == id else { return }
        connectionWarning = nil
        if toast?.id == warning.id {
            if let original = warning.previous { toast = original }
            else { dismissToast(warning.id) }
        } else { laterToasts.removeAll { $0.id == warning.id } }
    }

    // MARK: Writing

    /// Looks at who your latest 100 emails went to, once, the first time you write one. If it is cut off, the next one carries on.
    func loadAddresses() {
        guard !isStopped, peopleTask == nil, sentPages.left > 0 else { return }
        peopleTask = Task { [service] in
            defer { peopleTask = nil }
            // Only a convenience, so a problem isn't worth a message. Typing a whole address always works.
            while sentPages.left > 0, let page = try? await service.sentEmails(pageToken: sentPages.next) {
                guard !Task.isCancelled else { return }
                page.emails.forEach { addressBook.add($0) }
                sentPages = (page.next, page.next == nil ? 0 : sentPages.left - 1)
            }
        }
    }

    func compose() { draft = Draft().signed(settings.signatureToAdd) }

    /// The newest email here that belongs to the list it was opened from. In Bin, that is the newest one in the bin,
    /// not a later reply from someone else that is still in the inbox. Nil while a newer one is loading.
    var replyTarget: MailMessage? {
        guard let reading, let openThread else { return nil }
        return replyTarget(in: openThread, reading)
    }

    func replyTarget(in thread: MailThread, _ reading: Reading) -> MailMessage? {
        guard !reading.isOutdated else { return nil }
        let here = Set(thread.messages.map(\.id))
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
        directChanges += 1
        defer { directChanges -= 1 }
        do { try await service.save(draft) } catch {
            if (error as? MailError)?.needsSignIn == true { needsSignIn = true }
            throw error
        }
        finished(draft)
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
        finished(draft)
        addressBook.add(SentEmail(people: [draft.to, draft.cc, draft.bcc].flatMap(draft.recipients).map { MailContact(name: $0, address: $0) }, date: .now))
        show(Toast(text: "Email sent"))
        if draft.threadID != nil, draft.threadID == reading?.threadID { loadMessages() }
        Task { await refresh() }
    }

    // MARK: Labels

    /// What a view is called. A label's name can change, so it is kept only in `labels`.
    func title(of box: Mailbox) -> String {
        guard case .label(let id) = box else { return box.title }
        return labels.first { $0.id == id }?.name ?? box.title
    }

    /// Carries on even if the card is closed, so what Gmail did always shows here.
    func createLabel(_ typed: String) async throws -> UserLabel {
        let name = try UserLabel.name(from: typed, among: labels)
        directChanges += 1
        return try await Task { [service] in
            defer { directChanges -= 1 }
            do {
                let made = try await service.createLabel(name)
                took(made)
                return made
            } catch {
                // It may exist all the same, if only the answer was lost.
                if let made = try await found(after: error, where: { $0.isNamed(name) }) { return made }
                throw error
            }
        }.value
    }

    /// Renames a label, and any inside it, as Gmail's own website does.
    func rename(_ label: UserLabel, to typed: String) async throws {
        // By now it may have a new name, or have gone.
        guard let label = labels.first(where: { $0.id == label.id }) else { throw LabelProblem.gone }
        let steps = try label.renamed(to: typed, among: labels)
        directChanges += 1
        try await Task { [service] in
            defer { directChanges -= 1 }
            for (done, step) in steps.enumerated() {
                do { took(try await service.renameLabel(step.id, to: step.name)) } catch {
                    if try await found(after: error, where: { $0 == step }) != nil { continue }
                    if done > 0 { throw LabelProblem.halfRenamed(error.localizedDescription) }
                    throw error
                }
            }
        }.value
    }

    private func took(_ label: UserLabel) {
        guard !isStopped else { return }
        labelChanges += 1
        labels = UserLabel.sorted(labels.filter { $0.id != label.id } + [label])
    }

    /// After a failure, asks Gmail what labels there are now, and finds one that shows the change went through.
    private func found(after error: any Error, where isIt: (UserLabel) -> Bool) async throws -> UserLabel? {
        guard !isStopped else { return nil }
        if (error as? MailError)?.needsSignIn == true { needsSignIn = true }
        guard (try? await loadLabels()) != nil, (error as? MailError)?.mayHaveWorked == true else { return nil }
        return labels.first(where: isIt)
    }

    // MARK: Selecting

    /// The checkmark enters selection without choosing any of the messages.
    func beginSelecting() {
        guard scope != .drafts, !threads.isEmpty, !isSelecting else { return }
        selectedWithCheckmark = true
        isSelecting = true
        settings.finish(.select)
    }

    func toggleSelection(_ thread: MailThread) {
        // Gmail doesn't allow changes to several drafts at once.
        guard scope != .drafts else { return }
        selectedAll = nil
        if selection.remove(thread.id) == nil { selection.insert(thread.id) }
        isSelecting = selectedWithCheckmark || !selection.isEmpty
        settings.finish(.select)
    }

    func toggleSelectAll() {
        selectedAll = allSelected ? nil : (.now, Set(threads.flatMap(\.messages).map(\.id)))
        selection = allSelected ? [] : Set(threads.map(\.id))
    }

    /// "Select all" means the whole list as it was then, including unread mail further down that hasn't loaded yet or
    /// has loaded since. Choosing every email on screen by hand means only those.
    private var selectsWholeList: Bool { selectedAll != nil && isSelecting && activeSearch == nil && (listHasMore || isIncomplete || !allSelected) }

    /// What to call marking the selected emails read. Nil if there is nothing unread among them.
    var markReadTitle: String? {
        guard isSelecting, !selection.isEmpty, scope != .drafts, selectedThreads.contains(where: { $0.messages.contains { $0.has(GmailLabel.unread) && selectedAll?.messages.contains($0.id) != false } }) || (selectsWholeList && (unread?.value ?? 0) > 0) else { return nil }
        return selection.count == 1 && !selectsWholeList ? "Mark as read" : "Mark all as read"
    }

    func markSelectedRead() {
        guard isSelecting, !selection.isEmpty else { return }
        guard let selectedAll else { setRead(true, selectedThreads); return }
        // A reply that came after "Select all" stays unread, whichever way this goes.
        guard selectsWholeList else { setRead(true, selectedThreads, only: selectedAll.messages); return }
        endSelecting()
        markAllRead(before: selectedAll.at, among: selectedAll.messages)
    }

    func endSelecting() {
        selectedWithCheckmark = false
        isSelecting = false
        selection = []
        selectedAll = nil
    }

    // MARK: Actions

    /// Emails that came to you, leaving out your own replies in the same conversation.
    private func received(_ thread: MailThread) -> [MessageRef] { thread.messages.filter { !$0.has(GmailLabel.sent) || $0.has(GmailLabel.inbox) } }

    /// What More can offer for these, besides labels.
    enum Sorting: Hashable { case category, importance, spam }
    func sorting(_ threads: [MailThread], in box: Mailbox) -> Set<Sorting> {
        guard hasReceived(threads) else { return [] }
        return box == .spam || box == .bin ? [.category, .importance] : [.category, .importance, .spam]
    }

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
        showUndo((threads.count == 1 ? "Email " : "\(threads.count) emails ") + (box == .spam ? "marked as not spam" : "restored"), for: id, isObvious: true)
        openNext(at: position)
    }

    /// Read changes update the rows. Return the exact inverse separately so they never replace an unrelated Undo.
    @discardableResult
    func setRead(_ read: Bool, _ threads: [MailThread], only messages: Set<String>? = nil) -> (@MainActor () -> Void)? {
        if read {
            return change(threads, "marked as read", .read, offersUndo: false) { $0.messages.filter { messages?.contains($0.id) != false } }
        } else {
            // Like Gmail, only the newest message becomes unread, not the whole history.
            if let open = threads.first(where: { $0.id == openThread?.id }) {
                reading?.markWhenSeen.subtract(open.messages.map(\.id))
                reading?.keptUnread.formUnion(open.messages.map(\.id))
            }
            return change(threads, "marked as unread", LabelChange(add: [GmailLabel.unread]), offersUndo: false) { (self.received($0).last ?? $0.messages.last).map { [$0] } ?? [] }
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
        change(threads, "moved to \(title(of: mailbox))", LabelChange(add: [GmailLabel.inbox, category], remove: others.union([GmailLabel.spam, GmailLabel.trash])), thenNext: true, to: received)
    }

    /// Puts mail under a label and out of the inbox, Spam or Bin, and out of the label it is being looked at in.
    func move(_ threads: [MailThread], to label: UserLabel, from box: Mailbox) {
        var out: Set = [GmailLabel.inbox, GmailLabel.spam, GmailLabel.trash]
        if case .label(let id) = box, id != label.id { out.insert(id) }
        change(threads, "moved to \(label.name)", LabelChange(add: [label.id], remove: out), thenNext: true, to: \.messages)
    }

    func addLabel(_ label: UserLabel, to threads: [MailThread]) { change(threads, "labelled \(label.name)", LabelChange(add: [label.id]), to: \.messages) }

    /// Whether every one of them has it, so choosing it again takes it off.
    func allHave(_ label: UserLabel, _ threads: [MailThread]) -> Bool { !threads.isEmpty && threads.allSatisfy { $0.has(label.id) } }

    func toggleLabel(_ label: UserLabel, on threads: [MailThread]) {
        guard allHave(label, threads) else { return addLabel(label, to: threads) }
        change(threads, "removed from \(label.name)", LabelChange(remove: [label.id]), thenNext: true, to: \.messages)
    }

    func reportSpam(_ threads: [MailThread]) {
        change(threads, "reported as spam", LabelChange(add: [GmailLabel.spam], remove: [GmailLabel.inbox]), thenNext: true, to: received)
    }

    /// Marks every unread message in the current view as read, including those not loaded yet.
    /// Several can wait their turn, such as one view after another.
    @discardableResult
    func markAllRead(before pressed: Date = .now, among listed: Set<String>? = nil) -> (@MainActor () -> Void)? {
        guard activeSearch == nil else { return nil }
        // What the person asked for comes before what they might open next.
        prefetchTask?.cancel()
        let unread = threads.map { thread in (thread.id, Set(thread.messages.filter { $0.has(GmailLabel.unread) && listed?.contains($0.id) != false && mailbox.contains($0, folded: folded) }.map(\.id))) }
        let id = enqueue(.markAllRead(mailbox, pressed: pressed), [], expecting: Dictionary(unread.filter { !$0.1.isEmpty }) { first, _ in first })
        return undoAction(for: id)
    }

    @discardableResult
    private func change(_ targets: [MailThread], _ text: String?, _ change: LabelChange, thenNext: Bool = false, offersUndo: Bool = true, to messages: (MailThread) -> [MessageRef]) -> (@MainActor () -> Void)? {
        guard !targets.isEmpty else { return nil }
        let affected = targets.flatMap(messages)
        // A star is its own small action, and shouldn't throw away what you were selecting.
        if text != nil { endSelecting() }
        // It may look right only because of an earlier change that could still fail.
        guard affected.contains(where: { !change.effective(on: $0.labels).isEmpty || !change.effective(on: confirmedLabels[$0.id] ?? $0.labels).isEmpty }) else {
            if text != nil {
                if targets.allSatisfy(\.messages.isEmpty) { tell("Drafts can't be changed here yet") }
                else if offersUndo { tell("Nothing to change") }
            }
            return nil
        }
        let count = targets.count
        let position = thenNext ? placeOfOpen(targets) : nil
        // Every one of them, even any that already look right: an earlier change that made them so could still fail.
        let id = enqueue(.change, [LabelEdit(messageIDs: Set(affected.map(\.id)), change: change)])
        if let text {
            let text = (count == 1 ? "Email " : "\(count) emails ") + text
            if offersUndo { showUndo(text, for: id, isObvious: true) } else { AccessibilityNotification.Announcement(text).post() }
        }
        openNext(at: position)
        return undoAction(for: id)
    }

    /// Where the open email is in the list, if it is the one being changed. After several at once there is no obvious
    /// next email, and opening one would mark it read.
    private func placeOfOpen(_ targets: [MailThread]) -> Int? {
        targets.count == 1 && targets[0].id == openThread?.id ? threads.firstIndex { $0.id == targets[0].id } : nil
    }

    private func openNext(at position: Int?) {
        if (isBesideList ? settings.afterMoving : settings.afterMovingAlone) == .next, openThread == nil, let position, !threads.isEmpty { open(threads[min(position, threads.count - 1)]) }
    }

    // MARK: Sending changes to Gmail

    @discardableResult
    private func enqueue(_ kind: Operation.Kind, _ steps: [LabelEdit], first: Bool = false, expecting expected: [String: Set<String>] = [:], undoing: (id: Int, edits: [LabelEdit], also: [LabelEdit])? = nil) -> Int {
        nextOperationID += 1
        let operation = Operation(id: nextOperationID, kind: kind, steps: steps, expected: expected, undoing: undoing)
        if first { operations.insert(operation, at: 0) } else { operations.append(operation) }
        if case .change = kind {
            rememberMoved(steps)
            asked[operation.id] = steps
            asked[operation.id - 200] = nil
        }
        if operation.isUndo { includeMoved() }
        rebuild()
        resume()
        return operation.id
    }

    // MARK: Marking as read while the app is closed

    /// Keeps whatever is still being marked as read. This happens at once, so closing the app a moment later is no problem.
    private func keepWaiting() {
        // Before those from last time have been read, saving would replace them.
        guard let waiting, hasFoundWaiting, !isStopped else { return }
        var unreadSince: Set<String> = [], reads: [WaitingRead] = []
        for operation in operations.reversed() where !operation.isCancelled {
            if let read = operation.waitingRead(except: unreadSince) { reads.insert(read, at: 0) }
            for step in operation.steps where step.change.add.contains(GmailLabel.unread) { unreadSince.formUnion(step.messageIDs) }
        }
        guard reads != keptReads else { return }
        keptReads = reads
        waiting.keep(reads, of: address)
    }

    /// Takes up what was still being marked as read when the app closed, ahead of anything asked for since.
    private func findWaiting() {
        guard let waiting, !hasFoundWaiting, !address.isEmpty, let found = waiting.find(for: address) else { return }
        hasFoundWaiting = true
        operations.insert(contentsOf: found.enumerated().map { Operation($1, id: $0 - found.count) }, at: 0)
        // What is left of it, if anything, is too old or can't be understood.
        guard !found.isEmpty else { return waiting.clear(for: address) }
        rebuild()
        resume()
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
                var ids = Set(try await service.unreadMessageIDs(in: box, before: pressed))
                let found = ids
                ids = unreadNow(ids, in: box)
                // Gmail's search can miss one that has only just come. It may as well have been read or moved somewhere else, so
                // each is looked up. There are hardly ever more than one or two.
                var doubtful = box.isKnownOnlyToGmail ? [:] : current.expected.mapValues { $0.subtracting(ids) }.filter { !$0.value.isEmpty }
                // More than that weren't missed. They have been dealt with somewhere else, and the list has to catch up.
                if doubtful.count > 25 {
                    doubtful = Dictionary(uniqueKeysWithValues: Array(doubtful.prefix(25)))
                    update(id) { $0.needsReload = true }
                }
                // Those just moved in here are looked up as well. If there are many, the rest are taken to be where they were put.
                for (thread, item) in moved where doubtful.count < 50 {
                    let messages = ids.subtracting(found).intersection(item.thread.messages.map(\.id))
                    if !messages.isEmpty { doubtful[thread, default: []].formUnion(messages) }
                }
                for (thread, messages) in doubtful {
                    var still: Set<String> = []
                    do {
                        still = Set((try await service.thread(thread)?.messages ?? []).filter { messages.contains($0.id) && $0.has(GmailLabel.unread) && box.contains($0, folded: folded) }.map(\.id))
                    // One that can't be loaded mustn't stop all the others.
                    } catch let error as MailError where !error.needsSignIn && error != .busy && error != .offline {}
                    ids = ids.subtracting(messages).union(still)
                    if still != messages { update(id) { $0.needsReload = true } }
                }
                ids.subtract(current.alreadyDone)
                guard !isStopped else { return false }
                // Known to be unread, even if never loaded, so undo can restore them.
                for id in ids { confirmedLabels[id, default: []].insert(GmailLabel.unread) }
                let steps = [LabelEdit(messageIDs: ids, change: LabelChange(remove: [GmailLabel.unread]))]
                update(id) { $0.steps = steps }
                noteAsked(steps, by: id)
                rebuild()
            }
            if let current = operation(id), !current.isCancelled, case .moveSender(let address, let box, let pressed) = current.kind, current.steps.isEmpty {
                try await findMoves(id, from: address, to: box, pressed: pressed)
                guard !isStopped else { return false }
            }
            if let undoing = operation(id)?.undoing {
                startedUndos[id] = (undoing.id, undoing.edits)
                startedUndos[id - 200] = nil
            }
            for (number, step) in (operation(id)?.steps ?? []).enumerated() {
                while true {
                    guard let current = operation(id), !current.isCancelled else { return finishCancelled(id) }
                    let chunk: [String], edits: [LabelEdit]
                    if let earlier = current.uncertain, earlier.step == number {
                        (chunk, edits) = (earlier.ids, earlier.edits)
                    } else {
                        chunk = Array(step.messageIDs.subtracting(current.sent[number] ?? []).prefix(1000))
                        edits = LabelEdit.edits(for: chunk.map { MessageRef(id: $0, labels: confirmedLabels[$0] ?? (current.isRestored ? step.change.remove : [])) }, step.change)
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
                        $0.serverErrors = 0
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
                if waitingChanges == 0, mail?.needsSignIn != true { showConnectionWarning(for: id) }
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
            if Self.decide(edits, base[index].thread, in: scope) { base[index].isChanged = true }
            base[index].shown = shown(base[index])
        }
        if let open = openBase?.thread, openBase?.thread.apply(edits) == true, Self.decide(edits, open, in: openScope) { openBase?.isChanged = true }
        if let loaded = sender?.loaded {
            sender?.loaded = loaded.map { email in
                var email = email
                _ = email.thread.apply(edits)
                return email
            }
        }
        let changed = ids(edits)
        if !changed.isEmpty { for (key, item) in moved where item.thread.messages.contains(where: { changed.contains($0.id) }) {
            moved[key]?.lastChange = confirmedCount
            if Self.decide(edits, item.thread, in: .primary) { moved[key]?.sortedAt = .now }
        } }
        update(id) { $0.applied += edits }
        rebuild()
    }

    private func finish(_ id: Int, failure: (any Error)? = nil) -> Bool {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return true }
        let operation = operations.remove(at: index)
        clearConnectionWarning(for: id)
        // Gmail may have made a change it never confirmed. Undoing that too does no harm if it didn't.
        let unsure = failure == nil || operation.isUndo ? [] : operation.uncertain?.edits ?? []
        applied[id] = operation.applied + unsure
        applied[id - 200] = nil
        // Only what did or may have happened is a reason to leave anything alone.
        if failure != nil {
            asked[id] = operation.steps.enumerated().map { number, step in
                let maybe = operation.uncertain.map { $0.step == number ? Set($0.ids) : [] } ?? []
                return LabelEdit(messageIDs: step.messageIDs.intersection((operation.sent[number] ?? []).union(maybe)), change: step.change)
            }
            updateUndos(after: id)
        }
        ruleChanges[id - 200] = nil
        let done = operation.applied.reduce(0) { $0 + $1.messageIDs.count }

        if operation.isCancelled {
            // Goes ahead of anything asked for since, so the latest request still wins.
            if done > 0 { enqueue(.undo, operation.applied.reversed().map(\.inverse), first: true) }
        } else if operation.isRestored {
            if let failure { tell("Some emails from before \(AppIdentity.name) closed couldn't be marked as read. " + failure.localizedDescription) }
        } else if let failure {
            let reason = failure.localizedDescription
            let setsRule = ruleChanges[id] != nil
            let what = operation.failureDescription(done: done, setsRule: setsRule)
            let canUndo = (done > 0 || setsRule || !unsure.isEmpty) && !operation.isUndo
            tell(Toast(text: what + " " + reason, undo: canUndo ? undoAction(for: id) : nil, operation: id))
        } else if operation.isMarkAllRead, done > 0 {
            AccessibilityNotification.Announcement("\(done) marked as read").post()
        } else if case .moveSender(_, let box, _) = operation.kind {
            if done > 0 { showDone("\(done) \(done == 1 ? "email" : "emails") moved to \(title(of: box))", for: id) }
            else if ruleChanges[id] != nil { showDone("New emails will go to \(title(of: box)). There were none to move.", for: id) }
            else { tell(Toast(text: "No emails to move", operation: id)) }
        }
        waitingChanges = min(waitingChanges, operations.count)
        rebuild()
        // An undone conversation may have left the list since, so ask Gmail for it again.
        // Someone's mail can include emails that no list here has loaded.
        if failure != nil || operation.isUndo || operation.isSenderMove || operation.needsReload { startLoading(quietly: !operation.isUndo && failure == nil) } else if operations.isEmpty { refreshCounts(operation.isMarkAllRead ? Set(Mailbox.main + [mailbox]) : []) }
        return true
    }

    private func showUndo(_ text: String, for id: Int, isObvious: Bool = false) { show(Toast(text: text, undo: undoAction(for: id), isObvious: isObvious, operation: id)) }

    /// For something that took a while. The Undo for whatever was done since stays first, and then this one has to say what it is for.
    private func showDone(_ text: String, for id: Int) {
        tell(Toast(text: text, undo: undoAction(for: id), operation: id))
    }

    /// The reverse of a finished change, without anything asked for since. Moving someone's email and then archiving one
    /// leaves that one archived, even though it had already left the inbox.
    private func inverse(of edits: [LabelEdit], doneBy id: Int, before undo: Int = .max) -> [LabelEdit] {
        var since: [String: Set<String>] = [:]
        for (later, steps) in asked where later > id && later < undo {
            for step in steps { for message in step.messageIDs { since[message, default: []].formUnion(step.change.add.union(step.change.remove)) } }
        }
        var result: [LabelEdit] = []
        for edit in edits.reversed().map(\.inverse) {
            for (labels, messages) in Dictionary(grouping: edit.messageIDs, by: { since[$0] ?? [] }) {
                let change = LabelChange(add: edit.change.add.subtracting(labels), remove: edit.change.remove.subtracting(labels))
                if !change.isEmpty { result.append(LabelEdit(messageIDs: Set(messages), change: change)) }
            }
        }
        return result
    }

    /// What a change that had to look first turned out to be for. An Undo already waiting behind it has to leave that alone too.
    private func noteAsked(_ steps: [LabelEdit], by id: Int) {
        // Undone while it was looking, so nothing has to be left alone for it.
        guard operation(id)?.isCancelled == false else { return }
        asked[id] = steps
        asked[id - 200] = nil
        updateUndos(after: id)
    }

    /// Works out again what each Undo waiting behind a change should do, now that more is known about that change.
    private func updateUndos(after id: Int) {
        for (index, undo) in operations.enumerated() where undo.id > id && startedUndos[undo.id] == nil {
            if let (first, edits, also) = undo.undoing { operations[index].steps = inverse(of: edits, doneBy: first, before: undo.id) + also }
        }
    }

    /// What Undos that have begun left alone because of a change that is now being undone too. Without this, undoing two
    /// moves out of the inbox, the first one first, would put nothing back in it.
    private func leftAlone(for id: Int, _ steps: [LabelEdit]) -> [LabelEdit] {
        var result: [LabelEdit] = []
        for (undo, done) in startedUndos.sorted(by: { $0.key < $1.key }) where done.id < id && id < undo {
            for edit in inverse(of: done.edits, doneBy: done.id) {
                for step in steps {
                    let labels = step.change.add.union(step.change.remove), messages = edit.messageIDs.intersection(step.messageIDs)
                    let change = LabelChange(add: edit.change.add.intersection(labels), remove: edit.change.remove.intersection(labels))
                    if !messages.isEmpty, !change.isEmpty { result.append(LabelEdit(messageIDs: messages, change: change)) }
                }
            }
        }
        return result
    }

    private func undoAction(for id: Int) -> @MainActor () -> Void {
        { [weak self] in
            guard let self else { return }
            if let rule = self.ruleChanges.removeValue(forKey: id) { self.undoRule(rule, movedMail: self.operation(id) != nil || self.applied[id]?.isEmpty == false) }
            let steps = self.asked.removeValue(forKey: id) ?? []
            // An earlier Undo that is still waiting needn't leave anything alone for this now.
            self.updateUndos(after: id)
            if self.operation(id) != nil {
                // Still on its way: hide it now, and reverse whatever got through when it finishes.
                self.update(id) { $0.isCancelled = true }
                self.includeMoved()
                self.rebuild()
                self.resume()
            } else if let edits = self.applied.removeValue(forKey: id) {
                let also = self.leftAlone(for: id, steps), undo = self.inverse(of: edits, doneBy: id) + also
                if !undo.isEmpty { self.enqueue(.undo, undo, undoing: (id, edits, also)) }
            }
        }
    }

    /// Waits for the addresses being looked up. Used by tests.
    func addressesLoaded() async { await peopleTask?.value }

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
            await senderTask?.value
            await ruleTask?.value
            await Task.yield()
            // Reading a conversation can start another read, if it changed meanwhile.
        } while runner != nil || isLoading || readTask != read
    }
}

private extension MailStore.Operation {
    /// A read failure may appear after another change's Undo, so name the failed action.
    func failureDescription(done: Int, setsRule: Bool) -> String {
        if isUndo { return "Couldn't undo everything." }
        if setsRule && done == 0 {
            return "The rule is on, but \(uncertain == nil ? "the emails you already had weren't moved" : "Gmail didn't confirm moving the emails you already had")."
        }
        let change = steps.first?.change
        if isMarkAllRead || (steps.count == 1 && (change == .read || change == LabelChange.read.inverse)) {
            let state = isMarkAllRead || change == .read ? "read" : "unread"
            if done > 0 { return "Only \(done) \(done == 1 ? "message was" : "messages were") marked as \(state)." }
            let target = isMarkAllRead ? "all messages" : steps.first?.messageIDs.count == 1 ? "this message" : "these messages"
            return uncertain == nil ? "Couldn't mark \(target) as \(state)." : "Gmail didn't confirm marking \(target) as \(state)."
        }
        if done > 0 { return "Only \(done) messages were changed." }
        return uncertain == nil ? "Nothing was changed." : "Gmail didn't confirm that change."
    }

    /// What to keep of it, if it marks anything as read. `except` are emails that something asked for later marks unread.
    func waitingRead(except: Set<String>) -> WaitingRead? {
        let done = sent.values.reduce(into: except) { $0.formUnion($1) }
        // Always the view and not what was found in it, because an email can leave it before this is sent.
        if case .markAllRead(let box, let pressed) = kind { return WaitingRead(asked: asked, everything: .init(box: box, pressed: pressed, expected: expected), except: done.union(alreadyDone)) }
        guard case .change = kind, steps.count == 1, steps[0].change == .read else { return nil }
        let left = steps[0].messageIDs.subtracting(done)
        return left.isEmpty ? nil : WaitingRead(asked: asked, messages: left)
    }

    init(_ kept: WaitingRead, id: Int) {
        self.init(id: id, kind: kept.everything.map { .markAllRead($0.box, pressed: $0.pressed) } ?? .change, steps: kept.everything == nil ? [LabelEdit(messageIDs: kept.messages, change: .read)] : [],
                  expected: kept.everything?.expected.mapValues { $0.subtracting(kept.except) } ?? [:], asked: kept.asked)
        (alreadyDone, isRestored) = (kept.except, true)
    }
}
