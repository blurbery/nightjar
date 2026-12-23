import Foundation
import Testing
@testable import OpalMail

@MainActor
struct UnfinishedEmailTests {
    private func folder() -> URL { .temporaryDirectory.appending(path: "unfinished-\(UUID().uuidString)", directoryHint: .isDirectory) }
    private func isKept(_ folder: URL) -> Bool { (try? FileManager.default.contentsOfDirectory(atPath: folder.path()))?.isEmpty == false }
    private func opened(_ folder: URL, _ service: ControlledService = ControlledService([]), as address: String = "me@example.com") async -> MailStore {
        let store = MailStore(service: service, address: address, retryDelay: .seconds(600), unfinished: UnfinishedEmail(folder: folder))
        await store.start()
        await store.settle()
        return store
    }

    /// Everything about it, because any part left out would be lost without a word.
    private var everything: Draft {
        var draft = Draft(to: "a@example.com, half", cc: "b@example.com", bcc: "c@example.com", subject: "Héllo", body: "One\n\nTwo", quoted: "> Old")
        draft.rich = RichText(paragraphs: [.init(runs: [.init(text: "One", style: .init(isBold: true, size: 28, color: 0x6B45E8, font: "Georgia"))], alignment: .center), .init(), .init(runs: [.init(text: "Two")], indent: 1, list: .decimal)])
        draft.files = [DraftFile(name: "a.jpg", type: "image/jpeg", data: Data((0..<200).map { UInt8($0) }), preview: Data([1]), contentID: "x")]
        draft.isForward = true
        draft.original = ForwardedHTML(header: "From: A", html: "<table></table>", pictures: [DraftFile(name: "p.png", type: "image/png", data: Data([9]))])
        draft.incoming = .init(messageID: "m", files: [MailAttachment(name: "b.pdf", size: 3, type: "application/pdf", position: 2, attachmentID: "z")], pictures: [2])
        (draft.warning, draft.isSigned, draft.threadID, draft.savedID, draft.savedMessageID) = ("Look", true, "t", "d", "dm")
        draft.lostFiles = 2
        (draft.from, draft.inReplyTo, draft.references, draft.mayHaveSent) = (MailContact(name: "Me", address: "me@example.com"), "<1@x>", "<0@x>", true)
        return draft
    }

    @Test func anEmailComesBackWhole() async throws {
        let folder = folder(), draft = everything
        defer { try? FileManager.default.removeItem(at: folder) }
        var store = await opened(folder)
        store.draft = draft
        await store.keepUnfinished(draft)?.value
        #expect(isKept(folder))
        // iOS closed the app, and it was opened again.
        store = await opened(folder)
        let back = try #require(store.draft)
        #expect(back.isRestored && back.hasChanges(since: back))
        var same = back
        same.isRestored = false
        #expect(String(describing: same) == String(describing: draft))
        // Still there until it is finished with, in case that happens again.
        #expect(isKept(folder))
        store.draft = nil
        #expect(!isKept(folder))
        #expect(await opened(folder).draft == nil)
    }

