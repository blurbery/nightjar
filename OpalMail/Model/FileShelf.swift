import Foundation

/// The one place Opal Mail writes parts of an email to disk, because Quick Look and Apple's pickers need a real file.
/// Files can't be read while the device is locked, and go as soon as they are finished with. Whatever is left, such as
/// after a crash, goes when the app next starts or you sign out.
struct FileShelf: Sendable {
    static let shared = FileShelf(folder: .temporaryDirectory.appending(path: "Attachments", directoryHint: .isDirectory))
    let folder: URL

    /// Saves one file. Those saved together share a folder of their own, and none of them replaces another.
    func put(_ data: Data, named name: String, in batch: UUID) throws -> URL {
        let files = FileManager.default, place = self.place(batch)
        try files.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        // Compared without capitals, because they may be going somewhere that ignores them.
        let taken = Set(try files.contentsOfDirectory(atPath: place.path(percentEncoded: false)).map { $0.lowercased() })
        let stem = (name as NSString).deletingPathExtension, end = (name as NSString).pathExtension
        var free = name, number = 2
        while taken.contains(free.lowercased()) {
            free = "\(stem) \(number)" + (end.isEmpty ? "" : ".\(end)")
            number += 1
        }
        let url = place.appending(path: free, directoryHint: .notDirectory)
        try data.write(to: url, options: [.completeFileProtection, .withoutOverwriting])
        return url
    }

    func remove(_ batch: UUID) { try? FileManager.default.removeItem(at: place(batch)) }
    func clear() { try? FileManager.default.removeItem(at: folder) }
    private func place(_ batch: UUID) -> URL { folder.appending(path: batch.uuidString, directoryHint: .isDirectory) }
}
