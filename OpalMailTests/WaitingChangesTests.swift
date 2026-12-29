import Foundation
import Testing
@testable import OpalMail

/// Closing the app must not lose what was marked as read, and must never repeat anything else.
@MainActor
struct WaitingChangesTests {
    private let folder = URL.temporaryDirectory.appending(path: "waiting-\(UUID().uuidString)", directoryHint: .isDirectory), me = "me@example.com"
    private let unread: Set<String> = ["INBOX", "CATEGORY_PERSONAL", "UNREAD"], inbox: Set<String> = ["INBOX", "CATEGORY_PERSONAL"]
    /// The same for all, so they stay in order.
    private static let earlier = Date.now.addingTimeInterval(-60)
    private func thread(_ id: String, _ labels: Set<String>, at date: Date = Self.earlier) -> MailThread {
        MailThread(id: id, sender: id, subject: "Secret \(id)", snippet: "", date: date, messages: [MessageRef(id: "\(id)0", labels: labels)])
    }
    private func mailbox(_ ids: String...) -> ControlledService { ControlledService(ids.map { thread($0, unread) }) }
    private func files() -> [URL] { (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] }
    /// Nothing more is sent or saved, as when iOS closes the app.
    private func close(_ store: MailStore) { store.stop(forgetting: false) }
    /// Opens the app.
    private func opened(_ service: ControlledService, as address: String = "me@example.com") async -> MailStore {
        let store = MailStore(service: service, address: address, retryDelay: .seconds(600), waiting: WaitingChanges(folder: folder))
        await store.start()
        await store.settle()
        return store
    }
    private func done() { try? FileManager.default.removeItem(at: folder) }

    @Test func readingIsSentTheNextTimeTheAppOpens() async throws {
        defer { done() }
        let service = mailbox("a", "b", "c")
        var store = await opened(service)
        await service.setOffline(true)
        store.setRead(true, Array(store.threads.prefix(2)))
        // Kept at once, whenever the app closes.
        #expect(files().count == 1)
        close(store)
        // Still no connection the next time.
        store = await opened(service)
        #expect(store.unconfirmedChanges == 1 && store.threads.filter(\.isUnread).map(\.id) == ["c"])
        close(store)
        await service.setOffline(false)
        store = await opened(service)
        #expect(await service.unread(in: .primary) == ["c0"])
        #expect(store.unconfirmedChanges == 0 && store.threads.filter(\.isUnread).map(\.id) == ["c"])
        // An Undo for something from last time would come out of nowhere.
        #expect(store.toast == nil && files().isEmpty)
    }

