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
    var expanded: Set<String> = []
    var imagesAllowed: Set<String> = []

    init(threadID: String) { self.threadID = threadID }
}

/// The state of one signed-in mailbox.
///
/// It keeps what Gmail last said (`base`) apart from the changes you have made (`operations`), and shows one laid
/// over the other. So a slow reply can't bring back something you archived, a failed change disappears without
/// disturbing the others, and undo reverses only what Gmail confirmed.
@MainActor @Observable
final class MailStore {
    private(set) var address = ""
    private(set) var labels: [UserLabel] = []
    private(set) var mailbox: Mailbox = .primary
    private(set) var threads: [MailThread] = []
    private(set) var counts: [Mailbox: UnreadCount] = [:]
    private(set) var isLoading = false
    private(set) var errorText: String?
    private(set) var loadMoreFailed = false
    private(set) var activeSearch: String?
    private(set) var openThread: MailThread?
    private(set) var reading: Reading?
    private(set) var isSelecting = false
    private(set) var selection: Set<String> = []
    private(set) var isMarkingAllRead = false
    var needsSignIn = false
    var searchText = ""
    var isSearching = false
    var toast: Toast?
    var draft: Draft?

    /// A change on its way to Gmail.
    private struct Operation {
        let id: Int
        var edits: [LabelEdit]
        /// Set for "Mark all read": the messages are looked up when its turn comes, in the view that was showing.
        var markAllReadIn: Mailbox?
        var isUndo = false
        var isCancelled = false
    }

    private struct Entry {
        var thread: MailThread
        /// Gmail's own list decides what belongs in a view until you change something.
        var isChanged = false
    }

    @ObservationIgnored private let service: any MailService
    @ObservationIgnored private var base: [Entry] = []
    @ObservationIgnored private var openBase: Entry?
    @ObservationIgnored private var baseCounts: [Mailbox: (count: UnreadCount, asOf: Int)] = [:]
    @ObservationIgnored private var operations: [Operation] = []
    /// Changes Gmail has confirmed, kept for a while because a reply requested earlier won't include them.
    @ObservationIgnored private var confirmed: [(number: Int, edits: [LabelEdit], unread: [Mailbox: Int])] = []
    @ObservationIgnored private var confirmedCount = 0
    /// What each finished change really did, for its Undo.
    @ObservationIgnored private var applied: [Int: [LabelEdit]] = [:]
    @ObservationIgnored private var nextOperationID = 0
    @ObservationIgnored private var nextPageToken: String?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var countTask: Task<Void, Never>?
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var sendingDrafts: Set<UUID> = []

    init(service: any MailService) { self.service = service }

    var allSelected: Bool { !threads.isEmpty && selection.count == threads.count }
    var unread: UnreadCount? { counts[mailbox] }

    /// What the action buttons apply to: the selection, or the open conversation.
    var targets: [MailThread] {
        isSelecting ? threads.filter { selection.contains($0.id) } : openThread.map { [$0] } ?? []
    }

    // MARK: Loading

    func start() async {
        await loadAccount()
        await refresh()
    }

    private func loadAccount() async {
        do {
            address = try await service.address()
            labels = try await service.labels()
        } catch { report(error) }
    }

    /// Stops everything, when signing out.
    func stop() {
        generation += 1
        [loadTask, countTask, readTask, runner].forEach { $0?.cancel() }
        operations = []
    }

    func show(_ mailbox: Mailbox) {
        self.mailbox = mailbox
        activeSearch = nil
        searchText = ""
        isSearching = false
        closeThread()
        reload()
    }

    func search(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = text.isEmpty ? nil : text
        guard next != activeSearch else { return }
        activeSearch = next
        reload()
    }

    func endSearch() {
        searchText = ""
        isSearching = false
        search("")
    }

    private func reload() {
        base = []
        nextPageToken = nil
        errorText = nil
        loadMoreFailed = false
        endSelecting()
        rebuild()
        startLoading()
    }

