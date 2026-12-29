import Foundation
import Testing
@testable import Nightjar

/// Undoes quoted-printable as the standard says to, including dropping spaces at the end of a line.
func unquoted(_ text: String) -> Data {
    let lines = text.components(separatedBy: "\r\n").map { $0.replacing(/[ \t]+$/, with: "") }.joined(separator: "\r\n")
    var bytes = Array(lines.replacing("=\r\n", with: "").utf8)[...], result = Data()
    while let byte = bytes.popFirst() {
        if byte == UInt8(ascii: "="), let code = UInt8(String(decoding: bytes.prefix(2), as: UTF8.self), radix: 16) { result.append(code); bytes = bytes.dropFirst(2) } else { result.append(byte) }
    }
    return result
}

/// Reads a finished email the way Gmail does, so tests see what someone else would receive.
private func received(_ encoded: String, id: String = "m") throws -> GmailMessage {
    func part(_ text: String) throws -> GmailPart {
        let split = try #require(text.range(of: "\r\n\r\n")), content = String(text[split.upperBound...])
        // A header can carry on over the next line.
        let headers = text[..<split.lowerBound].replacing("\r\n ", with: " ").components(separatedBy: "\r\n").filter { !$0.isEmpty }.map { line in
            let colon = line.firstIndex(of: ":") ?? line.endIndex
            return GmailPart.Header(name: String(line[..<colon]), value: line[colon...].dropFirst().trimmingCharacters(in: .whitespaces))
        }
        func header(_ name: String) -> String { headers.first { $0.name == name }?.value ?? "" }
        let type = String(header("Content-Type").prefix { $0 != ";" })
        if let edge = header("Content-Type").firstMatch(of: /boundary="([^"]+)"/)?.1 {
            #expect(content.contains("--\(edge)--"))
            // The line break before a boundary belongs to the boundary.
            let inside = String(try #require(content.components(separatedBy: "\r\n--\(edge)--").first))
            let parts = try ("\r\n" + inside).components(separatedBy: "\r\n--\(edge)\r\n").dropFirst().map { try part($0) }
            return GmailPart(mimeType: type, filename: "", headers: headers, body: .init(size: 0, data: nil, attachmentId: nil), parts: parts)
        }
        let isText = header("Content-Transfer-Encoding") == "quoted-printable"
        #expect(isText == type.hasPrefix("text/"))
        let data = isText ? unquoted(content) : try #require(Data(base64Encoded: content, options: .ignoreUnknownCharacters))
        let name = header("Content-Disposition").firstMatch(of: /filename="([^"]*)"/).map { String($0.1) }
        return GmailPart(mimeType: type, filename: name ?? "", headers: headers, body: .init(size: data.count, data: data.base64URL, attachmentId: nil), parts: nil)
    }
    return GmailMessage(id: id, labelIds: nil, snippet: nil, internalDate: nil, payload: try part(encoded), threadId: "t")
}
private func reopened(_ draft: Draft) throws -> Draft {
    let message = try received(draft.encoded)
    let files = (message.payload?.filesOfDraft ?? []).map { DraftFile(name: $0.filename ?? "", type: $0.mimeType ?? "", data: Data(base64URL: $0.body?.data ?? "") ?? Data(), contentID: $0.header("Content-ID")) }
    return try Draft(message, savedID: "d", files: files, fetched: [:])
}

private let maya = MailContact(name: "Maya", address: "maya@example.com"), sam = MailContact(name: "sam@example.com", address: "sam@example.com"), leo = MailContact(name: "Leo\r\nBcc: spy@example.com", address: "leo@example.com")
private let design = "<!DOCTYPE html><html><head><meta charset=\"iso-8859-1\"><style>td{color:red}</style></head><body><table><tr><td>Sale &amp; more</td></tr></table><img src=\"cid:Logo%40x\"><img src=\"https://example.com/a.png\"></body></html>"

struct ForwardTests {
    private func message(text: String? = nil, html: String? = nil, subject: String? = "Dinner", files: [MailAttachment] = [], embedded: [MailAttachment] = []) -> MailMessage {
        MailMessage(id: "m", from: maya, to: [sam, leo], cc: [sam], date: Date(timeIntervalSince1970: 1_700_000_000), text: text, html: html.map(HTMLBody.init), source: html, attachments: files, embedded: embedded, subject: subject, messageID: "<1@x>", references: "<0@x>")
    }

