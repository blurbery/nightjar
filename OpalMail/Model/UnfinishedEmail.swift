import Foundation
import Synchronization

/// Keeps the email being written when the app leaves the screen, because iOS can close it at any time after that.
/// There is only ever one, and it goes as soon as the email is sent, saved or discarded.
final class UnfinishedEmail: Sendable {
    static let shared = UnfinishedEmail(folder: .applicationSupportDirectory.appending(path: "Unfinished", directoryHint: .isDirectory))

    private struct Kept: Codable { let address: String, draft: Draft }
    private let folder: URL
    private var file: URL { folder.appending(path: "email", directoryHint: .notDirectory) }
    /// The last email that was finished with. Saving takes a moment, and mustn't bring one back that has been sent since.
    private let finished = Mutex(0)

    init(folder: URL) { self.folder = folder }

    /// `turn` goes up with each email that is finished with.
    @concurrent func keep(_ draft: Draft, of address: String, turn: Int) async {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(Kept(address: address, draft: draft)) else { return }
        finished.withLock { last in
            guard turn > last else { return }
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

    func clear(through turn: Int = 0) {
        finished.withLock { last in
            last = max(last, turn)
            try? FileManager.default.removeItem(at: file)
        }
    }
}
