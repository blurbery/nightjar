import Foundation
import Synchronization

/// Keeps the email being written when the app leaves the screen, because iOS can close it at any time after that.
/// There is only ever one for each account, and it goes as soon as the email is sent, saved or discarded.
final class UnfinishedEmail: Sendable {
    static let shared = UnfinishedEmail(folder: .applicationSupportDirectory.appending(path: "Unfinished", directoryHint: .isDirectory))

    private struct Kept: Codable { let address: String, draft: Draft }
    private let folder: URL
    /// Named without the address, which is only inside, where it can't be read while the device is locked.
    private func file(for address: String) -> URL { folder.appending(path: "email-" + address.accountID, directoryHint: .notDirectory) }
    /// Where earlier versions kept the only one.
    private var earlier: URL { folder.appending(path: "email", directoryHint: .notDirectory) }
    /// How many times it has been saved or cleared. Saving takes a moment, so an earlier one mustn't replace a newer one,
    /// or bring back an email that has been sent since. Counted here, because this outlives signing out and in again.
    private let latest = Mutex<[String: Int]>([:])

    init(folder: URL) { self.folder = folder }

    /// To ask for before keeping an email, at the moment it is as it should be kept.
    func nextTurn(for address: String) -> Int {
        latest.withLock { last in
            last[address.accountID, default: 0] += 1
            return last[address.accountID, default: 0]
        }
    }

    /// Does nothing if there has been another turn since.
    @concurrent func keep(_ draft: Draft, of address: String, turn: Int) async {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(Kept(address: address, draft: draft)) else { return }
        latest.withLock { last in
            guard turn == last[address.accountID] else { return }
            var folder = folder
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            // Can't be read while the device is locked.
            try? data.write(to: file(for: address), options: [.atomic, .completeFileProtection])
        }
    }

    /// The email kept for this account.
    @concurrent func find(for address: String) async -> Draft? {
        let file = file(for: address)
        // An earlier version's belongs to the only account there was. It moves to its own place, or goes if this isn't that account.
        latest.withLock { _ in
            guard let data = try? Data(contentsOf: earlier) else { return }
            if Self.read(data, for: address) != nil, !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) { try? FileManager.default.moveItem(at: earlier, to: file) }
            else { try? FileManager.default.removeItem(at: earlier) }
        }
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard let draft = Self.read(data, for: address) else {
            clear(for: address)
            return nil
        }
        return draft
    }

    private static func read(_ data: Data, for address: String) -> Draft? {
        guard let kept = try? PropertyListDecoder().decode(Kept.self, from: data), kept.address.isSameAccount(as: address) else { return nil }
        return kept.draft
    }

    func clear(for address: String) {
        latest.withLock { last in
            last[address.accountID, default: 0] += 1
            try? FileManager.default.removeItem(at: file(for: address))
            try? FileManager.default.removeItem(at: earlier)
        }
    }
}
