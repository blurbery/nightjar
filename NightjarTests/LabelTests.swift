import Foundation
import Testing
@testable import Nightjar

@MainActor
struct LabelTests {
    private let inbox: Set<String> = ["INBOX", "CATEGORY_PERSONAL"]

    /// All from the same moment, so they stay in the order they are given.
    private static let today = Date.now
    private func thread(_ id: String, _ labels: Set<String>...) -> MailThread {
        MailThread(id: id, sender: id, subject: id, snippet: "", date: Self.today, messages: labels.enumerated().map { MessageRef(id: "\(id)\($0)", labels: $1) })
    }
    private func opened(_ service: any MailService, _ mailbox: Mailbox = .primary) async -> MailStore {
        let store = MailStore(service: service, address: "me@example.com", retryDelay: .seconds(600))
        await store.start()
        if mailbox != .primary { store.show(mailbox) }
        await store.settle()
        return store
    }
    private func ids(_ store: MailStore) -> [String] { store.threads.map(\.id) }
    private func find(_ id: String, _ store: MailStore) throws -> MailThread { try #require(store.threads.first { $0.id == id }) }
    private func label(_ name: String, _ store: MailStore) throws -> UserLabel { try #require(store.labels.first { $0.name == name }) }
    private func list(_ names: String...) -> [UserLabel] { names.map { UserLabel(id: "id-\($0)", name: $0) } }

    // MARK: Names

    @Test func namesAreTidiedAndChecked() throws {
        let labels = list("Work", "Home")
        #expect(try UserLabel.name(from: "  Bills \n", among: labels) == "Bills")
        #expect(try UserLabel.name(from: String(repeating: "a", count: 225), among: labels).count == 225)
        for (typed, problem) in [("", .empty), (" \n ", .empty), (String(repeating: "a", count: 226), .tooLong), ("wORK ", .taken("Work")), ("Work/", .badSlash), ("a/ /b", .badSlash), ("inbox", .refused)] as [(String, LabelProblem)] {
            #expect(throws: problem) { try UserLabel.name(from: typed, among: labels) }
        }
    }

    @Test func renamingCoversTheLabelsInside() throws {
        let labels = list("Work", "Work/Clients", "work/Clients/Old", "Workshop", "Home")
        #expect(try labels[0].renamed(to: "Job", among: labels).map(\.name) == ["Job/Clients", "Job/Clients/Old", "Job"])
        // Its own name in other letters is fine, and the same name is nothing to do.
        #expect(try labels[4].renamed(to: "HOME", among: labels).map(\.name) == ["HOME"])
        #expect(try labels[0].renamed(to: " Work ", among: labels).isEmpty)
        #expect(throws: LabelProblem.taken("Home")) { try labels[0].renamed(to: "home", among: labels) }
        // The label itself is free, but not what is inside it.
        let clash = labels + list("Job/Clients")
        #expect(throws: LabelProblem.taken("Job/Clients")) { try clash[0].renamed(to: "Job", among: clash) }
        // Stopping halfway through this would leave no way to finish it.
        #expect(throws: LabelProblem.insideItself) { try labels[0].renamed(to: "Work/Old", among: labels) }
        #expect(try labels[4].renamed(to: "Home/Bills", among: labels).map(\.name) == ["Home/Bills"])
        #expect(throws: LabelProblem.tooLong) { try labels[0].renamed(to: String(repeating: "a", count: 225), among: labels) }
    }

    @Test func labelsWaitForEachOthersNames() throws {
        let labels = list("A/B", "A/B/B")
        #expect(try labels[0].renamed(to: "A", among: labels).map(\.name) == ["A", "A/B"])
    }

    // MARK: Creating

    @Test func aNewLabelIsListedAtOnce() async throws {
        let service = ControlledService([thread("a", inbox)])
        await service.setLabels("Work")
        let store = await opened(service)
        #expect(try await store.createLabel(" Bills ").name == "Bills")
        #expect(store.labels.map(\.name) == ["Bills", "Work"])
        await #expect(throws: LabelProblem.taken("Bills")) { try await store.createLabel("bills") }
    }

    @Test func anOlderListOfLabelsCannotHideANewOne() async throws {
        let service = ControlledService([thread("a", inbox)])
        await service.setLabels("Work")
        let store = await opened(service)
        await service.labelling.close()
        let before = await service.labelling.arrivals, refresh = Task { await store.refresh() }
        await service.labelling.waitForArrival(before + 1)
        _ = try await store.createLabel("Bills")
        await service.labelling.open()
        await refresh.value
        await store.settle()
        #expect(store.labels.map(\.name) == ["Bills", "Work"])
    }

    @Test func aLabelWhoseAnswerWasLostIsFound() async throws {
        let service = ControlledService([]), store = await opened(service)
        await service.failLabelChange(1, with: MailError.refusedAfterTrying(409), works: true)
        #expect(try await store.createLabel("Bills").name == "Bills")
        await service.failLabelChange(2, with: MailError.noAnswer)
        await #expect(throws: MailError.noAnswer) { try await store.createLabel("Home") }
        #expect(store.labels.map(\.name) == ["Bills"] && !store.needsSignIn)
    }

    /// Made in Gmail a moment ago, so it isn't in the app's list yet.
    @Test func aNameTakenElsewhereIsRefusedAndShown() async throws {
        let service = ControlledService([]), store = await opened(service)
        await service.setLabels("Bills")
        await #expect(throws: LabelProblem.taken("Bills")) { try await store.createLabel("Bills") }
        #expect(store.labels.map(\.name) == ["Bills"])
    }

    // MARK: Renaming

    @Test func renamingTheOpenViewShowsAtOnce() async throws {
        let service = ControlledService([thread("a", inbox.union(["id-Work", "UNREAD"])), thread("b", inbox)])
        await service.setLabels("Work", "Work/Clients")
        let store = await opened(service, .label(id: "id-Work"))
        #expect(ids(store) == ["a"] && store.title(of: store.mailbox) == "Work" && store.unread?.value == 1)
        store.topEmails[store.mailbox] = "a"
        // Still on its way when the name changes.
        await service.changing.close()
        store.setRead(true, [try find("a", store)])
        try await confirmation { told in
            withObservationTracking { _ = store.title(of: store.mailbox) } onChange: { told() }
            try await store.rename(try label("Work", store), to: "Job")
        }
        #expect(store.labels.map(\.name) == ["Job", "Job/Clients"] && store.title(of: store.mailbox) == "Job")
        #expect(ids(store) == ["a"] && store.unread?.value == 0 && store.topEmails[store.mailbox] == "a")
        #expect(store.labelNames(on: try find("a", store)) == ["Job"])
        await service.changing.open()
        await store.settle()
        // Saved views and totals still belong to it.
        store.show(.primary)
        await store.settle()
        store.show(.label(id: "id-Work"))
        #expect(ids(store) == ["a"])
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox.union(["id-Work"]) && store.unread?.value == 0)
    }

    @Test func aHalfFinishedRenameCanBeFinished() async throws {
        let service = ControlledService([])
        await service.setLabels("Work", "Work/A", "Work/B")
        let store = await opened(service)
        await service.failLabelChange(2, with: MailError.offline)
        await #expect(throws: LabelProblem.halfRenamed("You appear to be offline.")) { try await store.rename(try label("Work", store), to: "Job") }
        #expect(store.labels.map(\.name) == ["Job/A", "Work", "Work/B"])
        try await store.rename(try label("Work", store), to: "Job")
        #expect(store.labels.map(\.name) == ["Job", "Job/A", "Job/B"])
        #expect(await service.userLabels.map(\.name).sorted() == ["Job", "Job/A", "Job/B"])
    }

    // MARK: Moving

    @Test func movingToALabelTakesMailOutOfTheInboxAndUndoes() async throws {
        let service = ControlledService([thread("a", inbox, ["SENT"]), thread("b", inbox)])
        await service.setLabels("Work")
        let store = await opened(service), work = try label("Work", store)
        store.isBesideList = true
        store.open(try find("a", store))
        await store.settle()
        store.move([try find("a", store)], to: work, from: .primary)
        #expect(ids(store) == ["b"] && store.openThread?.id == "b" && store.toast?.text == "Email moved to Work")
        let undo = try #require(store.toast?.undo)
        await store.settle()
        #expect(await service.labels(of: "a0") == ["CATEGORY_PERSONAL", "id-Work"])
        #expect(await service.labels(of: "a1") == ["SENT", "id-Work"])
        store.show(.label(id: work.id))
        #expect(ids(store) == ["a"])
        await store.settle()
        undo()
        #expect(ids(store).isEmpty)
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox)
        #expect(await service.labels(of: "a1") == ["SENT"])
    }