    /// Any of these could have been put right on another device since, so none may happen again by itself.
    @Test func nothingElseIsRepeated() async throws {
        defer { done() }
        let service = mailbox("a", "b", "c", "d")
        let store = await opened(service)
        await service.loseAnswer(to: 1)
        store.bin([store.threads[0]])
        await store.settle()
        #expect(store.waitingChanges == 1 && store.toast?.text.hasSuffix("Keep \(AppIdentity.name) open until then.") == true)
        await service.setOffline(true)
        store.archive([store.threads[0]])
        store.setRead(false, [store.threads[0]])
        store.toggleStar(store.threads[0])
        #expect(files().isEmpty)
        close(store)
        await service.setOffline(false)
        // Restored somewhere else.
        await service.setThreads(["a", "b", "c", "d"].map { thread($0, inbox) })
        #expect(await opened(service).unconfirmedChanges == 0)
        for id in ["a0", "b0", "c0", "d0"] { #expect(await service.labels(of: id) == inbox) }
    }

    @Test func whatWasTakenBackIsNotKept() async throws {
        defer { done() }
        let service = mailbox("a", "b", "c")
        let store = await opened(service)
        await service.setOffline(true)
        let undo = try #require(store.setRead(true, Array(store.threads.prefix(2))))
        #expect(store.toast == nil)
        undo()
        await store.settle()
        #expect(files().isEmpty)
        // Read, and then one of them unread again.
        store.setRead(true, store.threads)
        store.setRead(false, [store.threads[1]])
        close(store)
        await service.setOffline(false)
        _ = await opened(service)
        #expect(await service.unread(in: .primary) == ["b0"])
    }

    /// Closed before Gmail had even said which emails are unread. What has come since stays unread.
    @Test func markingEverythingReadCarriesOn() async throws {
        defer { done() }
        let service = mailbox("a", "b", "c")
        await service.page(size: 2, error: nil)
        var store = await opened(service)
        await service.setOffline(true)
        store.markAllRead()
        close(store)
        await service.setOffline(false)
        await service.setThreads([thread("new", unread, at: .now.addingTimeInterval(60))] + ["a", "b", "c"].map { thread($0, unread) })
        store = await opened(service)
        #expect(await service.unread(in: .primary) == ["new0"])
        #expect(store.unconfirmedChanges == 0 && files().isEmpty)
    }

    /// It had been found, but not marked yet. Since then it was put in Bin somewhere else.
    @Test func markingEverythingReadLooksAgain() async throws {
        defer { done() }
        let service = mailbox("a", "b"), store = await opened(service)
        await service.failChange(1, with: .busy)
        store.markAllRead()
        await store.settle()
        #expect(store.waitingChanges == 1 && files().count == 1)
        close(store)
        await service.setThreads([thread("a", ["TRASH", "UNREAD"]), thread("b", unread)])
        _ = await opened(service)
        #expect(await service.labels(of: "a0") == ["TRASH", "UNREAD"])
        #expect(await service.unread(in: .primary).isEmpty)
    }

    @Test func nothingIsKeptForLong() async throws {
        defer { done() }
        let service = mailbox("a"), waiting = WaitingChanges(folder: folder)
        waiting.keep([WaitingRead(asked: .now.addingTimeInterval(-90_000), messages: ["a0"])], of: me)
        #expect(await opened(service).unconfirmedChanges == 0)
        #expect(await service.unread(in: .primary) == ["a0"])
        #expect(files().isEmpty)
        // Damaged, so there is nothing to go by.
        waiting.keep([WaitingRead(asked: .now, messages: ["a0"])], of: me)
        try Data("x".utf8).write(to: try #require(files().first))
        #expect(await opened(service).unconfirmedChanges == 0)
        #expect(files().isEmpty)
    }

    /// Nothing about an email or a person, only the IDs Gmail needs.
    @Test func whatIsKeptSaysNothingAboutTheEmails() async throws {
        defer { done() }
        let service = mailbox("a"), store = await opened(service)
        await service.setOffline(true)
        store.setRead(true, store.threads)
        store.moveAll(from: MailContact(name: "Sam", address: "sam@example.com"), to: .social)
        store.markAllRead()
        let file = try #require(files().first), text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        #expect(text.contains("a0") && !text.contains("Secret") && !text.contains("example.com") && !file.lastPathComponent.contains("me"))
    }

    @Test func eachAccountKeepsItsOwnAndSigningOutForgetsThem() async throws {
        defer { done() }
        let service = mailbox("a"), other = mailbox("a"), store = await opened(service)
        await service.setOffline(true)
        store.setRead(true, store.threads)
        // Straight to another account and back.
        store.stop(forgetting: false)
        await opened(other, as: "you@example.com").stop()
        #expect(await other.unread(in: .primary) == ["a0"])
        let again = await opened(service)
        #expect(again.unconfirmedChanges == 1 && files().count == 1)
        again.stop()
        #expect(files().isEmpty)
        #expect(await opened(service).unconfirmedChanges == 0)
    }

    /// Gmail may refuse it by now. It mustn't get stuck and come back every time.
    @Test func aRefusedChangeIsNotKept() async throws {
        defer { done() }
        let service = mailbox("a")
        var store = await opened(service)
        await service.setOffline(true)
        store.setRead(true, store.threads)
        close(store)
        await service.setOffline(false)
        await service.failChange(1, with: .server(400))
        store = await opened(service)
        #expect(store.toast?.text.hasPrefix("Some emails from before \(AppIdentity.name) closed couldn't be marked as read.") == true && store.toast?.undo == nil)
        #expect(store.unconfirmedChanges == 0 && files().isEmpty)
    }
}
