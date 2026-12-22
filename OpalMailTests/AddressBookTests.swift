import Foundation
import Testing
@testable import OpalMail

@MainActor
struct AddressBookTests {
    private func person(_ name: String, _ address: String) -> MailContact { MailContact(name: name, address: address) }
    private func day(_ number: Double) -> Date { Date(timeIntervalSince1970: number * 86_400) }
    private var book: AddressBook {
        var book = AddressBook()
        for (number, people) in [[person("José Reyes", "jr@oakfield.example")], [person("sam@example.com", "sam@example.com")], [person("Sam Okafor", "SAM@example.com")], [person("Samira", "work.samira@example.org"), person("", "not an address")]].enumerated() {
            book.add(SentEmail(people: people, date: day(Double(number))))
        }
        return book
    }

    @Test(arguments: [("s", ["SAM@example.com", "work.samira@example.org"]), ("OKA", ["SAM@example.com"]), ("sam ok", ["SAM@example.com"]), ("jose", ["jr@oakfield.example"]), ("oak", ["jr@oakfield.example"]), ("sam@ex", ["SAM@example.com"]),
                      ("com", []), ("", []), ("  ", []), ("am", []), ("sam@example.com", []), ("zoe", [])])
    func findsPeopleFromTheStartOfAnyWord(typed: String, found: [String]) { #expect(book.matches(typed).map(\.address) == found) }

    @Test func whoYouWriteToMostComesFirst() {
        var book = book
        #expect(book.matches("sam").first?.name == "Sam Okafor")
        #expect(book.matches("sam", leavingOut: ["sam@EXAMPLE.com"]).map(\.name) == ["Samira"])
        for _ in 0..<2 { book.add(SentEmail(people: [person("work.samira@example.org", "work.samira@example.org")], date: day(9))) }
        // An email with only the address doesn't lose the name.
        #expect(book.matches("sam").map(\.name) == ["Samira", "Sam Okafor"])
        for number in 0..<9 { book.add(SentEmail(people: [person("Sam \(number)", "s\(number)@example.com")], date: day(1))) }
        #expect(book.matches("sam").count == 4)
    }

    @Test func theLatestSentEmailsAreReadOnceAndCarryOnAfterAProblem() async {
        let service = SentService()
        let store = MailStore(service: service, address: "me@example.com")
        store.loadAddresses()
        store.loadAddresses()
        await store.addressesLoaded()
        #expect(store.addressBook.matches("p").map(\.address) == ["p0@example.com"])
        // The second page failed, so the next email carries on from there, and no page counts twice.
        store.loadAddresses()
        await store.addressesLoaded()
        #expect(Set(store.addressBook.matches("p").map(\.address)) == ["p0@example.com", "p1@example.com", "p2@example.com", "p3@example.com"])
        store.loadAddresses()
        await store.addressesLoaded()
        #expect(await service.asked == ["first", "1", "1", "2", "3"])
    }

    @Test func someoneYouJustWroteToIsRemembered() async throws {
        let store = MailStore(service: SampleMailService(), address: "you@example.com")
        try await store.send(Draft(to: "new@example.com, half@", cc: "copy@example.com", bcc: "blind@example.com", subject: "Hi"))
        #expect(["new", "copy", "blind"].allSatisfy { store.addressBook.matches($0).count == 1 } && store.addressBook.matches("half").isEmpty)
    }
}

/// Six pages of sent emails. The second fails the first time.
private actor SentService: MailService {
    private(set) var asked: [String] = []
    func sentEmails(pageToken: String?) throws -> (emails: [SentEmail], next: String?) {
        asked.append(pageToken ?? "first")
        if asked.count == 2 { throw MailError.offline }
        let page = Int(pageToken ?? "0") ?? 0
        return ([SentEmail(people: [MailContact(name: "", address: "p\(page)@example.com")], date: .now)], page < 5 ? "\(page + 1)" : nil)
    }
    func address() -> String { "me@example.com" }
    func labels() -> [UserLabel] { [] }
    func createLabel(_ name: String) throws -> UserLabel { throw MailError.offline }
    func renameLabel(_ id: String, to name: String) throws -> UserLabel { throw MailError.offline }
    func threads(in mailbox: Mailbox, pageToken: String?) -> ThreadPage { ThreadPage(threads: []) }
    func search(_ text: String, pageToken: String?) -> ThreadPage { ThreadPage(threads: []) }
    func recentEmails(from address: String) -> [SenderEmail] { [] }
    func messages(from address: String, before date: Date, inInbox: Bool, knowing labels: Set<String>) -> [MessageRef] { [] }
    func rules() -> [SenderRule] { [] }
    func createRule(_ rule: SenderRule) -> SenderRule { rule }
    func deleteRule(_ id: String) {}
    func messages(in threadID: String) -> [MailMessage] { [] }
    func attachment(_ file: MailAttachment, of messageID: String, progress: @escaping @Sendable (Double) -> Void) -> Data { Data() }
    func unreadCount(in mailbox: Mailbox) -> UnreadCount { UnreadCount(value: 0, hasMore: false) }
    func unreadMessageIDs(in mailbox: Mailbox, before date: Date) -> [String] { [] }
    func modify(messageIDs: [String], change: LabelChange) {}
    func send(_ draft: Draft) {}
}
