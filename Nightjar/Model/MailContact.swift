import Foundation

struct MailContact: Hashable, Codable, Sendable {
    let name: String
    let address: String

    static func isAddress(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Za-z0-9.!#$%&'*+\/=?^_`{|}~-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+/) != nil
    }

    /// Capital letters don't make an address different.
    func isAt(_ address: String) -> Bool { !address.isEmpty && self.address.caseInsensitiveCompare(address) == .orderedSame }

    static let unknown = MailContact(name: "(Unknown sender)", address: "")

    /// Reads a `To`, `Cc`, `From` or `Reply-To` header.
    ///
    /// Only the real address of each person counts. A name such as `"old@example.com" <new@example.com>`
    /// must never add `old@example.com` to a reply. `isComplete` is false if anyone couldn't be read with
    /// certainty, so that a reply can ask instead of guessing.
    static func parse(_ header: String?) -> (contacts: [MailContact], isComplete: Bool) {
        var contacts: [MailContact] = [], isComplete = true
        var text = "", address: String?, hasQuotes = false
        var inQuotes = false, inAngle = false, escaped = false, commentDepth = 0

        func finish() {
            defer { text = ""; address = nil; hasQuotes = false }
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard address != nil || !name.isEmpty || hasQuotes else { return }
            let found = (address ?? name).trimmingCharacters(in: .whitespacesAndNewlines)
            // Quotes without a separate address are either a bare name or an unusual address. Neither is safe to use.
            guard isAddress(found), address != nil || !hasQuotes else { isComplete = false; return }
            contacts.append(MailContact(name: address == nil || name.isEmpty ? found : name, address: found))
        }

        for character in header ?? "" {
            if escaped {
                if commentDepth == 0 { text.append(character) }
                escaped = false
            } else if character == "\\", inQuotes || commentDepth > 0 {
                escaped = true
            } else if commentDepth > 0 {
                commentDepth += character == "(" ? 1 : character == ")" ? -1 : 0
            } else if character == "\"", !inAngle {
                inQuotes.toggle()
                hasQuotes = true
            } else if inQuotes {
                if address != nil { isComplete = false }
                text.append(character)
            } else if inAngle {
                if character == ">" { inAngle = false } else { address?.append(character) }
            } else {
                switch character {
                case "(": commentDepth = 1
                case "<":
                    if address != nil { isComplete = false }
                    inAngle = true
                    address = ""
                case ",", ";": finish()
                case ":": text = ""; hasQuotes = false // The name of a group, such as "Team: a@example.com;"
                default:
                    // Words after an address, such as "Al <al@example.com> bo@example.com", may be someone else.
                    if address != nil, !character.isWhitespace { isComplete = false }
                    text.append(character)
                }
            }
        }
        if inQuotes || inAngle || commentDepth > 0 { return (contacts, false) }
        finish()
        return (contacts, isComplete)
    }

    static func list(_ header: String?) -> [MailContact] { parse(header).contacts }
}
