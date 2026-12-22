import Foundation
import Observation

struct Toast: Identifiable {
    let id = UUID()
    let text: String
    var undo: (@MainActor () -> Void)?
}

/// The state of one signed-in mailbox. Lists update straight away, then Gmail is told.
@MainActor @Observable
final class MailStore {
    private(set) var address = ""
    private(set) var labels: [UserLabel] = []
    private(set) var mailbox: Mailbox = .primary
    private(set) var threads: [MailThread] = []
    private(set) var counts: [Mailbox: UnreadCount] = [:]
    private(set) var isLoading = false
    private(set) var errorText: String?
    private(set) var needsSignIn = false
    private(set) var isMarkingAllRead = false
    private(set) var activeSearch: String?
    private(set) var openThread: MailThread?
    private(set) var isSelecting = false
    private(set) var selection: Set<String> = []
    var toast: Toast?
    var draft: Draft?

    @ObservationIgnored private let service: any MailService
    @ObservationIgnored private var nextPageToken: String?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var queue: Task<Void, Never>?

    init(service: any MailService) { self.service = service }

    var allSelected: Bool { !threads.isEmpty && selection.count == threads.count }
    var unread: UnreadCount? { counts[mailbox] }

    /// What the action buttons apply to: the selection, or the open conversation.
    var targets: [MailThread] {
        isSelecting ? threads.filter { selection.contains($0.id) } : openThread.map { [$0] } ?? []
    }

    // MARK: Loading

    func start() async {
        do {
            address = try await service.address()
            labels = try await service.labels()
        } catch { report(error) }
        await refresh()
    }

    func show(_ mailbox: Mailbox) {
        self.mailbox = mailbox
        activeSearch = nil
        openThread = nil
        endSelecting()
        reload()
    }

    func search(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = text.isEmpty ? nil : text
        guard next != activeSearch else { return }
        activeSearch = next
        endSelecting()
        reload()
    }

    private func reload() {
        generation += 1
        threads = []
        nextPageToken = nil
        Task { await refresh() }
    }

    func refresh() async {
        await queue?.value
        generation += 1
        let current = generation
        isLoading = true
        do {
            let page = try await page(after: nil)
            guard current == generation else { return }
            threads = page.threads
            nextPageToken = page.nextPageToken
            selection.formIntersection(threads.map(\.id))
            if isSelecting && selection.isEmpty { endSelecting() }
            if let open = openThread, let fresh = threads.first(where: { $0.id == open.id }) { openThread = fresh }
            errorText = nil
        } catch {
            guard current == generation else { return }
            report(error)
        }
        isLoading = false
        await refreshCounts()
    }

    func loadMore(after thread: MailThread) async {
        guard thread.id == threads.last?.id, let token = nextPageToken, !isLoading else { return }
        let current = generation
        isLoading = true
        do {
            let page = try await page(after: token)
            guard current == generation else { return }
            let known = Set(threads.map(\.id))
            threads += page.threads.filter { !known.contains($0.id) }
            nextPageToken = page.nextPageToken
        } catch {
            guard current == generation else { return }
            report(error)
        }
        isLoading = false
    }

    private func page(after token: String?) async throws -> ThreadPage {
        if let activeSearch { return try await service.search(activeSearch, pageToken: token) }
        return try await service.threads(in: mailbox, pageToken: token)
    }

    private func refreshCounts() async {
        for box in Set(Mailbox.main + [mailbox]) {
            if let count = try? await service.unreadCount(in: box) { counts[box] = count }
        }
    }

