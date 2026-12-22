import Foundation
import Testing
@testable import OpalMail

private func thread(_ id: String, _ labels: [Set<String>]) -> MailThread {
    MailThread(id: id, sender: "A", subject: "B", snippet: "", date: .now, messages: labels.enumerated().map { MessageRef(id: "\(id)-\($0)", labels: $1) })
}

private let client = GoogleConfig(clientID: "123-abc.apps.googleusercontent.com")!

struct GmailParsingTests {
    @Test func contactNames() {
        #expect(MailContact("\"Maya Fernandes\" <maya@example.com>") == MailContact("Maya Fernandes <maya@example.com>"))
        #expect(MailContact("<a@example.com>").name == "a@example.com")
        #expect(MailContact("a@example.com").address == "a@example.com")
        #expect(MailContact(nil).name == "(Unknown sender)")
    }

    @Test func nestedBodiesAndAttachments() throws {
        let html = Data("<p>Café</p>".utf8).base64URL, latin = Data([0x43, 0x61, 0x66, 0xE9]).base64URL
        let json = """
        {"id":"m","labelIds":["INBOX"],"internalDate":"1700000000000","payload":{"mimeType":"multipart/mixed","headers":[{"name":"from","value":"X <x@example.com>"}],"parts":[
        {"mimeType":"multipart/alternative","parts":[{"mimeType":"text/plain","headers":[{"name":"Content-Type","value":"text/plain; charset=ISO-8859-1"}],"body":{"data":"\(latin)"}},{"mimeType":"text/html","body":{"data":"\(html)"}}]},
        {"mimeType":"text/plain","filename":"notes.txt","body":{"size":12,"attachmentId":"z"}}]}}
        """
        let message = MailMessage(try JSONDecoder().decode(GmailMessage.self, from: Data(json.utf8)))
        #expect(message.text == "Café")
        #expect(message.html == "<p>Café</p>")
        #expect(message.sender == "X")
        #expect(message.attachments == [MailAttachment(name: "notes.txt", size: 12)])
    }

    @Test func previewsAreUnescapedOnce() { #expect("Fish &amp; chips &#39;n&#39; &amp;lt;".unescapingHTML == "Fish & chips 'n' &lt;") }
}

struct HTMLMessageTests {
    @Test @MainActor func imagesStayBlockedUntilAsked() {
        #expect(HTMLMessage.page("", loadsImages: false).contains("img-src data:;"))
        #expect(HTMLMessage.page("", loadsImages: true).contains("img-src data: https: http:;"))
    }

    @Test @MainActor func onlyUncolouredEmailsFollowDarkMode() {
        #expect(HTMLMessage.followsDarkMode("<div>Hello <b>there</b></div>"))
        #expect(!HTMLMessage.followsDarkMode("<td BGCOLOR = '#fff'>") && !HTMLMessage.followsDarkMode("<p style='color:#000'>"))
    }
}

struct DraftTests {
    private let message = MailMessage(id: "m", sender: "Maya", senderAddress: "maya@example.com", recipients: "Me <ME@example.com>, Tom <tom@example.com>", date: .now,
                                      text: "Hi\nthere", html: nil, attachments: [], copied: "leo@example.com", messageID: "<2@x>", references: "<1@x>")

    @Test func encodesUnicodeAndKeepsHeadersOnOneLine() throws {
        let draft = Draft(to: "a@example.com; b@example.com", subject: "Café\r\nBcc: spy@example.com", body: "Olá 👋")
        let lines = draft.encoded.components(separatedBy: "\r\n")
        #expect(lines[0] == "To: a@example.com, b@example.com")
        #expect(!lines.contains { $0.hasPrefix("Bcc") })
        let word = try #require(lines.first { $0.hasPrefix("Subject: ") }?.firstMatch(of: /B\?(.+)\?=/)?.1)
        #expect(String(decoding: Data(base64Encoded: String(word))!, as: UTF8.self) == "Café Bcc: spy@example.com")
        #expect(String(decoding: Data(base64Encoded: lines.last!)!, as: UTF8.self) == "Olá 👋")
    }

    @Test func onlyRealAddressesCanBeSent() {
        #expect(Draft(to: "a@example.com, b@mail.example.com").isValid)
        #expect(!Draft(to: "").isValid && !Draft(to: "maya").isValid && !Draft(to: "a@example.com, oops").isValid)
    }

    @Test func replyGoesToTheRightPeople() {
        let one = Draft.reply(to: message, subject: "Dinner", threadID: "t", ownAddress: "me@example.com", all: false)
        #expect(one.to == "maya@example.com" && one.cc.isEmpty && one.subject == "Re: Dinner")
        #expect(one.inReplyTo == "<2@x>" && one.references == "<1@x> <2@x>" && one.body.isEmpty && one.fullBody.hasSuffix("> Hi\n> there"))
        #expect(Draft.reply(to: message, subject: "Re: Dinner", threadID: "t", ownAddress: "me@example.com", all: true).cc == "tom@example.com, leo@example.com")
        let own = Draft.reply(to: message, subject: "Dinner", threadID: "t", ownAddress: "maya@example.com", all: false)
        #expect(own.to == "ME@example.com, tom@example.com")
    }

