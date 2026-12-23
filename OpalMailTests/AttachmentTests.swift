import Foundation
import Synchronization
import Testing
import UIKit
@testable import OpalMail

/// A folder of its own for each test, so tests running together can't clear each other's files.
private func shelf() -> FileShelf { FileShelf(folder: .temporaryDirectory.appending(path: "shelf-\(UUID().uuidString)", directoryHint: .isDirectory)) }
private func files(on shelf: FileShelf) -> [String] {
    (FileManager.default.enumerator(at: shelf.folder, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL] ?? [])
        .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }.map(\.lastPathComponent).sorted()
}

struct AttachmentNameTests {
    @Test(arguments: [
        ("Report.pdf", "application/pdf", "Report.pdf"), ("../../etc/passwd", "text/plain", "_.._etc_passwd.txt"), ("a/b\\c:d.txt", "text/plain", "a_b_c_d.txt"),
        ("..", "image/png", "Attachment.png"), ("", "application/pdf", "Attachment.pdf"), ("   ", "application/octet-stream", "Attachment"),
        (".hidden.txt", "text/plain", "hidden.txt"), ("bad\r\n\u{0}name.txt", "text/plain", "badname.txt"), ("photo\u{202E}gpj.exe", "application/octet-stream", "photogpj.exe"),
        ("Scan", "application/pdf", "Scan.pdf"), ("Notes v1.2", "application/pdf", "Notes v1.2.pdf"), ("Re: Hi", "message/rfc822", "Re_ Hi.eml"),
        ("Attached email", "message/rfc822", "Attached email.eml"), ("caf\u{e9} \u{1F469}\u{200D}\u{1F680}.png", "image/png", "caf\u{e9} \u{1F469}\u{1F680}.png"),
    ])
    func namesAreSafeToSave(name: String, type: String, safe: String) {
        #expect(MailAttachment(name: name, size: 1, type: type).safeName == safe)
    }

    @Test func longNamesAreCutButKeepTheirEnding() throws {
        for letter in ["x", "\u{1F469}"] {
            let name = MailAttachment(name: String(repeating: letter, count: 400) + ".pdf", size: 1, type: "application/pdf").safeName
            #expect(name.hasSuffix("\(letter).pdf") && name.utf8.count <= 204)
        }
        // An ending that long isn't one.
        #expect(MailAttachment(name: "a." + String(repeating: "b", count: 300), size: 1).safeName.utf8.count == 200)
        let shelf = shelf()
        defer { shelf.clear() }
        #expect(throws: Never.self) { _ = try shelf.put(Data([1]), named: MailAttachment(name: String(repeating: "\u{e9}", count: 400) + ".pdf", size: 1).safeName, in: UUID()) }
    }

    @Test func filesNeverReplaceEachOther() throws {
        let shelf = shelf(), batch = UUID()
        defer { shelf.clear() }
        for number in 0..<3 { _ = try shelf.put(Data([UInt8(number)]), named: number == 1 ? "a.TXT" : "a.txt", in: batch) }
        let other = try shelf.put(Data([9]), named: "a.txt", in: UUID())
        #expect(files(on: shelf) == ["a 2.TXT", "a 3.txt", "a.txt", "a.txt"] && other.lastPathComponent == "a.txt")
        shelf.remove(batch)
        #expect(files(on: shelf) == ["a.txt"])
        shelf.clear()
        #expect(files(on: shelf).isEmpty)
    }

    @Test(arguments: [
        ("a.html", "text/html"), ("a.png", "text/html"), ("a.html", "image/png"), ("a.svg", "image/svg+xml"), ("a.svg", "image/png"), ("a.png", "image/svg+xml"), ("a", "text/html"), ("a.HTM", "application/octet-stream"),
        ("a.webarchive", "application/octet-stream"), ("a.mhtml", "multipart/related"), ("a.js", "text/plain"), ("a.txt", "application/javascript"), ("a.m3u8", "application/vnd.apple.mpegurl"), ("a.md", "text/plain"),
        ("a.xhtml", "application/xhtml+xml"), ("a.pdf.html", "application/pdf"), ("a.url", "application/octet-stream"),
    ])
    func webContentIsNeverShown(name: String, type: String) {
        let file = MailAttachment(name: name, size: 1, type: type)
        #expect(file.opening == .webContent && file.media == nil)
    }

