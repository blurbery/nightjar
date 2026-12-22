import Foundation

struct MailContact: Hashable, Sendable {
    let name: String
    let address: String

    static func isAddress(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Za-z0-9.!#$%&'*+\/=?^_`{|}~-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+/) != nil
    }

    static let unknown = MailContact(name: "(Unknown sender)", address: "")

    /// Reads a `To`, `Cc`, `From` or `Reply-To` header.
    ///
    /// Only the real address of each person counts. A name such as `"old@example.com" <new@example.com>`
    /// must never add `old@example.com` to a reply. Anything without a valid address is dropped.
    static func list(_ header: String?) -> [MailContact] {
        var contacts: [MailContact] = [], text = "", address: String?
        var inQuotes = false, inAngle = false, escaped = false, commentDepth = 0

        func finish() {
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let found = (address ?? name).trimmingCharacters(in: .whitespacesAndNewlines)
            if isAddress(found) { contacts.append(MailContact(name: address == nil || name.isEmpty ? found : name, address: found)) }
            text = ""
            address = nil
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
            } else if inQuotes {
                text.append(character)
            } else if inAngle {
                if character == ">" { inAngle = false } else { address?.append(character) }
            } else {
                switch character {
                case "(": commentDepth = 1
                case "<": inAngle = true; address = ""
                case ",", ";": finish()
                case ":": text = "" // The name of a group, such as "Team: a@example.com;"
                default: text.append(character)
                }
            }
        }
        finish()
        return contacts
    }
}