    @Test func aPlainEmailIsForwardedWithItsHeader() throws {
        var draft = Draft.forward(message(text: "Hi\r\n> quoted"), subject: "Other")
        #expect(draft.isForward && draft.to.isEmpty && draft.body.isEmpty && draft.original == nil && draft.incoming == nil && !draft.isReply)
        #expect(draft.inReplyTo == nil && draft.references == nil && draft.subject == "Fwd: Dinner")
        let lines = draft.quoted.components(separatedBy: "\n")
        #expect(lines[0].contains("Forwarded message") && lines[1] == "From: Maya <maya@example.com>" && lines[2].hasPrefix("Date: ") && lines[3] == "Subject: Dinner")
        #expect(lines[4] == "To: sam@example.com, Leo Bcc: spy@example.com <leo@example.com>" && lines[5] == "Cc: sam@example.com" && Array(lines[6...]) == ["", "Hi", "> quoted"])
        (draft.to, draft.body) = ("a@example.com", "Look")
        #expect(!draft.encoded.contains("text/html") && !draft.encoded.contains("In-Reply-To"))
        #expect(try MailMessage(received(draft.encoded)).text?.replacing("\r\n", with: "\n") == "Look\n\n" + draft.quoted)
        // With formatting, everything is in both versions.
        draft.rich = RichText(paragraphs: [.init(runs: [.init(text: "Look", style: .init(isBold: true))])])
        #expect(try MailMessage(received(draft.encoded)).source?.contains("&gt; quoted") == true)
    }