    private func report(_ error: any Error) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        if let error = error as? MailError, error == .signInExpired || error == .missingPermission { needsSignIn = true }
        errorText = error.localizedDescription
    }

    // MARK: Reading

    func open(_ thread: MailThread) {
        openThread = thread
        if thread.isUnread { change([thread], LabelChange(remove: [GmailLabel.unread]), toast: nil) }
    }

    func closeThread() { openThread = nil }

    func messages(in threadID: String) async throws -> [MailMessage] { try await service.messages(in: threadID) }

    // MARK: Writing

    func compose() { draft = Draft() }

    func reply(to message: MailMessage, all: Bool) {
        guard let thread = openThread else { return }
        draft = .reply(to: message, subject: thread.subject, threadID: thread.id, ownAddress: address, all: all)
    }

    func send(_ draft: Draft) async throws {
        try await service.send(draft)
        toast = Toast(text: "Email sent")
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

    func archive(_ threads: [MailThread]) { change(threads, LabelChange(remove: [GmailLabel.inbox]), toast: "archived") }

    func setRead(_ read: Bool, _ threads: [MailThread]) {
        let change = read ? LabelChange(remove: [GmailLabel.unread]) : LabelChange(add: [GmailLabel.unread])
        self.change(threads, change, toast: read ? "marked as read" : "marked as unread")
    }

    func setImportant(_ important: Bool, _ threads: [MailThread]) {
        let change = important ? LabelChange(add: [GmailLabel.important]) : LabelChange(remove: [GmailLabel.important])
        self.change(threads, change, toast: important ? "marked important" : "marked not important")
    }

    func toggleStar(_ thread: MailThread) {
        change([thread], thread.isStarred ? LabelChange(remove: [GmailLabel.starred]) : LabelChange(add: [GmailLabel.starred]), toast: nil)
    }

    func move(_ threads: [MailThread], to mailbox: Mailbox) {
        guard let category = mailbox.category else { return }
        change(threads, LabelChange(add: [GmailLabel.inbox, category], remove: Set(GmailLabel.categories).subtracting([category])), toast: "moved to \(mailbox.title)")
    }

    func addLabel(_ label: UserLabel, to threads: [MailThread]) { change(threads, LabelChange(add: [label.id]), toast: "labelled \(label.name)") }

    func reportSpam(_ threads: [MailThread]) {
        change(threads, LabelChange(add: [GmailLabel.spam], remove: [GmailLabel.inbox]), toast: "reported as spam")
    }

    func bin(_ targets: [MailThread]) {
        let targets = targets.filter { !$0.has(GmailLabel.trash) }
        guard !targets.isEmpty else { return }
        let change = LabelChange(add: [GmailLabel.trash], remove: [GmailLabel.inbox])
        let before = applyLocally(change, to: targets)
        let restores = targets.restores(undoing: LabelChange(remove: [GmailLabel.inbox]))
        send(rollback: before) { service in for thread in targets { try await service.trash(threadID: thread.id) } }
        showToast(targets.count, "moved to Bin") { [weak self] in
            self?.undo(to: before) { service in
                for thread in targets { try await service.untrash(threadID: thread.id) }
                for restore in restores { try await service.modify(messageIDs: restore.messageIDs, change: restore.change) }
            }
        }
    }

    /// Marks every unread message in the current view as read, including those not loaded yet.
    func markAllRead() async {
        guard !isMarkingAllRead, activeSearch == nil else { return }
        isMarkingAllRead = true
        defer { isMarkingAllRead = false }
        await queue?.value
        let box = mailbox
        do {
            let ids = try await service.unreadMessageIDs(in: box)
            guard !ids.isEmpty else { return await refresh() }
            try await service.modify(messageIDs: ids, change: LabelChange(remove: [GmailLabel.unread]))
            toast = Toast(text: "\(ids.count) marked as read") { [weak self] in
                guard let self else { return }
                self.enqueue { service in try await service.modify(messageIDs: ids, change: LabelChange(add: [GmailLabel.unread])) }
                Task { await self.refresh() }
            }
        } catch { report(error) }
        await refresh()
    }

    private func change(_ targets: [MailThread], _ change: LabelChange, toast text: String?) {
        guard !targets.isEmpty else { return }
        let before = applyLocally(change, to: targets)
        let ids = targets.messageIDs
        let restores = targets.restores(undoing: change)
        send(rollback: before) { service in try await service.modify(messageIDs: ids, change: change) }
        guard let text else { return }
        showToast(targets.count, text) { [weak self] in
            self?.undo(to: before) { service in
                for restore in restores { try await service.modify(messageIDs: restore.messageIDs, change: restore.change) }
            }
        }
    }

    private struct Snapshot {
        let mailbox: Mailbox, search: String?, threads: [MailThread], open: MailThread?, counts: [Mailbox: UnreadCount]
    }

    private func applyLocally(_ change: LabelChange, to targets: [MailThread]) -> Snapshot {
        let before = Snapshot(mailbox: mailbox, search: activeSearch, threads: threads, open: openThread, counts: counts)
        let ids = Set(targets.map(\.id))
        for thread in targets {
            var after = thread
            after.apply(change)
            for box in counts.keys {
                let old = box.contains(thread) && thread.isUnread, new = box.contains(after) && after.isUnread
                if old != new, let count = counts[box], !count.hasMore { counts[box]?.value = max(0, count.value + (new ? 1 : -1)) }
            }
        }
        for index in threads.indices where ids.contains(threads[index].id) { threads[index].apply(change) }
        // A conversation stays listed after a read, star or label change, and leaves when it no longer belongs here.
        threads.removeAll { thread in
            guard ids.contains(thread.id) else { return false }
            return activeSearch == nil ? !mailbox.contains(thread) && mailbox != .snoozed : thread.has(GmailLabel.trash) || thread.has(GmailLabel.spam)
        }
        if let open = openThread, ids.contains(open.id) { openThread = threads.first { $0.id == open.id } }
        endSelecting()
        return before
    }

    private func undo(to before: Snapshot, _ work: @escaping @Sendable (any MailService) async throws -> Void) {
        if before.mailbox == mailbox && before.search == activeSearch { threads = before.threads }
        counts = before.counts
        enqueue(work)
        Task { await refresh() }
    }

    /// Runs requests one at a time, so an undo can never overtake the change it reverses.
    private func enqueue(_ work: @escaping @Sendable (any MailService) async throws -> Void, onFailure: (@MainActor () -> Void)? = nil) {
        let previous = queue
        queue = Task { [service] in
            await previous?.value
            do { try await work(service) } catch {
                onFailure?()
                self.report(error)
            }
        }
    }

    private func send(rollback before: Snapshot, _ work: @escaping @Sendable (any MailService) async throws -> Void) {
        enqueue(work) { [weak self] in
            guard let self else { return }
            if before.mailbox == self.mailbox && before.search == self.activeSearch { self.threads = before.threads }
            self.counts = before.counts
            self.toast = Toast(text: "That didn't reach Gmail, so it was put back")
        }
    }

    private func showToast(_ count: Int, _ text: String, undo: @escaping @MainActor () -> Void) {
        toast = Toast(text: (count == 1 ? "Email " : "\(count) emails ") + text, undo: undo)
    }
}
