import Foundation
import Observation
import Photos

/// Adds pictures and videos to the photo library, without being able to see what is in it.
struct PhotoSaver: Sendable {
    var isAllowed: @Sendable () async -> Bool
    var save: @Sendable (URL, MailAttachment.Media) async throws -> Void

    static let library = PhotoSaver(
        isAllowed: { [.authorized, .limited].contains(await PHPhotoLibrary.requestAuthorization(for: .addOnly)) },
        save: { url, media in
            // The file itself, so nothing about it changes.
            try await PHPhotoLibrary.shared().performChanges { PHAssetCreationRequest.forAsset().addResource(with: media == .photo ? .photo : .video, fileURL: url, options: nil) }
        })
}

/// Fetches files from received emails when asked, and hands them to Quick Look or one of Apple's pickers.
/// It belongs to the store, not a view, so folding the Duo doesn't interrupt it.
@MainActor @Observable
final class ReceivedFiles {
    enum Action: Sendable { case open, photos, files, share }
    struct Key: Hashable { let messageID: String, position: Int }
    /// What is on screen now, over the email.
    struct Shown {
        let id = UUID()
        let action: Action, urls: [URL]
    }
    private struct Job {
        let id = UUID()
        let action: Action, keys: [Key]
    }

    /// How far each file being fetched has got, from 0 to 1.
    private(set) var progress: [Key: Double] = [:]
    private(set) var thumbnails: [Key: Data] = [:]
    private(set) var shown: Shown?
    var prompt: Prompt?
    @ObservationIgnored private var job: Job?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let shelf: FileShelf
    @ObservationIgnored private let photos: PhotoSaver
    /// Says something in passing.
    @ObservationIgnored var say: (String) -> Void = { _ in }
    /// Asks to sign in again. Returns false if that has been asked already.
    @ObservationIgnored var askToSignIn: () -> Bool = { false }
    @ObservationIgnored var didClose: () -> Void = {}

    init(shelf: FileShelf = .shared, photos: PhotoSaver = .library) {
        self.shelf = shelf
        self.photos = photos
    }

