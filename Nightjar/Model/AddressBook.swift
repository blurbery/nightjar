import Foundation

/// An email you sent: who to, and when.
struct SentEmail: Hashable, Sendable {
    let people: [MailContact], date: Date
}

/// People you have written to, for offering their address as you type. Held in memory only.
struct AddressBook: Equatable, Sendable {
    private struct Person: Equatable { var name: String? = nil, named = Date.distantPast, address: String, count = 0, last = Date.distantPast, words: [String] = [] }
    private var people: [String: Person] = [:]

    mutating func add(_ email: SentEmail) {
        var seen: Set<String> = []
        for contact in email.people where MailContact.isAddress(contact.address) && seen.insert(contact.address.lowercased()).inserted {
            var person = people[contact.address.lowercased()] ?? Person(address: contact.address)
            person.count += 1
            if email.date >= person.last { (person.last, person.address) = (email.date, contact.address) }
            // Many emails carry only the address, so the newest real name is kept.
            if !contact.name.isEmpty, !contact.name.contains("@"), email.date >= person.named { (person.name, person.named) = (contact.name, email.date) }
            person.words = Self.words(person.name ?? "") + Self.words(person.address).dropLast()
            people[contact.address.lowercased()] = person
        }
    }

    /// Who you may mean, from the start of any word in their name or address. The ones you write to most come first.
    func matches(_ typed: String, leavingOut chosen: [String] = [], most: Int = 4) -> [MailContact] {
        let typed = Self.plain(typed.trimmingCharacters(in: .whitespaces)), chosen = Set(chosen.map { $0.lowercased() })
        guard !typed.isEmpty else { return [] }
        return people.filter { key, person in
            // Nothing to offer once it has been typed in full.
            !chosen.contains(key) && key != typed && (key.hasPrefix(typed) || person.words.contains { $0.hasPrefix(typed) } || person.name.map { Self.plain($0).hasPrefix(typed) } == true)
        }.values.sorted { ($0.count, $0.last, $1.address) > ($1.count, $1.last, $0.address) }.prefix(most).map { MailContact(name: $0.name ?? $0.address, address: $0.address) }
    }

    /// Without capitals or accents, so "jose" finds "José".
    private static func plain(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
    private static func words(_ text: String) -> [String] { plain(text).split { !$0.isLetter && !$0.isNumber }.map(String.init) }
}

/// Who is offered under an address field. Rows never change or move while nothing is being typed, because the address book
/// can still be filling, and a tap could then land on someone else.
struct Suggestions {
    private(set) var people: [MailContact] = []

    mutating func typed(_ text: String, from book: AddressBook, leavingOut chosen: [String]) { people = book.matches(text, leavingOut: chosen) }

    /// The book has grown. Only an empty list can be filled.
    mutating func learned(_ text: String, from book: AddressBook, leavingOut chosen: [String]) {
        if people.isEmpty { typed(text, from: book, leavingOut: chosen) }
    }
}