    @Test func movingBetweenLabelsLeavesTheFirst() async throws {
        let service = ControlledService([thread("a", inbox.union(["id-Home"]))])
        await service.setLabels("Home", "Work")
        let store = await opened(service, .label(id: "id-Home")), work = try label("Work", store)
        store.move(store.threads, to: work, from: store.scope)
        #expect(store.threads.isEmpty)
        await store.settle()
        #expect(await service.labels(of: "a0") == ["CATEGORY_PERSONAL", "id-Work"])
        store.toast?.undo?()
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox.union(["id-Home"]))
        // Moving it to where it already is only archives it.
        store.move(store.threads, to: try label("Home", store), from: store.scope)
        await store.settle()
        #expect(await service.labels(of: "a0") == ["CATEGORY_PERSONAL", "id-Home"])
    }

    @Test(arguments: [(Mailbox.spam, "SPAM"), (.bin, "TRASH")])
    func movingToALabelBringsMailOutOfSpamAndBin(box: Mailbox, place: String) async throws {
        let service = ControlledService([thread("a", [place], ["SENT", place], inbox)])
        await service.setLabels("Work")
        let store = await opened(service, box)
        store.move(store.threads, to: try label("Work", store), from: box)
        #expect(store.threads.isEmpty)
        await store.settle()
        #expect(await service.labels(of: "a0") == ["id-Work"])
        #expect(await service.labels(of: "a1") == ["SENT", "id-Work"])
        // Not in this folder, so not part of what was moved.
        #expect(await service.labels(of: "a2") == inbox)
        store.toast?.undo?()
        await store.settle()
        #expect(await service.labels(of: "a0") == [place])
        #expect(await service.labels(of: "a1") == ["SENT", place])
    }

    @Test func labelsCanBeTickedAndUnticked() async throws {
        let service = ControlledService([thread("a", inbox.union(["id-Work"])), thread("b", inbox)])
        await service.setLabels("Work")
        let store = await opened(service), work = try label("Work", store)
        #expect(store.allHave(work, [try find("a", store)]) && !store.allHave(work, store.threads) && !store.allHave(work, []))
        // Some have it and some don't, so it goes on all of them, and Undo takes it off only the one that didn't.
        store.toggleLabel(work, on: store.threads)
        #expect(ids(store) == ["a", "b"] && store.allHave(work, store.threads))
        await store.settle()
        store.toast?.undo?()
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox.union(["id-Work"]))
        #expect(await service.labels(of: "b0") == inbox)
        store.toggleLabel(work, on: [try find("a", store)])
        #expect(ids(store) == ["a", "b"] && store.toast?.text == "Email removed from Work")
        await store.settle()
        #expect(await service.labels(of: "a0") == inbox)
    }

    @Test func sampleMailHasLabelsOfItsOwn() async throws {
        let store = await opened(SampleMailService()), count = store.threads.count
        let bills = try await store.createLabel("Bills")
        store.move([store.threads[0]], to: bills, from: .primary)
        await store.settle()
        #expect(store.threads.count == count - 1)
        try await store.rename(bills, to: "Money")
        store.show(.label(id: bills.id))
        await store.settle()
        #expect(store.threads.count == 1 && store.title(of: store.mailbox) == "Money")
        await store.refresh()
        #expect(store.labels.map(\.name) == ["Home", "Money", "Travel", "Work"])
    }

    @Test func theCardGoesWithTheSheetItIsIn() async {
        let store = await opened(ControlledService([]))
        store.isShowingSettings = true
        store.naming = LabelNaming()
        store.isShowingSettings = false
        #expect(store.naming == nil)
    }
}
