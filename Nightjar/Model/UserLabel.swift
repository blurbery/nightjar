import Foundation

/// Why a label can't have the name that was typed.
enum LabelProblem: LocalizedError, Equatable {
    case empty, tooLong, badSlash, insideItself, taken(String), refused, gone
    /// Some labels inside it have their new names, but not all.
    case halfRenamed(String)

    var errorDescription: String? {
        switch self {
        case .empty: "Type a name first."
        case .tooLong: "That's too long. Gmail allows \(UserLabel.longestName) characters."
        case .badSlash: "A slash puts one label inside another, so it needs a name on both sides."
        case .insideItself: "A label can't go inside itself while it has others in it."
        case .taken(let name): "You already have a label called “\(name)”."
        case .refused: "Gmail doesn't allow that name. It keeps some for itself, such as Inbox and Spam."
        case .gone: "That label has been deleted in Gmail."
        case .halfRenamed(let reason): "Only some of the labels inside it were renamed. \(reason) Rename it again to finish."
        }
    }
}

extension UserLabel {
    static let longestName = 225
    private static let reserved = ["Inbox", "Spam", "Trash", "Sent", "Draft", "Starred", "Unread", "Important", "Chat"]

    static func sorted(_ labels: [UserLabel]) -> [UserLabel] { labels.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

    /// Gmail treats "Work" and "work" as the same name.
    func isNamed(_ name: String) -> Bool { self.name.compare(name, options: .caseInsensitive) == .orderedSame }

    /// What to call a new label: the name as typed, without spaces around it.
    static func name(from typed: String, among labels: [UserLabel]) throws -> String {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw LabelProblem.empty }
        guard name.count <= longestName else { throw LabelProblem.tooLong }
        guard name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.allSatisfy(\.isWhitespace) }) else { throw LabelProblem.badSlash }
        guard !reserved.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { throw LabelProblem.refused }
        if let other = labels.first(where: { $0.isNamed(name) }) { throw LabelProblem.taken(other.name) }
        return name
    }

    /// The labels inside this one. Gmail nests by name alone, so "Work/Clients" is inside "Work".
    func nested(in labels: [UserLabel]) -> [UserLabel] { labels.filter { $0.name.range(of: name + "/", options: [.anchored, .caseInsensitive]) != nil } }

    /// Every label that changes when this one is renamed, with its new name, in the order to change them.
    ///
    /// This one goes last. If something fails on the way, it still has its old name, so renaming it again finishes the rest.
    func renamed(to typed: String, among labels: [UserLabel]) throws -> [UserLabel] {
        let inside = nested(in: labels), moving = Set(([self] + inside).map(\.id)), others = labels.filter { !moving.contains($0.id) }
        let new = try Self.name(from: typed, among: others)
        guard new != name else { return [] }
        // If that stopped halfway, there would be no telling which had moved already.
        guard inside.isEmpty || new.range(of: name + "/", options: [.anchored, .caseInsensitive]) == nil else { throw LabelProblem.insideItself }
        var waiting = try inside.map { UserLabel(id: $0.id, name: try Self.name(from: new + $0.name.dropFirst(name.count), among: others)) } + [UserLabel(id: id, name: new)]
        var ordered: [UserLabel] = []
        while !waiting.isEmpty {
            // One whose new name is still in use by another has to wait for that one to change.
            let next = waiting.firstIndex { item in !waiting.contains { other in other.id != item.id && labels.first { $0.id == other.id }?.isNamed(item.name) == true } } ?? 0
            ordered.append(waiting.remove(at: next))
        }
        return ordered
    }
}

/// A label being named: a new one, or one you already have. Here, not in a view, so folding the Duo keeps the card open.
struct LabelNaming {
    var label: UserLabel?
    /// What to do with the label once it exists, such as moving the email it was made for.
    var then: @MainActor (UserLabel) -> Void = { _ in }
}