    /// Replaces any load still running, so flicking between views doesn't use up Gmail's limits.
    @discardableResult private func startLoading() -> Task<Void, Never> {
        loadTask?.cancel()
        generation += 1
        isLoading = true
        let task = Task { [generation] in await load(generation) }
        loadTask = task
        return task
    }

    func refresh() async {
        if address.isEmpty { await loadAccount() }
        await startLoading().value
        await countTask?.value
    }

    private func load(_ current: Int) async {
        let asOf = confirmedCount
        do {
            let page = try await page(after: nil)
            guard current == generation else { return }
            base = entries(page.threads, asOf: asOf)
            if let open = openBase, let fresh = base.first(where: { $0.thread.id == open.thread.id }) { openBase = fresh }
            nextPageToken = page.nextPageToken
            errorText = nil
            loadMoreFailed = false
            rebuild()
        } catch {
            guard current == generation else { return }
            report(error)
        }
        isLoading = false
        refreshCounts()
    }

    func loadMore() async {
        guard let token = nextPageToken, !isLoading else { return }
        let current = generation, asOf = confirmedCount
        isLoading = true
        loadMoreFailed = false
        do {
            let page = try await page(after: token)
            guard current == generation else { return }
            let known = Set(base.map(\.thread.id))
            base += entries(page.threads.filter { !known.contains($0.id) }, asOf: asOf)
            nextPageToken = page.nextPageToken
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

    /// Brings a reply up to date with changes confirmed after it was requested.
    private func entries(_ threads: [MailThread], asOf: Int) -> [Entry] {
        let later = confirmed.filter { $0.number > asOf }.flatMap(\.edits)
        return threads.map { thread in
            var entry = Entry(thread: thread)
            entry.isChanged = entry.thread.apply(later)
            return entry
        }
    }

    private func refreshCounts() {
        countTask?.cancel()
        countTask = Task { [service] in
            for box in Set(Mailbox.main + [mailbox]) {
                let asOf = confirmedCount
                guard let count = try? await service.unreadCount(in: box), !Task.isCancelled else { continue }
                baseCounts[box] = (count, asOf)
                rebuildCounts()
            }
        }
    }

    // MARK: What is shown

    private var pendingEdits: [LabelEdit] { operations.filter { !$0.isCancelled }.flatMap(\.edits) }

    private func rebuild() {
        let edits = pendingEdits
        threads = base.compactMap { visible($0, edits) }
        selection.formIntersection(threads.map(\.id))
        if isSelecting && selection.isEmpty { isSelecting = false }
        openThread = openBase.flatMap { visible($0, edits) }
        if openThread == nil { closeThread() }
        rebuildCounts()
    }

    /// A conversation stays listed after a read, star or label change, and leaves when it no longer belongs here.
    private func visible(_ entry: Entry, _ edits: [LabelEdit]) -> MailThread? {
        var thread = entry.thread
        guard thread.apply(edits) || entry.isChanged else { return thread }
        return (activeSearch == nil ? mailbox : .allMail).contains(thread) ? thread : nil
    }

    private func rebuildCounts() {
        for (box, base) in baseCounts {
            var count = base.count
            if !count.hasMore {
                count.value += confirmed.filter { $0.number > base.asOf }.reduce(0) { $0 + ($1.unread[box] ?? 0) }
                count.value = max(0, count.value + (unreadDelta(pendingEdits)[box] ?? 0))
            }
            counts[box] = count
        }
    }

    /// How edits change the unread totals, counting messages as Gmail does.
    private func unreadDelta(_ edits: [LabelEdit]) -> [Mailbox: Int] {
        var known: [String: MessageRef] = [:]
        for message in base.flatMap(\.thread.messages) + (openBase?.thread.messages ?? []) { known[message.id] = message }
        var delta: [Mailbox: Int] = [:]
        for message in known.values {
            var after = MailThread(id: "", sender: "", subject: "", snippet: "", date: .distantPast, messages: [message])
            guard after.apply(edits), let changed = after.messages.first else { continue }
            for box in baseCounts.keys where box.query == nil {
                let was = message.has(GmailLabel.unread) && box.contains(message), isNow = changed.has(GmailLabel.unread) && box.contains(changed)
                if was != isNow { delta[box, default: 0] += isNow ? 1 : -1 }
            }
        }
        return delta
    }

    private func report(_ error: any Error) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        if (error as? MailError)?.needsSignIn == true { needsSignIn = true }
        errorText = error.localizedDescription
        // With mail on screen there is no room for a full error page, so say it in passing.
        if !threads.isEmpty { toast = Toast(text: error.localizedDescription) }
    }

    /// Carries on after signing in again to the same account.
    func signedInAgain() {
        needsSignIn = false
        errorText = nil
        if reading?.errorText != nil { loadMessages() }
        Task { await refresh() }
    }

    // MARK: Reading

    func open(_ thread: MailThread) {
        guard reading?.threadID != thread.id else { return }
        openBase = base.first { $0.thread.id == thread.id } ?? Entry(thread: thread)
        openThread = thread
        reading = Reading(threadID: thread.id)
        loadMessages()
    }

    func closeThread() {
        readTask?.cancel()
        openBase = nil
        openThread = nil
        reading = nil
    }

    /// Loads the open conversation, and marks it read only once it is really on screen.
    func loadMessages() {
        guard let reading else { return }
        reading.errorText = nil
        readTask?.cancel()
        readTask = Task { [service] in
            do {
                let messages = try await service.messages(in: reading.threadID)
                guard !Task.isCancelled, self.reading === reading else { return }
                if reading.messages == nil || reading.messages?.last?.id != messages.last?.id, let last = messages.last { reading.expanded.insert(last.id) }
                reading.messages = messages
                if let openThread, openThread.isUnread { setRead(true, [openThread], announce: false) }
            } catch {
                guard !Task.isCancelled, self.reading === reading else { return }
                if reading.messages == nil { reading.errorText = error.localizedDescription }
                if (error as? MailError)?.needsSignIn == true { needsSignIn = true }
            }
        }
    }

    // MARK: Writing

    func compose() { draft = Draft() }

    func reply(to message: MailMessage, all: Bool) {
        guard let openThread else { return }
        draft = .reply(to: message, subject: openThread.subject, threadID: openThread.id, ownAddress: address, all: all)
    }

    func canReplyAll(to message: MailMessage) -> Bool {
        let draft = Draft.reply(to: message, subject: "", threadID: "", ownAddress: address, all: true)
        return !draft.cc.isEmpty || draft.recipients(draft.to).count > 1
    }

    /// Sends an email once. A second request for the same draft is ignored while the first is running.
    func send(_ draft: Draft) async throws {
        guard sendingDrafts.insert(draft.id).inserted else { return }
        defer { sendingDrafts.remove(draft.id) }
        do { try await service.send(draft) } catch {
            if (error as? MailError)?.needsSignIn == true { needsSignIn = true }
            throw error
        }
        toast = Toast(text: "Email sent")
        if draft.threadID != nil, draft.threadID == reading?.threadID { loadMessages() }
        Task { await refresh() }
    }

    // MARK: Selecting

    func toggleSelection(_ thread: MailThread) {
        if selection.remove(thread.id) == nil { selection.insert(thread.id) }
        isSelecting = !selection.isEmpty
    }

    func toggleSelectAll() { selection = allSelected ? [] : Set(threads.map(\.id)) }

    func endSelecting() {
        isSelecting = false
        selection = []
    }

    // MARK: Actions

    /// The messages to act on. Search results span the whole mailbox, so there they follow the same rule as All mail.
    private func actionable(_ thread: MailThread) -> [MessageRef] {
        let messages = (activeSearch == nil ? mailbox : .allMail).actionable(thread)
        return messages.isEmpty ? thread.messages : messages
    }

    private func received(_ thread: MailThread) -> [MessageRef] {
        actionable(thread).filter { !$0.has(GmailLabel.sent) || $0.has(GmailLabel.inbox) }
    }

    func archive(_ threads: [MailThread]) {
        change(threads, "archived", LabelChange(remove: [GmailLabel.inbox]), to: actionable)
    }

    func bin(_ threads: [MailThread]) {
        change(threads, "moved to Bin", LabelChange(add: [GmailLabel.trash], remove: [GmailLabel.inbox, GmailLabel.spam]), to: actionable)
    }

    func setRead(_ read: Bool, _ threads: [MailThread], announce: Bool = true) {
        if read {
            change(threads, announce ? "marked as read" : nil, LabelChange(remove: [GmailLabel.unread]), to: actionable)
        } else {
            // Like Gmail, only the newest message becomes unread, not the whole history.
            change(threads, "marked as unread", LabelChange(add: [GmailLabel.unread])) { thread in (self.received(thread).last ?? self.actionable(thread).last).map { [$0] } ?? [] }
        }
    }

    func setImportant(_ important: Bool, _ threads: [MailThread]) {
        let change = important ? LabelChange(add: [GmailLabel.important]) : LabelChange(remove: [GmailLabel.important])
        self.change(threads, important ? "marked important" : "marked not important", change, to: received)
    }

    func toggleStar(_ thread: MailThread) {
        if thread.isStarred { change([thread], nil, LabelChange(remove: [GmailLabel.starred])) { $0.messages } }
        else { change([thread], nil, LabelChange(add: [GmailLabel.starred])) { thread in self.actionable(thread).last.map { [$0] } ?? [] } }
    }

    /// Moves mail to an inbox category, bringing it out of Bin or Spam if that's where it was.
    func move(_ threads: [MailThread], to mailbox: Mailbox) {
        guard let category = mailbox.category else { return }
        let others = Set(GmailLabel.categories).subtracting([category])
        change(threads, "moved to \(mailbox.title)", LabelChange(add: [GmailLabel.inbox, category], remove: others.union([GmailLabel.spam, GmailLabel.trash])), to: received)
    }

    func addLabel(_ label: UserLabel, to threads: [MailThread]) { change(threads, "labelled \(label.name)", LabelChange(add: [label.id]), to: actionable) }

    func reportSpam(_ threads: [MailThread]) {
        change(threads, "reported as spam", LabelChange(add: [GmailLabel.spam], remove: [GmailLabel.inbox]), to: received)
    }

    /// Marks every unread message in the current view as read, including those not loaded yet.
    func markAllRead() {
        guard !isMarkingAllRead, activeSearch == nil else { return }
        isMarkingAllRead = true
        enqueue(edits: [], markAllReadIn: mailbox)
    }

    private func change(_ targets: [MailThread], _ text: String?, _ change: LabelChange, to messages: (MailThread) -> [MessageRef]) {
        guard !targets.isEmpty else { return }
        let edits = LabelEdit.edits(for: targets.flatMap(messages), change)
        endSelecting()
        guard !edits.isEmpty else {
            if text != nil, targets.allSatisfy(\.messages.isEmpty) { toast = Toast(text: "Drafts can't be changed here yet") }
            return
        }
        let count = targets.count
        let id = enqueue(edits: edits)
        guard let text else { return }
        showUndo((count == 1 ? "Email " : "\(count) emails ") + text, for: id)
    }

    // MARK: Sending changes to Gmail

    @discardableResult
    private func enqueue(edits: [LabelEdit], markAllReadIn box: Mailbox? = nil, isUndo: Bool = false) -> Int {
        nextOperationID += 1
        operations.append(Operation(id: nextOperationID, edits: edits, markAllReadIn: box, isUndo: isUndo))
        rebuild()
        if runner == nil {
            runner = Task {
                // One at a time, so an undo can never overtake the change it reverses.
                while let next = operations.first, !Task.isCancelled { await run(next) }
                runner = nil
            }
        }
        return nextOperationID
    }

    private func run(_ operation: Operation) async {
        var applied: [LabelEdit] = [], failure: (any Error)?
        func isCancelled() -> Bool { operations.first { $0.id == operation.id }?.isCancelled ?? true }
        do {
            var edits = operation.edits
            if let box = operation.markAllReadIn {
                edits = [LabelEdit(messageIDs: Set(try await service.unreadMessageIDs(in: box)), change: LabelChange(remove: [GmailLabel.unread]))]
            }
            sending: for edit in edits {
                let ids = Array(edit.messageIDs)
                for start in stride(from: 0, to: ids.count, by: 1000) {
                    if isCancelled() { break sending }
                    let chunk = Array(ids[start..<min(start + 1000, ids.count)])
                    try await service.modify(messageIDs: chunk, change: edit.change)
                    applied.append(LabelEdit(messageIDs: Set(chunk), change: edit.change))
                }
            }
        } catch { failure = error }
        guard !Task.isCancelled else { return }
        finish(operation, applied: applied, failure: failure, undoWanted: isCancelled())
    }

    /// Turns a finished change into what Gmail now says, and puts right anything that only partly worked.
    private func finish(_ operation: Operation, applied: [LabelEdit], failure: (any Error)?, undoWanted: Bool) {
        let unread = unreadDelta(applied)
        confirmedCount += 1
        confirmed.append((confirmedCount, applied, unread))
        if confirmed.count > 200 { confirmed.removeFirst() }
        for index in base.indices where base[index].thread.apply(applied) { base[index].isChanged = true }
        if openBase?.thread.apply(applied) == true { openBase?.isChanged = true }
        operations.removeAll { $0.id == operation.id }
        self.applied[operation.id] = applied
        self.applied[operation.id - 200] = nil
        if operation.markAllReadIn != nil { isMarkingAllRead = operations.contains { $0.markAllReadIn != nil } }

        let done = applied.reduce(0) { $0 + $1.messageIDs.count }
        if undoWanted, !applied.isEmpty {
            enqueue(edits: applied.map(\.inverse), isUndo: true)
        }
        if let failure, !undoWanted {
            if (failure as? MailError)?.needsSignIn == true { needsSignIn = true }
            let reason = failure.localizedDescription
            if done > 0 && !operation.isUndo { showUndo("Only \(done) messages were changed. \(reason)", edits: applied) }
            else { toast = Toast(text: operation.isUndo ? "Couldn't undo everything. \(reason)" : "Nothing was changed. \(reason)") }
        } else if operation.markAllReadIn != nil, done > 0, !undoWanted {
            showUndo("\(done) marked as read", edits: applied)
        }
        rebuild()
        // A lost reply can hide a change that did go through, so ask Gmail what is true.
        if failure != nil { startLoading() } else if operations.isEmpty { refreshCounts() }
    }

    private func showUndo(_ text: String, for id: Int) {
        var undone = false
        toast = Toast(text: text) { [weak self] in
            guard let self, !undone else { return }
            undone = true
            if let index = self.operations.firstIndex(where: { $0.id == id }) {
                // Still on its way: hide it now, and reverse whatever got through when it finishes.
                self.operations[index].isCancelled = true
                self.rebuild()
            } else if let edits = self.applied[id], !edits.isEmpty {
                self.enqueue(edits: edits.map(\.inverse), isUndo: true)
            }
        }
    }

    private func showUndo(_ text: String, edits: [LabelEdit]) {
        var undone = false
        toast = Toast(text: text) { [weak self] in
            guard let self, !undone else { return }
            undone = true
            self.enqueue(edits: edits.map(\.inverse), isUndo: true)
        }
    }

    /// Waits until nothing is loading or being sent. Used by tests.
    func settle() async {
        repeat {
            await runner?.value
            await readTask?.value
            await loadTask?.value
            await countTask?.value
            await Task.yield()
        } while runner != nil || isLoading
    }
}
