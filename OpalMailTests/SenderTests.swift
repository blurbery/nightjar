import Foundation
import Testing
@testable import OpalMail

@MainActor
struct SenderTests {
    private let inbox: Set<String> = ["INBOX", "CATEGORY_PERSONAL"], sam = MailContact(name: "Sam", address: "a@example.com")
    private var unread: Set<String> { inbox.union(["UNREAD"]) }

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
    private func find(_ id: String, _ store: MailStore) throws -> MailThread { try #require(store.threads.first { $0.id == id }) }

    // MARK: Opening

    @Test func aProfileShowsRecentEmailsAndMarksNothingRead() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread), thread("old", ["CATEGORY_PERSONAL"]), thread("s", ["SPAM"]), thread("t", ["TRASH"])])
        await service.setSender("b@example.com", of: "b0")
        let store = await opened(service)
        store.showSender(sam)
        let profile = try #require(store.sender)
        #expect(profile.emails == nil && profile.errorText == nil)
        await store.settle()
        #expect(profile.emails?.map(\.id) == ["a0", "old0"] && profile.emails?.map(\.isUnread) == [true, false])
        #expect(await service.changes == 0)
        store.sender = nil
        // Without a real address there is no one to show.
        store.showSender(.unknown)
        #expect(store.sender == nil)
    }

    @Test func aReplyThatArrivesBehindAProfileStaysUnreadUntilYouAreBack() async throws {
        let service = ControlledService([thread("a", inbox)]), store = await opened(service)
        store.open(try find("a", store))
        await store.settle()
        store.showSender(sam)
        await service.setThreads([thread("a", inbox, unread)])
        await store.refresh()
        await store.settle()
        #expect(store.reading?.messages?.count == 2)
        #expect(await service.labels(of: "a1") == unread)
        store.sender = nil
        await store.settle()
        #expect(await service.labels(of: "a1") == inbox)
    }

    @Test func aRecentEmailOpensFromAnywhere() async throws {
        let service = ControlledService([thread("a", inbox), thread("old", ["UNREAD"], ["TRASH"])])
        let store = await opened(service)
        store.toggleSelection(try find("a", store))
        store.showSender(sam)
        await store.settle()
        store.open(try #require(store.sender?.emails?.last))
        #expect(store.sender == nil && !store.isSelecting && store.openThread?.id == "old" && store.openScope == .allMail)
        await store.settle()
        // Reading it is a change, which mustn't close it for not being in this list.
        #expect(store.openThread?.id == "old" && store.openThread?.messages.map(\.id) == ["old0"])
        #expect(await service.labels(of: "old0").isEmpty)
        store.move([try #require(store.openThread)], to: .social)
        await store.settle()
        #expect(await service.labels(of: "old0") == ["INBOX", "CATEGORY_SOCIAL"])
        #expect(await service.labels(of: "old1") == ["TRASH"])
        store.toast?.undo?()
        await store.settle()
        #expect(await service.labels(of: "old0").isEmpty)
    }

    @Test func anEarlierEmailInTheOpenConversationOpensOut() async throws {
        let service = ControlledService([thread("a", inbox, inbox)]), store = await opened(service)
        store.open(try find("a", store))
        await store.settle()
        #expect(store.reading?.expanded == ["a1"])
        store.showSender(sam)
        await store.settle()
        store.open(try #require(store.sender?.emails?.first))
        #expect(store.sender == nil && store.openThread?.id == "a" && store.reading?.expanded == ["a0", "a1"])
    }

    /// Marked read a moment ago, but Gmail's answer was on its way before that.
    @Test func recentEmailsFollowYourOwnChanges() async throws {
        let service = ControlledService([thread("a", unread), thread("b", unread)]), store = await opened(service)
        await service.history.close()
        store.showSender(sam)
        await service.history.waitForArrival()
        store.setRead(true, [try find("a", store)])
        await eventually { await service.labels(of: "a0") == inbox && store.waitingChanges == 0 }
        await service.changing.close()
        // This one is still on its way when the answer comes.
        store.setRead(true, [try find("b", store)])
        await service.changing.waitForArrival(2)
        await service.history.open()
        await eventually { store.sender?.emails != nil }
        #expect(store.sender?.emails?.map(\.isUnread) == [false, false])
        await service.changing.open()
        await store.settle()
        #expect(store.sender?.emails?.map(\.isUnread) == [false, false])
        store.bin([try find("b", store)])
        #expect(store.sender?.emails?.map(\.id) == ["a0"])
        await store.settle()
    }

    // MARK: Trouble

    @Test(arguments: [MailError.offline, .signInExpired])
    func aFailureIsShownAndCanBeTriedAgain(error: MailError) async throws {
        let service = ControlledService([thread("a", inbox)]), store = await opened(service)
        await service.failHistory(error)
        store.showSender(sam)
        await store.settle()
        #expect(store.sender?.errorText == error.errorDescription && store.sender?.emails == nil && store.needsSignIn == error.needsSignIn)
        await service.failHistory(nil)
        if error.needsSignIn { store.signedInAgain(using: service) } else { store.loadSender() }
        await store.settle()
        #expect(store.sender?.errorText == nil && store.sender?.emails?.count == 1 && !store.needsSignIn)
    }

    @Test func aSlowAnswerCannotFillAnotherProfile() async throws {
        let service = ControlledService([thread("a", inbox), thread("b", inbox)])
        await service.setSender("b@example.com", of: "b0")
        let store = await opened(service)
        await service.history.close()
        store.showSender(sam)
        await service.history.waitForArrival()
        store.sender = nil
        await service.failHistory(.offline)
        store.showSender(MailContact(name: "B", address: "b@example.com"))
        await service.history.open()
        await store.settle()
        #expect(store.sender?.emails == nil && store.sender?.errorText != nil)
    }

    // MARK: Writing to them

    @Test func writingToASenderWaitsForTheProfileToClose() async throws {
        let store = await opened(ControlledService([thread("a", inbox)]))
        store.settings.usesSignature = true
        store.settings.signature = "Me"
        store.showSender(sam)
        store.composeToSender()
        #expect(store.sender == nil && store.draft == nil)
        store.leftSender()
        #expect(store.draft?.to == "a@example.com" && store.draft?.isReply == false && store.draft?.isSigned == true)
        store.draft = nil
        store.leftSender()
        #expect(store.draft == nil)
        await store.settle()
    }

    @Test func sampleSendersHaveTheirOwnHistory() async throws {
        let store = await opened(SampleMailService()), maya = try #require(store.threads.first?.from)
        #expect(maya == MailContact(name: "Maya Fernandes", address: "maya.fernandes@example.com"))
        store.showSender(maya)
        await store.settle()
        #expect(store.sender?.emails?.map(\.subject) == ["Saturday dinner?", "Harbour walk on Sunday", "Sam's birthday present"])
        store.open(try #require(store.sender?.emails?.last))
        await store.settle()
        #expect(store.reading?.messages?.first?.from == maya)
    }
}