    @Test(arguments: [("Dinner", "Fwd: Dinner"), ("Fwd: Dinner", "Fwd: Dinner"), ("FW: Dinner", "FW: Dinner"), ("Re: Dinner", "Fwd: Re: Dinner"), ("Fwding", "Fwd: Fwding"), ("", "Fwd: ")])
    func theSubjectIsMarkedOnce(subject: String, result: String) { #expect(Draft.forward(message(subject: subject), subject: "x").subject == result) }

    @Test func withoutASubjectNothingIsMadeUp() {
        #expect(Draft.forward(message(subject: nil), subject: MailThread.noSubject).subject == "Fwd: ")
        #expect(Draft.forward(message(subject: "a\r\nBcc: spy@example.com"), subject: "").encoded.components(separatedBy: "\r\n").allSatisfy { !$0.hasPrefix("Bcc") })
    }

    /// The design, its picture and its files all arrive as they were, under your own words.
    @Test func aDesignedEmailArrivesAsItWas() throws {
        var draft = Draft.forward(message(html: design), subject: "")
        (draft.to, draft.body) = ("a@example.com", "Look <here>")
        draft.original?.pictures = [DraftFile(name: "logo.png", type: "image/png", data: Data([1, 2, 3]), contentID: "<logo@x>\r\nBcc: spy@example.com")]
        draft.files = [DraftFile(name: "a.pdf", type: "application/pdf", data: Data([4, 5]), contentID: "<b@x>"), DraftFile(name: "b.eml", type: "message/rfc822", data: Data([13, 10, 0, 255])), DraftFile(name: "c", type: "text/plain\r\nBcc: spy@example.com", data: Data([6]))]
        #expect(draft.encoded.components(separatedBy: "\r\n").allSatisfy { !$0.hasPrefix("Bcc") })
        draft.original?.pictures = [DraftFile(name: "logo.png", type: "image/png", data: Data([1, 2, 3]), contentID: "<Logo@x>")]
        let sent = try received(draft.encoded), root = try #require(sent.payload), set = try #require(root.parts?.first)
        #expect(root.mimeType == "multipart/mixed" && set.mimeType == "multipart/related" && set.parts?.map(\.mimeType) == ["multipart/alternative", "image/png"])
        #expect(set.parts?.first?.parts?.map(\.mimeType) == ["text/plain", "text/html"])
        #expect(set.parts?.last?.header("Content-ID") == "<Logo@x>" && set.parts?.last?.header("Content-Disposition")?.hasPrefix("inline") == true)
        #expect(root.parts?.dropFirst().map(\.mimeType) == ["application/pdf", "application/octet-stream", "application/octet-stream"])
        #expect(root.parts?.dropFirst().map { Data(base64URL: $0.body?.data ?? "") } == [Data([4, 5]), Data([13, 10, 0, 255]), Data([6])])
        let mail = MailMessage(sent), page = try #require(mail.source)
        #expect(page.hasPrefix("<!DOCTYPE html><div>Look &lt;here&gt;</div>") && page.contains("From: Maya &lt;maya@example.com&gt;"))
        #expect(page.hasSuffix(design.replacing("<!DOCTYPE html>", with: "").replacing("<meta charset=\"iso-8859-1\">", with: "")))
        #expect(mail.text?.hasPrefix("Look <here>\r\n\r\n---------- Forwarded message") == true && mail.text?.contains("Sale & more") == true)
    }

    @Test func aSavedForwardComesBackWhole() throws {
        var draft = Draft.forward(message(text: "Sale\n\nToday", html: design), subject: "")
        (draft.to, draft.body) = ("a@example.com", "One\n\nTwo")
        draft.rich = RichText(paragraphs: [.init(runs: [.init(text: "One", style: .init(isBold: true))]), .init(), .init(runs: [.init(text: "Two")])])
        draft.original?.pictures = [DraftFile(name: "logo.png", type: "image/png", data: Data([1, 2, 3]), contentID: "<Logo@x>")]
        draft.files = [DraftFile(name: "a.pdf", type: "application/pdf", data: Data([4, 5]))]
        // More than once, because a draft can be saved again and again.
        var again = draft
        for _ in 0..<3 {
            again = try reopened(again)
            #expect(again.body == draft.body && again.rich == draft.rich && again.quoted == draft.quoted && again.isForward && again.warning == nil && again.threadID == nil)
            #expect(again.original?.header == draft.original?.header && again.original?.pictures.map(\.data) == [Data([1, 2, 3])] && again.files.map(\.name) == ["a.pdf"])
        }
        #expect(again.html == draft.html)
        // With nothing of your own yet, there is still nothing.
        draft.rich = nil
        draft.body = ""
        #expect(try reopened(draft).body.isEmpty && reopened(draft).original != nil)
    }

    /// Another app can take the marks out. The words stay, and it says that the design won't.
    @Test func aForwardChangedElsewhereWarns() throws {
        let page = try #require(Draft.forward(message(text: "Sale", html: design), subject: "").html).replacing(/<!--nightjar-[a-z]+-->/, with: "")
        func part(_ type: String, _ text: String) -> GmailPart { GmailPart(mimeType: type, filename: nil, headers: nil, body: .init(size: text.utf8.count, data: Data(text.utf8).base64URL, attachmentId: nil), parts: nil) }
        let payload = GmailPart(mimeType: "multipart/alternative", filename: nil, headers: nil, body: nil, parts: [part("text/plain", "Mine\n\nSale"), part("text/html", page)])
        let draft = try Draft(GmailMessage(id: "m", labelIds: nil, snippet: nil, internalDate: nil, payload: payload), savedID: "d", files: [], fetched: [:])
        #expect(draft.body == "Mine\n\nSale" && draft.original == nil && draft.warning?.contains("formatting") == true)
    }

    /// Changed in an app that only edits the plain version, and leaves the rest as it was.
    @Test func newWordsInOnlyThePlainVersionAreKept() throws {
        var draft = Draft.forward(message(text: "Sale", html: design), subject: "")
        draft.body = "Old words"
        func part(_ type: String, _ text: String) -> GmailPart { GmailPart(mimeType: type, filename: nil, headers: nil, body: .init(size: text.utf8.count, data: Data(text.utf8).base64URL, attachmentId: nil), parts: nil) }
        func opened(_ text: String) throws -> Draft {
            let payload = GmailPart(mimeType: "multipart/alternative", filename: nil, headers: nil, body: nil, parts: [part("text/plain", text), part("text/html", try #require(draft.html))])
            return try Draft(GmailMessage(id: "m", labelIds: nil, snippet: nil, internalDate: nil, payload: payload), savedID: "d", files: [], fetched: [:])
        }
        for changed in [draft.fullBody.replacing("Old", with: "New"), "Old words, and more\n\n" + draft.quoted] {
            let again = try opened(changed)
            #expect(again.fullBody == changed && again.original == nil && again.warning != nil)
        }
        // Where words are split is part of what they say.
        draft.body = "nowhere"
        #expect(try opened(draft.fullBody.replacing("nowhere", with: "now here")).fullBody.hasPrefix("now here"))
        draft.body = "Old words"
        // The original's words changed, with its header laid out in another way.
        let wrapped = try opened(draft.fullBody.replacing("From: Maya", with: "From:\nMaya").replacing("Sale", with: "Sold"))
        #expect(wrapped.body == "Old words" && wrapped.quoted.hasSuffix("Sold") && wrapped.quoted.hasPrefix("---------- Forwarded") && wrapped.original != nil)
        // Only laid out differently.
        #expect(try opened(draft.fullBody.replacing("\n\n", with: "\r\n \r\n")).original != nil)
    }

    @Test func everyPieceOfAnEmailIsInItsPlainVersion() throws {
        func part(_ type: String, _ text: String) -> GmailPart { GmailPart(mimeType: type, filename: nil, headers: nil, body: .init(size: text.utf8.count, data: Data(text.utf8).base64URL, attachmentId: nil), parts: nil) }
        func mixed(_ parts: [GmailPart]) -> GmailPart { GmailPart(mimeType: "multipart/mixed", filename: nil, headers: nil, body: nil, parts: parts) }
        #expect(mixed([part("text/plain", "Hello"), part("text/html", "<table><tr><td>Terms</td></tr></table>")]).content().text == "Hello\n\nTerms")
        #expect(mixed([part("text/plain", "Hello"), part("text/html", "<html><body></body></html>")]).content().text == "Hello")
        #expect(mixed([part("text/html", "<p>Only</p>")]).content().text == nil)
    }

    @Test func theWordsCountTowardsTheLimit() {
        var draft = Draft(to: "a@example.com", body: String(repeating: "x", count: 1000))
        #expect(draft.size == 1000)
        draft.original = ForwardedHTML(header: "h", html: String(repeating: "y", count: 5000))
        #expect(draft.size > 6900)
    }

    /// A design over several lines comes back the same, though its line ends change on the way.
    @Test func aSavedForwardOverSeveralLinesReopens() throws {
        var draft = Draft.forward(message(text: "Sale\r\nMore", html: "<table>\n<tr><td>Sale</td></tr>\n</table>\n<p>More</p>"), subject: "")
        draft.body = "One\n\nTwo"
        let again = try reopened(try reopened(draft))
        #expect(again.body == draft.body && again.quoted == draft.quoted && again.warning == nil && !again.quoted.contains("\r"))
        #expect(again.html?.replacing("\r\n", with: "\n") == draft.html)
    }

    @Test func forwardingAForwardKeepsBoth() throws {
        let first = try #require(Draft.forward(message(html: design), subject: "").html)
        var second = Draft.forward(message(html: first), subject: "")
        second.body = "Again"
        let again = try reopened(second)
        #expect(again.body == "Again" && again.html == second.html && again.original?.html.contains("Sale &amp; more") == true)
    }

    /// Drafts saved in Gmail before the app was renamed have its old name in their marks.
    @Test func aForwardSavedBeforeTheRenameComesBackWhole() throws {
        func renamed(_ page: String) -> String { page.replacing("<!--nightjar-", with: "<!--opal-") }
        func part(_ type: String, _ text: String) -> GmailPart { GmailPart(mimeType: type, filename: nil, headers: nil, body: .init(size: text.utf8.count, data: Data(text.utf8).base64URL, attachmentId: nil), parts: nil) }
        func opened(_ draft: Draft, _ page: String) throws -> Draft {
            let payload = GmailPart(mimeType: "multipart/alternative", filename: nil, headers: nil, body: nil, parts: [part("text/plain", draft.fullBody), part("text/html", page)])
            return try Draft(GmailMessage(id: "m", labelIds: nil, snippet: nil, internalDate: nil, payload: payload), savedID: "d", files: [], fetched: [:])
        }
        var draft = Draft.forward(message(text: "Sale", html: design), subject: "")
        draft.body = "One\n\nTwo"
        let page = try #require(draft.html), old = renamed(page)
        #expect(old.contains("<!--opal-forward-->") && old.contains("<!--opal-original-->") && !old.contains("<!--nightjar-"))
        let again = try opened(draft, old)
        #expect(again.body == draft.body && again.quoted == draft.quoted && again.isForward && again.warning == nil)
        #expect(again.original != nil && again.original?.header == draft.original?.header)
        // Saved again, it has the new ones.
        #expect(again.html == page)

        // A forward of a forward has two pairs, and only the first is its own, whichever name each has.
        for (inner, isOld) in [(old, false), (page, true), (old, true)] {
            var second = Draft.forward(message(text: "Sale", html: inner), subject: "")
            second.body = "Again"
            let whole = try #require(second.html), start = try #require(whole.range(of: "<!--nightjar-forward-->")), end = try #require(whole.range(of: "<!--nightjar-original-->"))
            let saved = isOld ? renamed(String(whole[..<end.upperBound])) + whole[end.upperBound...] : whole
            #expect(start.upperBound < end.lowerBound)
            let reopened = try opened(second, saved)
            #expect(reopened.body == "Again" && reopened.quoted == second.quoted && reopened.warning == nil && reopened.html == whole)
        }
    }

    @Test func everyFileComesAlongAndPicturesAreRecognised() throws {
        let logo = MailAttachment(name: "Attachment", size: 3, type: "image/png", position: 0, attachmentID: "a", contentID: "<Logo@x>"), pdf = MailAttachment(name: "a.pdf", size: 3, type: "application/pdf", position: 1, attachmentID: "b", contentID: "<other@x>")
        let draft = Draft.forward(message(html: design, files: [pdf], embedded: [logo]), subject: "")
        #expect(draft.incoming == Draft.Incoming(messageID: "m", files: [logo, pdf], pictures: [0]))
        // Named in a link, a note or the words, or not a picture at all, so it stays where it can be taken off.
        for html in ["<a href=\"cid:other@x\">x</a>", "<!-- <img src=\"cid:other@x\"> -->", "cid:other@x", "<img src=\"cid:other@x\">"] {
            #expect(Draft.forward(message(html: html, files: [pdf]), subject: "").incoming?.pictures == [])
        }
        // A picture that the design only talks about.
        let photo = MailAttachment(name: "photo.jpg", size: 3, type: "image/jpeg", position: 3, attachmentID: "d", contentID: "<photo@x>")
        for html in ["<p title='Example: src=\"cid:photo@x\"'>Instructions</p>", "<p title=\"a > b\" lang='url(cid:photo@x)'>x</p>", "<p src=\"cid:photo@x\">x</p>", "<title><img src=\"cid:photo@x\"></title>", "<title></titlebar><img src=\"cid:photo@x\"></title>", "<style>/* url(cid:photo@x) */</style>", "<img src=\"cid:photo@x\" alt=\"never closed",
                     "<p>Write src=\"cid:photo@x\" or url(cid:photo@x) in it</p>", "<div data-src=\"cid:photo@x\">x</div>", "<style>p{}</style> src=\"cid:photo@x\""] {
            #expect(Draft.forward(message(html: html, files: [photo]), subject: "").incoming?.pictures == [])
        }
        for html in ["<style>p{background:url('cid:photo@x')}</style>", "<style>/* </stylesheet> */ p{background:url(cid:photo@x)}</STYLE >", "<title>x</title/><img src=\"cid:photo@x\">", "<img alt=\"a\" src=\"cid:photo@x\">", "<img\nsrc=cid:photo@x>", "<!--><img src=\"cid:photo@x\">", "<IMG ALT=\"a > b\" SRC=\"cid:photo@x\"/>", "<p title=\"it's\">x</p><img/src=\"cid:photo@x\">", "<img srcset=\"a.png 1x, cid:photo@x 2x\">", "<td background=\"cid:photo%40x\">", "<td style=\"background:url(&quot;cid:photo@x&quot;)\">", "a < b <img src=\"cid:photo@x\">"] {
            #expect(Draft.forward(message(html: html, files: [photo]), subject: "").incoming?.pictures == [3])
        }
        let outlook = MailAttachment(name: "image001.PNG", size: 3, position: 2, attachmentID: "c", contentID: "<other@x>")
        #expect(Draft.forward(message(html: "<img src=cid:other@x>", files: [outlook]), subject: "").incoming?.pictures == [2])
        #expect(ForwardedHTML.pictures(in: design).contains("logo@x") && ForwardedHTML.pictures(in: "<img src='CID:a&amp;b'><td style=\"background:url(cid:c)\">") == ["a&b", "c"])
    }

    @Test(arguments: [
        ("<style>p{}</style><title>No</title><h1>Winter&nbsp;sale</h1><p>Up to <b>40%</b> off\n  coats</p>", "Winter sale\n\nUp to 40% off coats"),
        ("<table><tr><td>One</td><td>1.00</td></tr><tr><td>Two</td><td>2.00</td></tr></table>", "One 1.00\nTwo 2.00"),
        ("<ul><li>a</li><li>b</li></ul>c", "• a\n• b\n\nc"), ("a<br><br><br><br>b", "a\n\nb"), ("<img alt='A coat' src=x><img src=y>", "A coat"),
        ("See <a href=\"https://example.com/a\">this</a>.", "See this (https://example.com/a)."), ("<a href=\"https://example.com\">https://example.com</a>", "https://example.com"),
        ("1 < 2 & 3", "1 < 2 & 3"), ("<!-- hidden -->x<script>if (a > b) {}</script>y", "xy"), ("<p title=\"a > b\">x</p>", "x"), ("<img src=\"data:image/png;base64,\(String(repeating: "A", count: 50_000))\">x", "x"), ("a <b", "a"), ("<p title=\"a>x", "x"), ("a<!-- never closed", "a"), ("", ""),
    ])
    func designsHaveReadableWords(html: String, text: String) { #expect(HTMLText.plain(html) == text) }

    @Test func brokenHTMLDoesNotTakeForEver() {
        let clock = ContinuousClock()
        for piece in ["<a title=\"x", "<a title=\"x>", "<a '\">", "< <style>", "<a href=\"https://example.com/a\">x</a> ", "<!--", "<", "<style>/*", "<!-->", "<style></stylex>"] {
            let time = clock.measure { _ = (HTMLText.plain(String(repeating: piece, count: 5_000)), ForwardedHTML.pictures(in: String(repeating: piece, count: 5_000))) }
            #expect(time < .seconds(5), "\(piece)")
        }
        // One long run of spaces where an address should be.
        #expect(clock.measure { _ = ForwardedHTML.pictures(in: "<style>url(" + String(repeating: " ", count: 60_000) + "x</style>") } < .seconds(5))
    }
}

@MainActor
struct IncomingFilesTests {
    private func file(_ name: String, _ position: Int, size: Int = 3, id: String? = nil) -> MailAttachment { MailAttachment(name: name, size: size, type: "application/pdf", position: position, attachmentID: name, contentID: id) }
    /// Runs until there is nothing more to try, and gives what arrived.
    private final class Arrivals { var files: [DraftFile] = [], pictures: [DraftFile] = [], finished = 0 }

    private func start(_ incoming: IncomingFiles, _ service: ControlledService, into arrivals: Arrivals, limit: Int = 100) {
        incoming.start({ try await service.attachment($0, of: $1, progress: $2) }, room: { limit - (arrivals.files + arrivals.pictures).reduce(0) { $0 + $1.data.count } },
                       add: { if $1 { arrivals.pictures.append($0) } else { arrivals.files.append($0) } }, finished: { arrivals.finished += 1 })
    }

    @Test func filesArriveInOrderAndPicturesGoToTheDesign() async {
        let service = ControlledService([]), arrivals = Arrivals(), incoming = IncomingFiles(.init(messageID: "m", files: [file("a.pdf", 0), file("logo.png", 1, id: "<Logo@x>"), file("b.pdf", 2)], pictures: [1]))
        await service.setFiles(["a.pdf": Data([1]), "logo.png": Data([2]), "b.pdf": Data([3])])
        #expect(incoming.isLoading)
        start(incoming, service, into: arrivals)
        // Appearing again, such as after the camera, doesn't fetch anything twice.
        start(incoming, service, into: arrivals)
        await incoming.settle()
        #expect(arrivals.files.map(\.data) == [Data([1]), Data([3])] && arrivals.pictures.map(\.contentID) == ["<Logo@x>"] && incoming.items.isEmpty && arrivals.finished == 1)
        #expect(await service.downloads == ["a.pdf", "logo.png", "b.pdf"])
    }

    @Test func aFailureKeepsTheRestAndCanBeTriedAgain() async {
        let service = ControlledService([]), arrivals = Arrivals(), incoming = IncomingFiles(.init(messageID: "m", files: [file("a.pdf", 0), file("b.pdf", 1)]))
        await service.setFiles(["b.pdf": Data([2])])
        start(incoming, service, into: arrivals)
        await incoming.settle()
        #expect(!incoming.isLoading && incoming.failed.map(\.file.name) == ["a.pdf"] && incoming.failed.first?.problem == .failed(.fileUnavailable) && arrivals.files.count == 1)
        await service.setFiles(["a.pdf": Data([1])])
        incoming.forgetProblems()
        start(incoming, service, into: arrivals)
        await incoming.settle()
        #expect(arrivals.files.map(\.name) == ["b.pdf", "a.pdf"] && incoming.items.isEmpty && arrivals.finished == 2)
    }

    @Test func whatDoesNotFitIsNotFetched() async {
        let service = ControlledService([]), arrivals = Arrivals(), incoming = IncomingFiles(.init(messageID: "m", files: [file("a.pdf", 0, size: 60), file("b.pdf", 1, size: 60), file("c.pdf", 2, size: 1)]))
        // The last one is bigger than it was said to be.
        await service.setFiles(["a.pdf": Data(count: 60), "b.pdf": Data(count: 60), "c.pdf": Data(count: 50)])
        start(incoming, service, into: arrivals)
        await incoming.settle()
        #expect(arrivals.files.map(\.name) == ["a.pdf"] && incoming.failed.map(\.problem) == [.tooBig, .tooBig])
        #expect(await service.downloads == ["a.pdf", "c.pdf"])
        incoming.removeFailed()
        #expect(incoming.items.isEmpty && !incoming.isLoading)
    }

    @Test func takingOneOffOrClosingStopsIt() async {
        let service = ControlledService([]), arrivals = Arrivals(), incoming = IncomingFiles(.init(messageID: "m", files: [file("a.pdf", 0), file("b.pdf", 1)]))
        await service.setFiles(["a.pdf": Data([1]), "b.pdf": Data([2])])
        await service.downloading.close()
        start(incoming, service, into: arrivals)
        await service.downloading.waitForArrival()
        incoming.remove(0)
        await service.downloading.open()
        await incoming.settle()
        #expect(arrivals.files.map(\.name) == ["b.pdf"])

        let other = IncomingFiles(.init(messageID: "m", files: [file("a.pdf", 0)]))
        await service.downloading.close()
        start(other, service, into: arrivals)
        await service.downloading.waitForArrival(3)
        other.stop()
        await service.downloading.open()
        await other.settle()
        #expect(arrivals.files.count == 1 && other.isLoading)
    }

    @Test func forwardingNeedsTheWholeNewestEmail() async throws {
        let inbox: Set<String> = ["INBOX", "CATEGORY_PERSONAL"], unfinished = GmailMessage(id: "t1", labelIds: nil, snippet: nil, internalDate: nil, payload: nil)
        let service = ControlledService([MailThread(id: "t", sender: "A", subject: "Hi", snippet: "", date: .now, messages: [MessageRef(id: "t0", labels: inbox), MessageRef(id: "t1", labels: ["SENT", "INBOX", "CATEGORY_PERSONAL"])])])
        let mine = MailContact(name: "Me", address: "me@example.com")
        await service.setMessages([MailMessage(id: "t0", from: maya, date: .now, text: "Old", labels: inbox), MailMessage(id: "t1", from: mine, to: [maya], date: .now, labels: inbox, unfinished: unfinished)], in: "t")
        await service.finishing.close()
        let store = MailStore(service: service, address: "me@example.com")
        await store.start()
        store.open(try #require(store.threads.first))
        await eventually { store.replyTarget != nil }
        store.forward(try #require(store.replyTarget))
        #expect(store.draft == nil)
        await service.finishing.open()
        await store.settle()
        // Your own newest email, not the one before it.
        store.forward(try #require(store.replyTarget))
        #expect(store.draft?.quoted.hasSuffix("Long") == true && store.draft?.quoted.contains("me@example.com") == true && store.draft?.threadID == nil)
        #expect(await service.changes == 0)
        store.stop()
    }

    @Test @MainActor func aLongDesignIsForwardedOnceItIsReady() async throws {
        let labels: Set = ["INBOX", "CATEGORY_PERSONAL"], long = "<table><tr><td>Sale</td></tr></table>" + String(repeating: "<p>More</p>", count: 5_000)
        let service = ControlledService([MailThread(id: "t", sender: "A", subject: "Hi", snippet: "", date: .now, messages: [MessageRef(id: "t0", labels: labels)])])
        await service.setMessages([MailMessage(id: "t0", from: maya, date: .now, source: long, labels: labels)], in: "t")
        let store = MailStore(service: service, address: "me@example.com")
        await store.start()
        store.open(try #require(store.threads.first))
        await store.settle()
        let newest = try #require(store.replyTarget)
        store.forward(newest)
        store.forward(newest)
        #expect(store.draft == nil)
        await eventually { store.draft != nil }
        #expect(store.draft?.original?.html == long && store.draft?.quoted.contains("Sale\n\nMore") == true)
        store.draft = nil
        // Left before it was ready, so nothing opens over what came next.
        store.forward(newest)
        store.closeThread()
        await eventually { !store.isPreparingForward }
        #expect(store.draft == nil)
        store.stop()
    }
}

/// Through Gmail and back, with the files fetched as they would be.
extension GmailServiceTests {
    /// Saves it, then opens what was really uploaded, the way Gmail hands it back.
    @Test func aSavedForwardReopensFromGmail() async throws {
        func json(_ part: GmailPart, _ path: String) -> [String: Any] {
            // Files are asked for by themselves, as Gmail does.
            let isFile = part.header("Content-ID") != nil || part.filename?.isEmpty == false
            var body: [String: Any] = ["size": part.body?.size ?? 0]
            body[isFile ? "attachmentId" : "data"] = isFile ? "file" + path : part.body?.data ?? ""
            return ["mimeType": part.mimeType ?? "", "filename": part.filename ?? "", "headers": (part.headers ?? []).map { ["name": $0.name, "value": $0.value] }, "body": body,
                    "parts": (part.parts ?? []).enumerated().map { json($1, path + "-\($0)") }]
        }
        func files(_ part: GmailPart, _ path: String) -> [String: String] {
            (part.parts ?? []).enumerated().reduce(into: ["file" + path: part.body?.data ?? ""]) { found, item in found.merge(files(item.element, path + "-\(item.offset)")) { a, _ in a } }
        }
        var draft = Draft(to: "a@example.com", subject: "Fwd: Hi", body: "Look")
        (draft.isForward, draft.quoted) = (true, "Forwarded\n\nSale")
        draft.original = ForwardedHTML(header: "Forwarded", html: design, pictures: [DraftFile(name: "logo.png", type: "image/png", data: Data([1]), contentID: "Logo@x")])
        draft.files = [DraftFile(name: "a.pdf", type: "application/pdf", data: Data([4, 5]))]
        // Twice, because what is saved the second time comes from what was opened.
        for _ in 0..<2 {
            try await service { _ in .init() }.save(draft)
            let call = try #require(FakeServer.calls.last { $0.url.path().hasPrefix("/upload/") })
            let encoded = try #require(call.body.components(separatedBy: "Content-Type: message/rfc822\r\n\r\n").last?.components(separatedBy: "\r\n--nightjar-").dropLast().joined(separator: "\r\n--nightjar-"))
            let payload = try #require(try received(encoded, id: "m").payload), contents = files(payload, "")
            let reply = String(decoding: try JSONSerialization.data(withJSONObject: ["id": "d", "message": ["id": "m", "threadId": "t", "payload": json(payload, "")]]), as: UTF8.self)
            let again = try #require(try await service { call in
                let path = call.url.path()
                if path.hasSuffix("/drafts") { return .init(body: "{\"drafts\":[{\"id\":\"d\",\"message\":{\"id\":\"m\"}}]}") }
                if path.contains("/attachments/") { return .init(body: "{\"data\":\"\(contents[call.url.lastPathComponent] ?? "")\"}") }
                return .init(body: reply)
            }.draft(messageID: "m"))
            #expect(again.body == "Look" && again.quoted == draft.quoted && again.isForward && again.warning == nil && again.html == draft.html)
            #expect(again.original?.pictures.map(\.data) == [Data([1])] && again.files.map(\.name) == ["a.pdf"] && again.files.map(\.data) == [Data([4, 5])])
            draft = again
            draft.savedID = nil
            draft.savedMessageID = nil
        }
    }
}
