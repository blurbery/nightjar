import Foundation
import Testing
@testable import OpalMail

@MainActor
struct UnfinishedEmailTests {
    private func folder() -> URL { .temporaryDirectory.appending(path: "unfinished-\(UUID().uuidString)", directoryHint: .isDirectory) }
    private func isKept(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: "email").path()) }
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
        (draft.from, draft.inReplyTo, draft.references, draft.mayHaveSent) = (MailContact(name: "Me", address: "me@example.com"), "<1@x>", "<0@x>", true)
        return draft
    }

    @Test func anEmailComesBackWhole() async throws {
        let folder = folder(), draft = everything
        defer { try? FileManager.default.removeItem(at: folder) }
        var store = await opened(folder)
        store.draft = draft
        await store.keepUnfinished(draft)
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
        await store.keepUnfinished(Draft(body: "x"))
        // Everything was deleted again.
        await store.keepUnfinished(nil)
        #expect(!isKept(folder))
        store.draft = nil
        // No email is open, so a late call has nothing to keep.
        await store.keepUnfinished(Draft(body: "x"))
        #expect(!isKept(folder))
        // Keeping it was slow, and it was sent meanwhile.
        shelf.clear(through: 3)
        await shelf.keep(Draft(body: "Sent"), of: "me@example.com", turn: 3)
        #expect(!isKept(folder))
        await shelf.keep(Draft(body: "Next"), of: "me@example.com", turn: 4)
        #expect(await shelf.find(for: "ME@example.com")?.body == "Next")
    }

    @Test func itBelongsToOneAccount() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = await opened(folder)
        store.compose()
        await store.keepUnfinished(Draft(body: "Private"))
        #expect(await opened(folder, as: "other@example.com").draft == nil)
        #expect(!isKept(folder))
        await store.keepUnfinished(Draft(body: "Private"))
        // Signing out.
        store.stop()
        #expect(!isKept(folder))
        await store.keepUnfinished(Draft(body: "Private"))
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