    @Test(arguments: [("a.zip", "application/zip"), ("a.eml", "message/rfc822"), ("a.vcf", "text/x-vcard"), ("a.ics", "text/calendar"), ("a.pdf", "application/zip"), ("a.zip", "application/pdf"), ("a", "application/octet-stream"), ("a.exe", "application/octet-stream"),
                      ("a.docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document"), ("a.xlsx", "application/octet-stream"), ("a.xls", "application/vnd.ms-excel"), ("a.pages", "application/octet-stream"), ("a.pdf", "application/msword"), ("a.csv", "application/msword"), ("a.csv", "application/vnd.ms-powerpoint"),
                      ("a.jpg", "application/pdf"), ("a.pdf", "image/jpeg"), ("a.txt", "image/png")])
    func otherKindsAreOnlySaved(name: String, type: String) { #expect(MailAttachment(name: name, size: 1, type: type).opening == .unsupported) }

    @Test(arguments: [("a.pdf", "application/pdf"), ("a.jpg", "image/jpeg"), ("a.HEIC", "application/octet-stream"), ("a.txt", "text/plain"), ("a.csv", "text/csv"), ("a.csv", "application/vnd.ms-excel"), ("a.mov", "video/quicktime"), ("a.mp3", "audio/mpeg"), ("a.jpg", "image/png"), ("a.rtf", "text/rtf"),
                      ("a", "application/pdf"), ("a.pdf", "application/x-download"), ("a.json", "application/json")])
    func ordinaryKindsAreShown(name: String, type: String) { #expect(MailAttachment(name: name, size: 1, type: type).opening == .here) }

    @Test func onlyPicturesAndVideosGoToPhotos() {
        #expect(MailAttachment(name: "a.jpg", size: 1, type: "image/jpeg").media == .photo && MailAttachment(name: "a.mp4", size: 1, type: "video/mp4").media == .video)
        #expect(MailAttachment(name: "a.pdf", size: 1, type: "application/pdf").media == nil && MailAttachment(name: "a.jpg", size: 1, type: "application/pdf").media == nil)
        #expect(MailAttachment(name: "a.svg", size: 1, type: "image/svg+xml").media == nil)
    }

    @Test func attachedEmailsWithoutContentsSaySo() {
        #expect(!MailAttachment(name: "x", size: 0, type: "message/rfc822").isAvailable && MailAttachment(name: "x", size: 9, type: "message/rfc822", attachmentID: "i").isAvailable)
        #expect(MailAttachment(name: "x", size: 0).isAvailable && !MailAttachment(name: "x", size: 5).isAvailable)
    }
}

struct FileDecoderTests {
    private func decode(_ text: String, by size: Int) throws -> Data {
        var decoder = FileDecoder(), rest = Data(text.utf8)[...]
        while !rest.isEmpty { try decoder.take(Data(rest.prefix(size))); rest = rest.dropFirst(size) }
        return try decoder.finished()
    }

    @Test func filesSurviveHoweverTheyArrive() throws {
        for length in [1, 2, 3, 4, 255, 1000] {
            let file = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 &* 197 &+ 251) }), text = file.base64URL
            for size in [1, 2, 3, 7, 5000] {
                #expect(try decode("{\"size\": \(length), \"data\": \"\(text)\"}", by: size) == file)
                #expect(try decode("{\n \"attachmentId\":\"data\",\"data\":\"\(text)\(String(repeating: "\\u003d", count: (4 - text.count % 4) % 4))\"\n}", by: size) == file)
            }
            #expect(try decode("{\"data\":\"\(file.base64EncodedString())\",\"size\":1}", by: 64) == file)
        }
    }

    @Test(arguments: ["{\"size\":3,\"data\":\"AQID", "{\"size\":3}", "{}", "", "<html>", "{\"data\":\"A Q\"}", "{\"data\":\"AQIDB\"}", "{\"data\":null,\"size\":2}",
                      "{\"size\":3,\"data\":\"AQ==\"}", "{\"data\":\"AQ\",\"size\": 3}", "{\"data\":\"AQ==ID\"}", "{\"data\":\"AQ\\nID\"}", "{\"data\":\"AQ==uuu\"}", "{\"data\":\"AQ===\"}", "{\"data\":\"AQ=\"}", "{\"data\":\"AQI==\"}", "{\"data\":\"AQID=\"}", "{\"data\":\"AQID\\u003d\"}", "{\"data\":\"AQ\\u003\"}", "{\"data\":\"AQID\"", "{\"data\":\"AQID\",\"size\":3"])
    func anythingLessThanTheWholeFileIsAnError(text: String) { for size in [1, 4, 500] { #expect(throws: MailError.badResponse) { try decode(text, by: size) } } }

    /// The answer looks whole, but the email said the file was bigger.
    @Test func aFileIsAsBigAsTheEmailSaid() throws {
        for (size, isWhole) in [(1, true), (0, true), (3, false)] {
            var decoder = FileDecoder(size: size)
            try decoder.take(Data("{\"data\":\"AQ==\"}".utf8))
            if isWhole { #expect(try decoder.finished() == Data([1])) } else { #expect(throws: MailError.badResponse) { try decoder.finished() } }
        }
    }

    /// Gmail says it is empty, but the email said it wasn't.
    @Test func anEmptyAnswerIsNotAWholeFile() throws {
        for text in ["{\"size\":0}", "{\"size\":0,\"data\":\"\"}"] {
            var decoder = FileDecoder(size: 3)
            try decoder.take(Data(text.utf8))
            #expect(throws: MailError.badResponse) { try decoder.finished() }
        }
    }

    @Test func aLongEndingStillHasToEnd() throws {
        let spaces = String(repeating: " ", count: 12_000)
        for size in [100, 50_000] {
            #expect(throws: MailError.badResponse) { try decode("{\"data\":\"AQID\"" + spaces, by: size) }
            #expect(try decode("{\"data\":\"AQID\"" + spaces + "}" + spaces, by: size) == Data([1, 2, 3]))
        }
    }

    @Test(arguments: ["{\"size\":0}", "{\"size\":0,\"data\":\"\"}", "{\"data\":\"\"}"])
    func emptyFilesAreFine(text: String) throws { #expect(try decode(text, by: 4).isEmpty) }
}

@Suite(.serialized)
struct AttachmentServiceTests {
    private func service(_ handler: @escaping @Sendable (FakeServer.Call) -> FakeServer.Reply) -> (GmailService, @Sendable () -> [String]) {
        let asked = Mutex<[String]>([]), me = SavedSignIn(refreshToken: "saved", address: "me@example.com"), box = Box(asked)
        let session = FakeServer.session { call in
            if call.url.path() == "/token" { return .init(body: "{\"access_token\":\"fresh\",\"expires_in\":3600}") }
            box.value.withLock { $0.append(call.url.path().replacing("/gmail/v1/users/me/", with: "")) }
            return handler(call)
        }
        let auth = GoogleAuth(config: GoogleConfig(clientID: "123-abc.apps.googleusercontent.com")!, saved: me, storage: SignInStorage(read: { me }, save: { _ in true }, delete: { true }), session: session)
        return (GmailService(auth: auth, session: session, retryDelay: .milliseconds(1)), { box.value.withLock { $0 } })
    }
    private final class Box: Sendable {
        let value: Mutex<[String]>
        init(_ value: consuming sending Mutex<[String]>) { self.value = value }
    }

    /// Two files with one name, and a picture inside the email before them that has none.
    private static func email(first: String, second: String) -> String {
        func file(_ id: String, _ size: Int) -> String { "{\"mimeType\":\"application/pdf\",\"filename\":\"a.pdf\",\"body\":{\"attachmentId\":\"\(id)\",\"size\":\(size)}}" }
        return "{\"id\":\"m\",\"payload\":{\"mimeType\":\"multipart/mixed\",\"parts\":[{\"mimeType\":\"text/plain\",\"body\":{\"data\":\"SGk\",\"size\":2}},{\"mimeType\":\"image/png\",\"body\":{\"attachmentId\":\"p\",\"size\":1}},\(file(first, 3)),\(file(second, 3))]}}"
    }
    private func files() throws -> [MailAttachment] { MailMessage(try JSONDecoder().decode(GmailMessage.self, from: Data(Self.email(first: "one", second: "two").utf8))).attachments }

    @Test func aFileIsFetchedAsItIs() async throws {
        let file = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }), body = "{\"size\":300000,\"data\":\"\(file.base64URL)\"}", told = Mutex<[Double]>([]), box = Told(told)
        let (gmail, asked) = service { _ in .init(body: body) }
        let got = try await gmail.attachment(MailAttachment(name: "a", size: file.count, attachmentID: "x"), of: "m") { part in box.value.withLock { $0.append(part) } }
        #expect(got == file && asked() == ["messages/m/attachments/x"])
        let parts = box.value.withLock { $0 }
        #expect(parts.last == 1 && parts == parts.sorted() && parts.count <= 100)
    }
    private final class Told: Sendable {
        let value: Mutex<[Double]>
        init(_ value: consuming sending Mutex<[Double]>) { self.value = value }
    }

    @Test func anOldIDIsLookedUpAgainOnce() async throws {
        let (gmail, asked) = service { call in
            if call.url.path().hasSuffix("/messages/m") { return .init(body: Self.email(first: "new-one", second: "new-two")) }
            return call.url.path().hasSuffix("/new-two") ? .init(body: "{\"data\":\"AQID\"}") : .init(status: 400)
        }
        let files = try files()
        #expect(files.map(\.position) == [1, 2])
        // The second of the two, not the first with that name.
        #expect(try await gmail.attachment(files[1], of: "m") { _ in } == Data([1, 2, 3]))
        #expect(asked() == ["messages/m/attachments/two", "messages/m", "messages/m/attachments/new-two"])
        await #expect(throws: MailError.fileUnavailable) { try await gmail.attachment(files[0], of: "m") { _ in } }
        #expect(asked().count == 6)
    }

    @Test func aDeletedEmailSaysTheFileHasGone() async throws {
        let (gmail, _) = service { _ in .init(status: 404) }
        await #expect(throws: MailError.fileUnavailable) { try await gmail.attachment(files()[0], of: "m") { _ in } }
    }

    @Test func aFileThatArrivedWithTheEmailNeedsNoRequest() async throws {
        let (gmail, asked) = service { _ in .init(status: 500) }
        #expect(try await gmail.attachment(MailAttachment(name: "a", size: 3, data: "AQID"), of: "m") { _ in } == Data([1, 2, 3]))
        #expect(try await gmail.attachment(MailAttachment(name: "a", size: 0), of: "m") { _ in }.isEmpty)
        await #expect(throws: MailError.fileUnavailable) { try await gmail.attachment(MailAttachment(name: "a", size: 0, type: "message/rfc822"), of: "m") { _ in } }
        #expect(asked().isEmpty)
    }

    @Test func lostAnswersAreTriedAgainAndOthersExplained() async throws {
        let file = MailAttachment(name: "a", size: 3, attachmentID: "x"), turn = Mutex(0), count = Turn(turn)
        let (gmail, _) = service { _ in count.next() == 0 ? .init(error: .networkConnectionLost) : .init(body: "{\"data\":\"AQID\"}") }
        #expect(try await gmail.attachment(file, of: "m") { _ in } == Data([1, 2, 3]))
        await #expect(throws: MailError.offline) { try await service { _ in .init(error: .notConnectedToInternet) }.0.attachment(file, of: "m") { _ in } }
        await #expect(throws: MailError.signInExpired) { try await service { _ in .init(status: 401) }.0.attachment(file, of: "m") { _ in } }
        // Cut short, but said to be finished. It mustn't be saved as if it were whole.
        let (broken, asked) = service { _ in .init(body: "{\"size\":3,\"data\":\"AQ") }
        await #expect(throws: MailError.badResponse) { try await broken.attachment(file, of: "m") { _ in } }
        #expect(asked().count == 1)
    }
    private final class Turn: Sendable {
        let value: Mutex<Int>
        init(_ value: consuming sending Mutex<Int>) { self.value = value }
        func next() -> Int { value.withLock { $0 += 1; return $0 - 1 } }
    }

    @Test func aDownloadCanBeStopped() async throws {
        let (gmail, asked) = service { _ in .init(body: "{\"data\":\"AQID\"}", delay: 30) }
        let download = Task { try await gmail.attachment(MailAttachment(name: "a", size: 3, attachmentID: "x"), of: "m") { _ in } }
        await eventually { !asked().isEmpty }
        download.cancel()
        await #expect(throws: CancellationError.self) { try await download.value }
    }
}

@MainActor
struct ReceivedFilesTests {
    private let photo = MailAttachment(name: "a.jpg", size: 3, type: "image/jpeg", position: 0, attachmentID: "a"), pdf = MailAttachment(name: "a.pdf", size: 3, type: "application/pdf", position: 1, attachmentID: "b")
    private let page = MailAttachment(name: "a.html", size: 3, type: "text/html", position: 2, attachmentID: "c")
    private let contents = ["a.jpg": Data([1, 2, 3]), "a.pdf": Data([4, 5, 6]), "a.html": Data("<p>".utf8)]

    private func opened(photos: PhotoSaver = PhotoSaver(isAllowed: { true }, save: { _, _ in })) async throws -> (MailStore, ControlledService, MailMessage, FileShelf) {
        let threads = ["t", "u"].map { MailThread(id: $0, sender: "A", subject: $0, snippet: "", date: .now, messages: [MessageRef(id: "\($0)0", labels: ["INBOX", "CATEGORY_PERSONAL"])]) }
        let service = ControlledService(threads), shelf = shelf()
        await service.setFiles(contents)
        await service.setMessages([MailMessage(id: "t0", from: MailContact(name: "A", address: "a@example.com"), date: .now, attachments: [photo, pdf, page], labels: ["INBOX", "CATEGORY_PERSONAL"])], in: "t")
        let store = MailStore(service: service, address: "me@example.com", retryDelay: .seconds(600), received: ReceivedFiles(shelf: shelf, photos: photos))
        await store.start()
        store.open(try #require(store.threads.first { $0.id == "t" }))
        await store.settle()
        return (store, service, try #require(store.reading?.messages?.first), shelf)
    }

    @Test func openingFetchesOnceShowsTheFileAndCleansUp() async throws {
        let (store, service, message, shelf) = try await opened()
        #expect(await service.downloads.isEmpty)
        await service.downloading.close()
        for _ in 0..<3 { store.use([photo], of: message, for: .open) }
        await service.downloading.waitForArrival()
        await eventually { store.received.progress.values.contains(0.5) }
        await service.downloading.open()
        await store.received.settle()
        let url = try #require(store.received.shown?.urls.first)
        #expect(try Data(contentsOf: url) == Data([1, 2, 3]) && url.lastPathComponent == "a.jpg" && store.received.progress.isEmpty)
        #expect(await service.downloads == ["a.jpg"])
        #expect(await service.changes == 0)
        store.received.close()
        #expect(store.received.shown == nil && files(on: shelf).isEmpty)
        store.stop()
    }

    @Test func saveAllKeepsEveryFileAndName() async throws {
        let (store, _, message, shelf) = try await opened()
        let same = [photo, MailAttachment(name: "a.jpg", size: 3, type: "image/jpeg", position: 5, attachmentID: "d"), page, MailAttachment(name: "x", size: 0, type: "message/rfc822", position: 6)]
        store.use(same, of: message, for: .files)
        // The attached email isn't left out without saying so.
        #expect(store.received.shown == nil && store.received.prompt?.title == "1 file can't be saved")
        store.received.prompt?.choices.last?.action()
        await store.received.settle()
        #expect(store.received.shown?.urls.map(\.lastPathComponent) == ["a.jpg", "a 2.jpg", "a.html"])
        store.received.close(saved: true)
        #expect(store.toast?.text == "Saved to Files" && files(on: shelf).isEmpty)
        store.stop()
    }

    @Test func askingForAFileThatCannotOpenStopsTheLastOne() async throws {
        let (store, service, message, shelf) = try await opened()
        await service.downloading.close()
        store.use([photo], of: message, for: .open)
        await service.downloading.waitForArrival()
        store.use([page], of: message, for: .open)
        #expect(store.received.prompt?.title == "Can't be opened here" && store.received.progress.isEmpty)
        await service.downloading.open()
        await store.received.settle()
        await store.settle()
        #expect(store.received.shown == nil && files(on: shelf).isEmpty)
        store.stop()
    }

    /// Closing the email, opening another, changing view, writing, selecting and signing out all stop it.
    @Test(arguments: 0..<6)
    func leavingTheEmailStopsTheDownload(way: Int) async throws {
        let (store, service, message, shelf) = try await opened()
        await service.downloading.close()
        store.use([photo], of: message, for: .open)
        await service.downloading.waitForArrival()
        let download = Task { await store.received.settle() }
        await Task.yield()
        switch way {
        case 0: store.closeThread()
        case 1: store.open(try #require(store.threads.first { $0.id == "u" }))
        case 2: store.show(.social)
        case 3: store.compose()
        case 4: store.toggleSelection(store.threads[0])
        default: store.stop()
        }
        #expect(store.received.progress.isEmpty)
        await service.downloading.open()
        await download.value
        #expect(store.received.shown == nil && store.received.prompt == nil && files(on: shelf).isEmpty)
        store.stop()
    }

    @Test func signingOutRemovesAFileOnScreen() async throws {
        let (store, _, message, shelf) = try await opened()
        store.use([pdf], of: message, for: .share)
        await store.received.settle()
        #expect(files(on: shelf) == ["a.pdf"])
        store.stop()
        #expect(store.received.shown == nil && files(on: shelf).isEmpty)
    }

    @Test func theLatestRequestWins() async throws {
        let (store, service, message, shelf) = try await opened()
        await service.downloading.close()
        store.use([photo], of: message, for: .open)
        await service.downloading.waitForArrival()
        store.use([pdf], of: message, for: .files)
        await service.downloading.waitForArrival(2)
        await service.downloading.open()
        await store.received.settle()
        #expect(store.received.shown?.urls.map(\.lastPathComponent) == ["a.pdf"])
        await eventually { files(on: shelf) == ["a.pdf"] }
        store.stop()
    }

    @Test func webPagesAndMissingFilesAreExplainedWithoutFetching() async throws {
        let (store, service, message, _) = try await opened()
        store.use([page], of: message, for: .open)
        #expect(store.received.prompt?.choices.map(\.title) == ["Save to Files", "Not now"] && store.received.prompt?.escape?.title == "Not now")
        store.use([MailAttachment(name: "x", size: 0, type: "message/rfc822")], of: message, for: .open)
        #expect(store.received.prompt?.text?.contains("Gmail") == true && store.received.prompt?.choices.count == 1)
        #expect(await service.downloads.isEmpty)
        store.stop()
    }

    @Test func emptyFilesCanBeSavedButNotOpened() async throws {
        let (store, service, message, _) = try await opened()
        await service.setFiles(["a.pdf": Data()])
        store.use([pdf], of: message, for: .open)
        await store.received.settle()
        #expect(store.received.shown == nil && store.received.prompt?.title == "This file is empty")
        store.use([pdf], of: message, for: .files)
        await store.received.settle()
        #expect(store.received.shown?.urls.count == 1)
        store.stop()
    }

    @Test func problemsAreSaidAndCanBeTriedAgain() async throws {
        let (store, service, message, shelf) = try await opened()
        await service.setFiles([:], error: .offline)
        store.use([photo], of: message, for: .open)
        await store.received.settle()
        let again = try #require(store.received.prompt?.choices.last)
        #expect(store.received.prompt?.text == MailError.offline.localizedDescription && again.title == "Try again" && files(on: shelf).isEmpty)
        await service.setFiles(contents)
        again.action()
        await store.received.settle()
        #expect(store.received.shown != nil)
        store.received.close()
        store.received.prompt = nil
        // The mailbox asks to sign in the first time. After that it has to be said here.
        await service.setFiles([:], error: .signInExpired)
        store.use([photo], of: message, for: .open)
        await store.received.settle()
        #expect(store.needsSignIn && store.received.prompt == nil)
        store.use([photo], of: message, for: .open)
        await store.received.settle()
        #expect(store.received.prompt?.text == MailError.signInExpired.localizedDescription)
        store.stop()
    }

    @Test func photosGetTheOriginalOnlyWithPermission() async throws {
        let saved = Saved(), allowed = PhotoSaver(isAllowed: { true }, save: { url, _ in saved.add(try Data(contentsOf: url)) })
        var (store, service, message, shelf) = try await opened(photos: allowed)
        store.use([photo], of: message, for: .photos)
        await store.received.settle()
        #expect(saved.all == [Data([1, 2, 3])] && store.toast?.text == "Saved to Photos" && store.received.shown == nil && files(on: shelf).isEmpty)
        store.stop()
        (store, service, message, shelf) = try await opened(photos: PhotoSaver(isAllowed: { false }, save: { _, _ in Issue.record("Saved without permission") }))
        store.use([photo], of: message, for: .photos)
        await store.received.settle()
        #expect(store.received.prompt?.title == "Photos is off")
        #expect(await service.downloads.isEmpty)
        store.stop()
    }
    private final class Saved: Sendable {
        private let list = Mutex<[Data]>([])
        var all: [Data] { list.withLock { $0 } }
        func add(_ data: Data) { list.withLock { $0.append(data) } }
    }

    @Test func nothingIsMarkedReadBehindAnOpenFile() async throws {
        let (store, service, message, _) = try await opened()
        store.use([photo], of: message, for: .open)
        await store.received.settle()
        let new: Set<String> = ["INBOX", "CATEGORY_PERSONAL", "UNREAD"]
        await service.setThreads([MailThread(id: "t", sender: "A", subject: "t", snippet: "", date: .now, messages: [MessageRef(id: "t0", labels: ["INBOX", "CATEGORY_PERSONAL"]), MessageRef(id: "t1", labels: new)])])
        await service.setMessages([message, MailMessage(id: "t1", from: message.from, date: .now, labels: new)], in: "t")
        store.checkForMail()
        await store.settle()
        #expect(await service.labels(of: "t1").contains("UNREAD"))
        store.received.close()
        await store.settle()
        #expect(await !service.labels(of: "t1").contains("UNREAD"))
        store.stop()
    }

    @Test func sampleFilesCanBeOpened() async throws {
        let shelf = shelf(), store = MailStore(service: SampleMailService(), received: ReceivedFiles(shelf: shelf))
        await store.start()
        store.open(try #require(store.threads.first { $0.sender == "Tom Reyes" }))
        await store.settle()
        let message = try #require(store.reading?.messages?.first)
        #expect(message.attachments.map(\.opening) == [.here, .here])
        for (file, isPicture) in zip(message.attachments, [true, false]) {
            store.use([file], of: message, for: .open)
            await store.received.settle()
            let url = try #require(store.received.shown?.urls.first)
            #expect(isPicture ? UIImage(contentsOfFile: url.path(percentEncoded: false)) != nil : CGPDFDocument(url as CFURL)?.numberOfPages == 1)
            store.received.close()
        }
        #expect(store.received.thumbnails.count == 1)
        store.stop()
    }
}