    @Test func nothingIsKeptOnceItIsFinishedWith() async throws {
        let folder = folder(), shelf = UnfinishedEmail(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = await opened(folder)
        store.compose()
        await store.keepUnfinished(Draft(body: "x"))?.value
        // Everything was deleted again.
        await store.keepUnfinished(nil)?.value
        #expect(!isKept(folder))
        store.draft = nil
        // No email is open, so a late call has nothing to keep.
        await store.keepUnfinished(Draft(body: "x"))?.value
        #expect(!isKept(folder))
        // Keeping it was slow, and it was sent meanwhile.
        let slow = shelf.nextTurn(for: "me@example.com")
        shelf.clear(for: "me@example.com")
        await shelf.keep(Draft(body: "Sent"), of: "me@example.com", turn: slow)
        #expect(!isKept(folder))
        // Two saves of one email, and the older takes longer.
        let older = shelf.nextTurn(for: "me@example.com"), newer = shelf.nextTurn(for: "me@example.com")
        await shelf.keep(Draft(body: "Next"), of: "me@example.com", turn: newer)
        await shelf.keep(Draft(body: "Before"), of: "me@example.com", turn: older)
        #expect(await shelf.find(for: "ME@example.com")?.body == "Next")
    }

    /// The app keeps one of these for as long as it runs, whoever is signed in.
    @Test func emailsAreStillKeptAfterSigningOutAndIn() async throws {
        let folder = folder(), shelf = UnfinishedEmail(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        for body in ["One", "Two"] {
            let store = MailStore(service: ControlledService([]), address: "me@example.com", unfinished: shelf)
            for _ in 0..<3 { store.compose(); store.draft = nil }
            store.compose()
            await store.keepUnfinished(Draft(body: body))?.value
            #expect(await shelf.find(for: "me@example.com")?.body == body)
            store.stop()
            #expect(!isKept(folder))
        }
    }

    /// The page takes a moment to go, and iOS can close the app before it does.
    @Test(arguments: [false, true]) func nothingComesBackOnceItIsSentOrSaved(isSaved: Bool) async throws {
        let folder = folder(), store = await opened(folder), draft = Draft(to: "a@example.com", body: "x")
        defer { try? FileManager.default.removeItem(at: folder) }
        store.draft = draft
        await store.keepUnfinished(draft)?.value
        #expect(isKept(folder))
        if isSaved { try await store.save(draft) } else { try await store.send(draft) }
        #expect(!isKept(folder))
        await store.keepUnfinished(draft)?.value
        #expect(!isKept(folder))
        await store.settle()
    }

    @Test func itBelongsToOneAccount() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = await opened(folder)
        store.compose()
        await store.keepUnfinished(Draft(body: "Private"))?.value
        let other = await opened(folder, as: "other@example.com")
        #expect(other.draft == nil)
        // Each has its own, and finishing one leaves the other.
        other.compose()
        await other.keepUnfinished(Draft(body: "Other"))?.value
        #expect(await opened(folder).draft?.body == "Private")
        #expect(await opened(folder, as: "Other@example.com").draft?.body == "Other")
        other.draft = nil
        #expect(await opened(folder, as: "other@example.com").draft == nil)
        #expect(await opened(folder).draft?.body == "Private")
        // The address can't be seen from outside.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path()).allSatisfy { !$0.contains("example") })
        // Signing out.
        store.stop()
        #expect(!isKept(folder))
        await store.keepUnfinished(Draft(body: "Private"))?.value
        #expect(!isKept(folder))
    }

    /// Earlier versions kept only one, under one name.
    @Test func anEmailKeptByAnEarlierVersionComesBack() async throws {
        let folder = folder(), old = folder.appending(path: "email")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = await opened(folder)
        store.compose()
        await store.keepUnfinished(Draft(body: "Before"))?.value
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: folder.path()).first)
        try FileManager.default.moveItem(at: folder.appending(path: name), to: old)
        #expect(await opened(folder).draft?.body == "Before")
        #expect(!FileManager.default.fileExists(atPath: old.path()) && isKept(folder))
        // Someone else's.
        try FileManager.default.moveItem(at: folder.appending(path: name), to: old)
        #expect(await opened(folder, as: "other@example.com").draft == nil)
        #expect(!isKept(folder))
    }

    @Test func leavingTheAppWaitsForWhatIsOnItsWay() async throws {
        let service = ControlledService([]), store = await opened(folder(), service)
        await service.sending.close()
        let sending = Task { try await store.send(Draft(to: "a@example.com")) }
        await service.sending.waitForArrival()
        var isDone = false
        let leaving = Task { await store.finishSending(); isDone = true }
        try await Task.sleep(for: .milliseconds(250))
        #expect(!isDone)
        await service.sending.open()
        try await sending.value
        await leaving.value
        #expect(isDone)
        await store.settle()
    }
}
