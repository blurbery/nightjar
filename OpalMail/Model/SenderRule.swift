import Foundation

/// A Gmail filter that sends new email from one address to a category or a label. Gmail keeps it, so it works with
/// the app closed.
struct SenderRule: Identifiable, Hashable, Sendable {
    /// Gmail's own ID. Empty until Gmail has made it.
    var id = ""
    let address: String
    /// The category or label it adds.
    let labelID: String
    /// Labels take email out of the inbox, and categories sort what is in it.
    let skipsInbox: Bool

    init(id: String = "", address: String, labelID: String, skipsInbox: Bool) {
        self.id = id
        self.address = address
        self.labelID = labelID
        self.skipsInbox = skipsInbox
    }

    init?(from address: String, to box: Mailbox) {
        guard MailContact.isAddress(address), let labelID = box.destination else { return nil }
        self.init(address: address, labelID: labelID, skipsInbox: box.category == nil)
    }

    var box: Mailbox { Mailbox.movable.first { $0.category == labelID } ?? .label(id: labelID) }
    func isFor(_ address: String) -> Bool { MailContact(name: "", address: self.address).isAt(address) }
    func does(_ other: SenderRule) -> Bool { isFor(other.address) && labelID == other.labelID && skipsInbox == other.skipsInbox }

    /// Reads one of Gmail's filters. Nil unless all it does is send one exact address to one place, so no other filter
    /// the person has made is ever listed, changed or deleted here.
    init?(filter: [String: Any]) {
        func filled(_ part: Any?) -> [String: Any] {
            (part as? [String: Any] ?? [:]).filter { key, value in
                switch value {
                // Gmail's way of saying nothing, but only here. In a subject, for one, it would be a real word to look for.
                case let text as String: !text.isEmpty && !(key == "sizeComparison" && ["sizeComparisonUnspecified", "unspecified"].contains(text))
                case let list as [Any]: !list.isEmpty
                // Numbers and yes or no.
                case let number as NSNumber: number != 0
                default: !(value is NSNull)
                }
            }
        }
        let criteria = filled(filter["criteria"]), action = filled(filter["action"]), removed = action["removeLabelIds"] as? [String] ?? []
        guard let id = filter["id"] as? String, Set(criteria.keys) == ["from"], let address = criteria["from"] as? String, MailContact.isAddress(address),
              Set(action.keys).isSubset(of: ["addLabelIds", "removeLabelIds"]), let added = action["addLabelIds"] as? [String], added.count == 1, let labelID = added.first,
              removed.isEmpty || removed == [GmailLabel.inbox], GmailLabel.categories.contains(labelID) || !GmailLabel.others.contains(labelID) else { return nil }
        self.init(id: id, address: address, labelID: labelID, skipsInbox: !removed.isEmpty)
    }
}

extension Mailbox {
    /// The label that puts email here. Nil for views that email can't be sent to.
    var destination: String? { if case .label(let id) = self { id } else { category } }

    /// What sending someone's existing email here changes. A category sorts the inbox, so it is only for email in it.
    var move: LabelChange? {
        guard let destination else { return nil }
        return LabelChange(add: [destination], remove: category == nil ? [GmailLabel.inbox] : Set(GmailLabel.categories).subtracting([destination]))
    }
}
