import Foundation
import Observation
import UniformTypeIdentifiers

/// An email being forwarded that has its own design. It is sent on as it was, below your own words.
struct ForwardedHTML: Hashable, Codable, Sendable {
    /// Who it was from and so on, one per line.
    var header: String
    var html: String
    /// Those its design shows, which refers to them by their content IDs.
    var pictures: [DraftFile] = []

    // These let a saved draft be taken apart again. Readers ignore them.
    private static let start = "<!--nightjar-forward-->", end = "<!--nightjar-original-->"
    /// The same, in drafts saved in Gmail before the app was renamed. Only read, never written.
    private static let oldStart = "<!--opal-forward-->", oldEnd = "<!--opal-original-->"

    /// The whole page: your words, the header, then the original.
    func page(after own: RichText) -> String {
        let (kind, rest) = Self.split(html)
        // It is always sent as UTF-8 now, whatever it was before.
        return kind + own.html + Self.start + RichText("\n" + header).html + Self.end + rest.replacing(/<meta\b[^>]*charset[^>]*>/.ignoresCase(), with: "")
    }

    /// Takes such a page apart. Nil for any other page, or if another app has changed it.
    static func read(_ page: String) -> Reopened? {
        // The first pair is this draft's own. Any after it came with the original, which can be a forward from here too.
        let starts = [(start, end), (oldStart, oldEnd)].compactMap { start, end in page.range(of: start).map { (range: $0, end: end) } }
        guard let (first, end) = starts.min(by: { $0.range.lowerBound < $1.range.lowerBound }), let second = page.range(of: end, range: first.upperBound..<page.endIndex) else { return nil }
        let (kind, mine) = split(String(page[..<first.lowerBound]))
        guard let own = RichText(html: mine), let header = RichText(html: String(page[first.upperBound..<second.lowerBound])) else { return nil }
        return Reopened(own: own, original: ForwardedHTML(header: header.plain.trimmingCharacters(in: .newlines), html: kind + page[second.upperBound...]))
    }

    struct Reopened {
        let own: RichText, original: ForwardedHTML

        /// The rest of the plain version, from the header on. Nil if your own words or the header are different there:
        /// another app can change only that version, and those words mustn't be lost. Where lines break doesn't matter.
        func rest(of text: String) -> String? {
            func words(_ text: String) -> [Substring] { text.split(whereSeparator: \.isWhitespace) }
            let all = words(text), mine = words(own.plain), header = words(original.header)
            guard all.starts(with: mine + header) else { return nil }
            return mine.count < all.count ? String(text[all[mine.count].startIndex...]) : ""
        }
    }

    /// A page's `<!doctype>` counts only at the very start, and decides how the rest is laid out.
    private static func split(_ html: String) -> (kind: String, rest: String) {
        guard let kind = html.prefixMatch(of: /\s*<!doctype[^>]*>/.ignoresCase()) else { return ("", html) }
        return (String(kind.0), String(html[kind.range.upperBound...]))
    }