    /// Fetches these files, then opens or saves them. The latest request wins, and asking twice for the same thing changes nothing.
    func start(_ action: Action, _ asked: [MailAttachment], of message: MailMessage, using service: any MailService, leavingOut isAgreed: Bool = false) {
        let files = asked.filter(\.isAvailable), missing = asked.count - files.count, keys = files.map { Key(messageID: message.id, position: $0.position) }
        // Whatever was being fetched before isn't wanted now, whether or not this can be done.
        if job?.action != action || job?.keys != keys, shown == nil { cancel() }
        guard !files.isEmpty else { return prompt = Prompt(title: "Can't be opened here", text: "Gmail doesn't give \(AppIdentity.name) this file. Open the email in Gmail instead.", choices: [.init(title: "OK")]) }
        guard shown == nil, job == nil else { return }
        if missing > 0, !isAgreed {
            prompt = Prompt(title: missing == 1 ? "1 file can't be saved" : "\(missing) files can't be saved", text: "Gmail doesn't give \(missing == 1 ? "it" : "them") to \(AppIdentity.name). Open the email in Gmail to get \(missing == 1 ? "it" : "them").", choices: [
                .init(title: "Cancel", role: .cancel), .init(title: files.count == 1 ? "Save the other" : "Save the other \(files.count)") { [weak self] in self?.start(action, asked, of: message, using: service, leavingOut: true) },
            ])
            return
        }
        func otherWays(_ reason: String) -> Prompt {
            Prompt(title: "Can't be opened here", text: reason, choices: [
                .init(title: "Save to Files") { [weak self] in self?.start(.files, files, of: message, using: service) },
                .init(title: "Not now", role: .cancel),
            ])
        }
        if action == .open {
            switch files[0].opening {
            case .here: break
            case .webContent: return prompt = otherWays("Files like this can load things from the internet or run scripts. You can save it instead.")
            case .unsupported: return prompt = otherWays("\(AppIdentity.name) doesn't show this kind of file. You can save it instead.")
            }
        }
        let again = Prompt.Choice(title: "Try again") { [weak self] in self?.start(action, files, of: message, using: service) }
        // Only one thing is on screen at a time, so nothing here is still wanted.
        shelf.clear()
        let job = Job(action: action, keys: keys)
        self.job = job
        progress = Dictionary(keys.map { ($0, 0) }) { first, _ in first }
        task = Task { [shelf, photos] in
            defer { if self.job?.id == job.id { (self.job, task, progress) = (nil, nil, [:]) } }
            do {
                // Asked first, so a refusal doesn't waste the download.
                if action == .photos {
                    let isAllowed = await photos.isAllowed()
                    try Task.checkCancellation()
                    guard isAllowed else {
                        prompt = Prompt(title: "Photos is off", text: "To save here, allow \(AppIdentity.name) to add photos in the Settings app. It never sees the ones you have.", choices: [.init(title: "OK")])
                        return
                    }
                }
                var urls: [URL] = []
                for (file, key) in zip(files, keys) {
                    let data = try await service.attachment(file, of: message.id, progress: reporter(for: key, of: job.id))
                    try Task.checkCancellation()
                    progress[key] = 1
                    if action == .open, data.isEmpty { return prompt = Prompt(title: "This file is empty", text: "It was sent with nothing in it.", choices: [.init(title: "OK")]) }
                    let (url, thumbnail) = try await Self.put(data, file, on: shelf, in: job.id)
                    try Task.checkCancellation()
                    if let thumbnail { thumbnails[key] = thumbnail }
                    urls.append(url)
                }
                guard action == .photos else { return shown = Shown(action: action, urls: urls) }
                for (url, file) in zip(urls, files) { if let media = file.media { try await photos.save(url, media) } }
                shelf.remove(job.id)
                if self.job?.id == job.id { say("Saved to Photos") }
            } catch {
                shelf.remove(job.id)
                // Closed, signed out, or something else was asked for.
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                if (error as? MailError)?.needsSignIn == true, askToSignIn() { return }
                let reason = (error as? MailError)?.localizedDescription ?? (action == .photos ? "Photos couldn't take this file. Try saving it to Files." : "This device couldn't save it. Check that it has space left.")
                prompt = Prompt(title: files.count == 1 ? "Couldn't get this file" : "Couldn't get these files", text: reason, choices: [.init(title: "Not now", role: .cancel), again])
            }
        }
    }

    /// News can arrive out of order, or after something else was asked for.
    private func reporter(for key: Key, of id: UUID) -> @Sendable (Double) -> Void {
        { [weak self] part in
            Task { @MainActor in if let self, self.job?.id == id { self.progress[key] = max(part, self.progress[key] ?? 0) } }
        }
    }

    /// Away from the screen's own work, because a file can be 25 MB.
    @concurrent private static func put(_ data: Data, _ file: MailAttachment, on shelf: FileShelf, in batch: UUID) async throws -> (URL, Data?) {
        (try shelf.put(data, named: file.safeName, in: batch), file.media == .photo ? DraftFile.preview(data) : nil)
    }

    /// Stops fetching. Anything already on screen stays until it is closed.
    func cancel() {
        task?.cancel()
        (job, task, progress) = (nil, nil, [:])
    }

    /// Call when Quick Look or a picker has gone.
    func close(saved: Bool = false) {
        guard shown != nil else { return }
        shown = nil
        shelf.clear()
        if saved { say("Saved to Files") }
        didClose()
    }

    func forgetThumbnails() { thumbnails = [:] }

    /// Leaves nothing behind, when signing out or changing account.
    func stop() {
        cancel()
        shown = nil
        prompt = nil
        thumbnails = [:]
        shelf.clear()
    }

    /// Waits for whatever is being fetched. Used by tests.
    func settle() async { await task?.value }
}
