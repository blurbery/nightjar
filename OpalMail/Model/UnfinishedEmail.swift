import Foundation
import Synchronization

/// Keeps the email being written when the app leaves the screen, because iOS can close it at any time after that.
/// There is only ever one, and it goes as soon as the email is sent, saved or discarded.
final class UnfinishedEmail: Sendable {
    static let shared = UnfinishedEmail(folder: .applicationSupportDirectory.appending(path: "Unfinished", directoryHint: .isDirectory))

    private struct Kept: Codable { let address: String, draft: Draft }
    private let folder: URL
    private var file: URL { folder.appending(path: "email", directoryHint: .notDirectory) }
    /// How many times it has been saved or cleared. Saving takes a moment, so an earlier one mustn't replace a newer one,
    /// or bring back an email that has been sent since. Counted here, because this outlives signing out and in again.
    private let latest = Mutex(0)

    init(folder: URL) { self.folder = folder }

    /// To ask for before keeping an email, at the moment it is as it should be kept.
    func nextTurn() -> Int {
        latest.withLock { last in
            last += 1
            return last
        }
    }

    /// Does nothing if there has been another turn since.
    @concurrent func keep(_ draft: Draft, of address: String, turn: Int) async {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(Kept(address: address, draft: draft)) else { return }
        latest.withLock { last in
            guard turn == last else { return }
            var folder = folder
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            // Can't be read while the device is locked.
            try? data.write(to: file, options: [.atomic, .completeFileProtection])
        }
    }

    /// The email kept for this account. One from any other account goes.
    @concurrent func find(for address: String) async -> Draft? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard let kept = try? PropertyListDecoder().decode(Kept.self, from: data), kept.address.lowercased() == address.lowercased() else {
            clear()
            return nil
        }
        return kept.draft
    }

    func clear() {
        latest.withLock { last in
            last += 1
            try? FileManager.default.removeItem(at: file)
        }
    }
}