    @Test @MainActor func sampleMailAppearsInSent() async throws {
        let store = MailStore(service: SampleMailService())
        await store.start()
        try await store.send(Draft(to: "a@example.com", subject: "Hello"))
        store.show(.sent)
        await store.settled()
        #expect(store.threads.map(\.subject) == ["Hello"])
    }
}

struct SignInTests {
    @Test func redirectUsesReversedClientID() { #expect(client.redirectURI == "com.googleusercontent.apps.123-abc:/oauth2redirect") }
    @Test func placeholderClientIDIsRefused() {
        #expect(GoogleConfig(clientID: "") == nil)
        #expect(GoogleConfig(clientID: "000000000000-example.apps.googleusercontent.com") == nil)
    }
    @Test func replyMustMatchTheRequest() {
        let request = SignInRequest(config: client)
        #expect(request.code(from: URL(string: "\(client.redirectURI)?state=\(request.state)&code=ok")!) == "ok")
        #expect(request.code(from: URL(string: "\(client.redirectURI)?state=other&code=bad")!) == nil)
    }
}

struct MailboxTests {
    @Test func unreadFilterForPrimary() {
        #expect(GmailService.filter(.primary, unread: true).compactMap(\.value) == ["INBOX", "CATEGORY_PERSONAL", "UNREAD"])
    }
    @Test func archivedMailLeavesCategories() {
        #expect(!Mailbox.primary.contains(thread("a", [["CATEGORY_PERSONAL"]])))
        #expect(Mailbox.allMail.contains(thread("a", [["CATEGORY_PERSONAL"]])))
        #expect(!Mailbox.starred.contains(thread("a", [["STARRED", "TRASH"]])))
    }
    @Test func undoRestoresOnlyWhatChanged() {
        let mixed = [thread("a", [["INBOX", "UNREAD"], ["INBOX"]])]
        #expect(mixed.restores(undoing: LabelChange(remove: ["UNREAD"])) == [LabelRestore(messageIDs: ["a-0"], change: LabelChange(add: ["UNREAD"]))])
    }
}

@MainActor
struct MailStoreTests {
    private func opened(_ service: any MailService = SampleMailService()) async -> MailStore {
        let store = MailStore(service: service)
        await store.start()
        return store
    }

    @Test func markAllReadClearsTheViewAndUndoes() async {
        let store = await opened()
        #expect(store.unread?.value == 3)
        await store.markAllRead()
        #expect(store.unread?.value == 0 && !store.threads.contains(where: \.isUnread))
        store.toast?.undo?()
        await store.refresh()
        #expect(store.unread?.value == 3)
    }

    @Test func archiveAndBinSelectionThenUndo() async {
        let store = await opened()
        let before = store.threads
        for act in [MailStore.archive, MailStore.bin] {
            store.toggleSelection(before[0])
            store.toggleSelectAll()
            #expect(store.allSelected)
            act(store)(store.targets)
            #expect(store.threads.isEmpty && !store.isSelecting)
            await store.refresh()
            #expect(store.threads.isEmpty)
            store.toast?.undo?()
            await store.refresh()
            #expect(store.threads == before)
        }
    }

    @Test func openingMarksReadAndKeepsItListed() async {
        let store = await opened()
        store.open(store.threads[0])
        #expect(store.openThread?.isUnread == false && store.threads.count == 7 && store.unread?.value == 2)
    }

    @Test func movingChangesCategory() async {
        let store = await opened()
        store.move([store.threads[0]], to: .social)
        #expect(store.threads.count == 6)
        store.show(.social)
        await store.settled()
        #expect(store.threads.contains { $0.sender == "Maya Fernandes" })
    }

    @Test func failedChangeIsPutBack() async {
        let store = await opened(FailingService())
        let before = store.threads
        store.archive([before[0]])
        #expect(store.threads.count == before.count - 1)
        await store.refresh()
        #expect(store.threads == before)
        #expect(store.toast?.undo == nil)
    }
}

private extension MailStore {
    /// Waits until every refresh in progress has finished.
    func settled() async {
        await refresh()
        while isLoading { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

/// Reads like the sample mailbox but refuses every change.
private struct FailingService: MailService {
    let sample = SampleMailService()
    func address() async -> String { await sample.address() }
    func labels() async -> [UserLabel] { await sample.labels() }
    func threads(in mailbox: Mailbox, pageToken: String?) async -> ThreadPage { await sample.threads(in: mailbox, pageToken: pageToken) }
    func search(_ text: String, pageToken: String?) async -> ThreadPage { await sample.search(text, pageToken: pageToken) }
    func messages(in threadID: String) async throws -> [MailMessage] { try await sample.messages(in: threadID) }
    func unreadCount(in mailbox: Mailbox) async -> UnreadCount { await sample.unreadCount(in: mailbox) }
    func unreadMessageIDs(in mailbox: Mailbox) async -> [String] { await sample.unreadMessageIDs(in: mailbox) }
    func modify(messageIDs: [String], change: LabelChange) async throws { throw MailError.server(500) }
    func trash(threadID: String) async throws { throw MailError.server(500) }
    func untrash(threadID: String) async throws { throw MailError.server(500) }
    func send(_ draft: Draft) async throws { throw MailError.server(500) }
}
