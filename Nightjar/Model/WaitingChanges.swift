import Foundation

/// Something being marked as read, as it is kept in case the app closes before Gmail has it. It has Gmail's IDs for emails
/// and labels, and nothing that says who an email is from or what is in it.
///
/// Only this is ever kept. An email could have been restored or moved on another device since, so sending an old
/// archive, delete or Undo again could go against what the person did last.
struct WaitingRead: Codable, Equatable, Sendable {
    /// For everything in a view, which is looked for again: what was unread there, by conversation, when this was asked for.
    struct Everything: Codable, Equatable, Sendable { let box: Mailbox, pressed: Date, expected: [String: Set<String>] }
    let asked: Date
    var everything: Everything?
    /// For emails that were chosen: those still to be marked.
    var messages: Set<String> = []
    /// For everything in a view: those already done, or marked unread again since.
    var except: Set<String> = []

    /// After this it has probably been dealt with somewhere else.
    var isOld: Bool { abs(asked.timeIntervalSinceNow) > 86_400 }
}

/// Keeps what is being marked as read, so closing the app doesn't lose it. Each account has a file of its own.
///
/// It is written before anything else happens, so whoever reads it next finds what was asked for last.
@MainActor
final class WaitingChanges {
    static let shared = WaitingChanges(folder: .applicationSupportDirectory.appending(path: "Waiting", directoryHint: .isDirectory))

    private let folder: URL
    private func file(for address: String) -> URL { folder.appending(path: "read-" + address.accountID, directoryHint: .notDirectory) }

    init(folder: URL) { self.folder = folder }

    /// Nothing left to send removes the file.
    func keep(_ reads: [WaitingRead], of address: String) {
        guard !reads.isEmpty else { return clear(for: address) }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(reads) else { return }
        var folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        // Changes are still sent for a moment after the device is locked, and what is left has to be written then.
        try? data.write(to: file(for: address), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Nil if they can't be read yet, which is not the same as there being none.
    func find(for address: String) -> [WaitingRead]? {
        let file = file(for: address)
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return [] }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return ((try? PropertyListDecoder().decode([WaitingRead].self, from: data)) ?? []).filter { !$0.isOld }
    }

    func clear(for address: String) {
        let file = file(for: address)
        // If it can't be removed, at least there is nothing in it.
        do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {} catch { try? Data().write(to: file) }
    }
}