    /// Whether the design shows this file, rather than it being beside the email.
    /// Anything but a picture stays where it can be seen and taken off, whatever the design says.
    static func shows(_ contentID: String?, type: String, name: String, in names: Set<String>) -> Bool {
        let type = type.lowercased(), isPicture = type.hasPrefix("image/") || type == "application/octet-stream" && UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) == true
        return isPicture && contentID.map { names.contains(plain($0)) } ?? false
    }

    /// The content IDs of the pictures a design shows. Only where it would draw one. Anywhere else, such as in its words,
    /// links, notes or descriptions, the file stays where it can be seen and taken off.
    static func pictures(in html: String) -> Set<String> {
        var found: Set<String> = []
        func add(_ address: some StringProtocol) {
            let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard address.lowercased().hasPrefix("cid:") else { return }
            let name = String(address.dropFirst(4))
            found.formUnion([plain(name), plain(name.removingPercentEncoding ?? name)])
        }
        func addStyles(_ text: String) {
            // Without its notes. One that never closes takes the rest with it.
            var shown = "", rest = text[...]
            while let start = rest.firstRange(of: "/*") {
                shown += rest[..<start.lowerBound]
                rest = rest[start.upperBound...].firstRange(of: "*/").map { rest[$0.upperBound...] } ?? ""
            }
            for match in (shown + rest).matches(of: /url\(\s*(?:["']\s*)?(cid:[^"'\s<>)]+)/.ignoresCase()) { add(match.1) }
        }
        HTMLTags.read(html) { tag in
            addStyles(tag.styles)
            for (name, value) in tag.attributes {
                switch name {
                case "style": addStyles(value)
                case "src" where ["img", "image", "input", "source", "v:imagedata", "v:fill", "v:image"].contains(tag.name), "poster" where tag.name == "video",
                     "background" where ["body", "table", "thead", "tbody", "tfoot", "tr", "td", "th"].contains(tag.name): add(value)
                case "srcset" where ["img", "source"].contains(tag.name): value.split(separator: ",").forEach { add($0.split(whereSeparator: \.isWhitespace).first ?? "") }
                default: break
                }
            }
            return true
        }
        return found
    }

    private static func plain(_ id: String) -> String { id.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>"))).lowercased() }
}

extension Draft {
    /// Files on the email being forwarded, which still have to be fetched.
    struct Incoming: Hashable, Codable, Sendable {
        let messageID: String
        var files: [MailAttachment]
        /// The positions of those that are part of the design, rather than beside it.
        var pictures: Set<Int> = []
    }

    static func forward(_ message: MailMessage, subject: String) -> Draft {
        func line(_ text: String) -> String { text.split(whereSeparator: \.isNewline).joined(separator: " ") }
        func people(_ list: [MailContact]) -> String { list.map { $0.name == $0.address || $0.name.isEmpty ? $0.address : $0.address.isEmpty ? line($0.name) : "\(line($0.name)) <\($0.address)>" }.joined(separator: ", ") }
        let subject = line(message.subject ?? (subject == MailThread.noSubject ? "" : subject))
        var header = ["---------- Forwarded message ---------", "From: \(people([message.from]))", "Date: \(message.date.formatted(date: .long, time: .shortened))", "Subject: \(subject)"]
        for (name, list) in [("To", message.to), ("Cc", message.cc)] where !list.isEmpty { header.append("\(name): \(people(list))") }

        var draft = Draft(subject: subject.firstMatch(of: /^\s*fwd?:/.ignoresCase()) != nil ? subject : "Fwd: \(subject)")
        draft.isForward = true
        let text = (message.text ?? message.source.map(HTMLText.plain) ?? "").replacing("\r\n", with: "\n")
        draft.quoted = (header + ["", text]).joined(separator: "\n")
        if let html = message.source { draft.original = ForwardedHTML(header: header.joined(separator: "\n"), html: html) }
        let files = message.attachments + message.embedded
        if !files.isEmpty {
            let names = files.contains { $0.contentID != nil } ? message.source.map(ForwardedHTML.pictures) ?? [] : []
            draft.incoming = Incoming(messageID: message.id, files: files.sorted { $0.position < $1.position }, pictures: Set(files.filter { ForwardedHTML.shows($0.contentID, type: $0.type, name: $0.name, in: names) }.map(\.position)))
        }
        return draft
    }

    /// Everything it carries, for Gmail's limit: the files, and the words in both their forms.
    var size: Int {
        // Not the finished page, which takes too long to make each time a file arrives.
        let words = fullBody.utf8.count, design = original.map { $0.html.utf8.count + $0.header.utf8.count + body.utf8.count } ?? rich.map { $0.html.utf8.count + quoted.utf8.count } ?? 0
        return (files + (original?.pictures ?? [])).reduce(words + design) { $0 + $1.data.count }
    }

    /// The same as `forward`, away from the screen's own work, because reading a long design can take a moment.
    @concurrent static func prepareForward(_ message: MailMessage, subject: String) async -> Draft { forward(message, subject: subject) }
}

extension DraftFile {
    /// A file from an email you received, passed on exactly as it was.
    @concurrent static func received(_ file: MailAttachment, _ data: Data) async -> DraftFile {
        DraftFile(name: (file.name as NSString).pathExtension.isEmpty ? file.safeName : file.name, type: file.type, data: data, preview: file.media == .photo ? preview(data) : nil, contentID: file.contentID)
    }
}

/// Fetches the files of an email being forwarded, one at a time, while you write.
@MainActor @Observable
final class IncomingFiles {
    struct Item: Identifiable {
        let file: MailAttachment
        /// Part of the design, rather than a file beside it.
        let isPicture: Bool
        var progress = 0.0
        var problem: Problem?
        var id: Int { file.position }
    }
    enum Problem: Equatable {
        case tooBig, failed(MailError)
        var text: String {
            switch self {
            case .tooBig: "Gmail takes emails up to 25 MB, so it didn't fit."
            case .failed(let error): error.localizedDescription
            }
        }
    }

    private(set) var items: [Item]
    private let messageID: String
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var fetching: (id: Int, task: Task<Data, any Error>)?

    init(_ incoming: Draft.Incoming?) {
        messageID = incoming?.messageID ?? ""
        items = (incoming?.files ?? []).map { Item(file: $0, isPicture: incoming?.pictures.contains($0.position) == true) }
    }

    /// Those still to fetch, for carrying on another time.
    var remaining: Draft.Incoming? { items.isEmpty ? nil : .init(messageID: messageID, files: items.map(\.file), pictures: Set(items.filter(\.isPicture).map(\.id))) }
    var isLoading: Bool { items.contains { $0.problem == nil } }
    var failed: [Item] { items.filter { $0.problem != nil } }

    typealias Fetch = @MainActor (MailAttachment, String, @escaping @Sendable (Double) -> Void) async throws -> Data

    /// Starts, or carries on. `room` is how many bytes still fit, `add` takes each file as it arrives, and `finished`
    /// is called when there is nothing more to try.
    func start(_ fetch: @escaping Fetch, room: @escaping () -> Int, add: @escaping (DraftFile, _ isPicture: Bool) -> Void, finished: @escaping () -> Void) {
        guard task == nil, isLoading else { return }
        task = Task {
            while !Task.isCancelled, let item = items.first(where: { $0.problem == nil }) {
                do {
                    // Known before fetching it, so nothing is downloaded for no reason.
                    guard item.file.size <= room() else { note(.tooBig, for: item.id); continue }
                    let job = Task { [messageID, tell = reporter(for: item.id)] in try await fetch(item.file, messageID, tell) }
                    fetching = (item.id, job)
                    let data = try await job.value, file = await DraftFile.received(item.file, data)
                    guard !Task.isCancelled else { return }
                    // Taken off while it was on its way.
                    guard items.contains(where: { $0.id == item.id }) else { continue }
                    guard data.count <= room() else { note(.tooBig, for: item.id); continue }
                    items.removeAll { $0.id == item.id }
                    add(file, item.isPicture)
                } catch {
                    guard !Task.isCancelled else { return }
                    note(.failed(error as? MailError ?? .noAnswer), for: item.id)
                }
            }
            guard !Task.isCancelled else { return }
            (task, fetching) = (nil, nil)
            finished()
        }
    }

    private func reporter(for id: Int) -> @Sendable (Double) -> Void {
        { [weak self] part in
            Task { @MainActor in if let self, let index = self.items.firstIndex(where: { $0.id == id }) { self.items[index].progress = max(self.items[index].progress, part) } }
        }
    }
    private func note(_ problem: Problem, for id: Int) { if let index = items.firstIndex(where: { $0.id == id }) { items[index].problem = problem } }

    /// Makes the failed ones ready to be tried again. Call `start` afterwards.
    func forgetProblems() { for index in items.indices { (items[index].problem, items[index].progress) = (nil, items[index].problem == nil ? items[index].progress : 0) } }

    func remove(_ id: Int) {
        items.removeAll { $0.id == id }
        if fetching?.id == id { fetching?.task.cancel() }
    }
    func removeFailed() { items.removeAll { $0.problem != nil } }

    func stop() {
        task?.cancel()
        fetching?.task.cancel()
        (task, fetching) = (nil, nil)
    }

    /// Waits for the files. Used by tests.
    func settle() async { await task?.value }
}
