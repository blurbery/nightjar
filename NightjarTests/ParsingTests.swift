import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Nightjar

struct ContactTests {
    private func addresses(_ header: String?) -> [String] { MailContact.list(header).map(\.address) }

    @Test func onlyRealAddressesAreFound() {
        #expect(addresses("\"old@example.com\" <new@example.com>") == ["new@example.com"])
        #expect(addresses("old@example.com <new@example.com>") == ["new@example.com"])
        #expect(addresses("Maya (home: maya@old.example.com) <maya@example.com>") == ["maya@example.com"])
        #expect(addresses("\"Fernandes, Maya\" <maya@example.com>, Tom <tom@example.com>") == ["maya@example.com", "tom@example.com"])
        #expect(addresses("Team: a@example.com, b@example.com;") == ["a@example.com", "b@example.com"])
        #expect(addresses("undisclosed-recipients:;").isEmpty && addresses("").isEmpty && addresses(nil).isEmpty && addresses("<broken").isEmpty)
    }

    @Test func saysWhenSomeoneCouldNotBeRead() {
        for header in ["\"support desk\"@example.com", "\"a@example.com\"", "a@example.com, nonsense", "\"Open <a@example.com>", "A <a@example.com", "A <a@example.com> <b@example.com>", "A (oops a@example.com"] {
            #expect(!MailContact.parse(header).isComplete, "\(header)")
        }
        for header in [nil, "", "a@example.com,", "undisclosed-recipients:;", "\"A, B\" <a@example.com>, b@example.com"] {
            #expect(MailContact.parse(header).isComplete, "\(header ?? "nil")")
        }
        #expect(addresses("\"a@example.com\"").isEmpty && addresses("\"Open <a@example.com>").isEmpty)
    }

    @Test func names() {
        #expect(MailContact.list("\"Maya \\\"M\\\" Fernandes\" <maya@example.com>").first?.name == "Maya \"M\" Fernandes")
        #expect(MailContact.list("<a@example.com>").first?.name == "a@example.com")
    }
}

struct DraftTests {
    private let me = MailContact(name: "Me", address: "ME@example.com"), maya = MailContact(name: "Maya", address: "maya@example.com")
    private let tom = MailContact(name: "Tom", address: "tom@example.com"), leo = MailContact(name: "Leo", address: "leo@example.com")

    private func reply(_ message: MailMessage, all: Bool = false, own: String = "me@example.com", subject: String = "Dinner") -> Draft {
        .reply(to: message, subject: subject, threadID: "t", ownAddress: own, all: all)
    }

    @Test func encodesUnicodeAndKeepsHeadersOnOneLine() throws {
        let draft = Draft(to: "a@example.com; b@example.com", subject: "Café\r\nBcc: spy@example.com", body: "Olá 👋")
        let lines = draft.encoded.components(separatedBy: "\r\n")
        #expect(lines[0] == "To: a@example.com, b@example.com")
        #expect(!lines.contains { $0.hasPrefix("Bcc") || $0.hasPrefix("References") })
        let word = try #require(lines.first { $0.hasPrefix("Subject: ") }?.firstMatch(of: /B\?(.+)\?=/)?.1)
        #expect(String(decoding: Data(base64Encoded: String(word))!, as: UTF8.self) == "Café Bcc: spy@example.com")
        #expect(lines.last == "Ol=C3=A1 =F0=9F=91=8B" && String(decoding: unquoted(lines.last!), as: UTF8.self) == "Olá 👋")
    }

    /// Spam filters count words hidden in base64 against an email, so they are sent as most email is.
    @Test(arguments: ["Hello", "", "a = b", "ends with space ", "tab\t\nnext \n\n", String(repeating: "long words ", count: 40), String(repeating: "é👋", count: 90), String(repeating: "x", count: 75), String(repeating: "x", count: 76), "\r alone", ".\n--edge\nFrom me", "a\r\nb\r\r\nc", String(repeating: "a", count: 74) + " ", String(repeating: "a", count: 75) + " \nb"])
    func wordsAreSentReadably(text: String) {
        let sent = Draft(to: "a@example.com", body: text).encoded, body = sent[(sent.range(of: "\r\n\r\n")?.upperBound ?? sent.endIndex)...]
        #expect(sent.contains("Content-Transfer-Encoding: quoted-printable") && !sent.contains("base64"))
        #expect(body.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 76 && $0.utf8.allSatisfy { $0 == 9 || (32...126).contains($0) } })
        #expect(String(decoding: unquoted(String(body)), as: UTF8.self) == text.replacing("\n", with: "\r\n"))
    }

    @Test func unfinishedAddressesAreFoundAndLeftOut() {
        let draft = Draft(to: "sam@, a@example.com", cc: "x@example.com\r\nBcc: spy@example.com", subject: "Hi")
        #expect(draft.unfinishedRecipients.first == "sam@" && draft.unfinishedRecipients.count == 2)
        #expect(draft.withoutUnfinished.to == "a@example.com" && draft.withoutUnfinished.cc.isEmpty && draft.withoutUnfinished.unfinishedRecipients.isEmpty)
        #expect(draft.encoded.hasPrefix("To: a@example.com\r\nSubject: Hi\r\n") && !draft.encoded.contains("spy"))
    }

    @Test func onlyRealAddressesCanBeSent() {
        #expect(Draft(to: "a@example.com, b@mail.example.com").isValid)
        #expect(!Draft(to: "").isValid && !Draft(to: "maya").isValid && !Draft(to: "a@example.com, oops").isValid)
    }

    @Test func replyGoesToTheRightPeople() {
        let message = MailMessage(id: "m", from: maya, to: [me, tom], cc: [leo, tom], date: .now, text: "Hi\nthere", messageID: "<2@x>", references: "<1@x>")
        let one = reply(message)
        #expect(one.to == "maya@example.com" && one.cc.isEmpty && one.subject == "Re: Dinner")
        #expect(one.inReplyTo == "<2@x>" && one.references == "<1@x> <2@x>" && one.body.isEmpty && one.fullBody.hasSuffix("> Hi\n> there"))
        #expect(reply(message, all: true, subject: "Re: Dinner").cc == "tom@example.com, leo@example.com")
        #expect(reply(message, all: true, subject: "RE: Dinner").subject == "RE: Dinner")
    }

    @Test func whoItWasSentToInAFewWords() {
        func contact(_ name: String) -> MailContact { MailContact(name: name, address: "\(name.lowercased())@example.com") }
        func summary(to: [String], cc: [String] = [], isComplete: Bool = true) -> String? { MailMessage(id: "m", from: contact("Maya"), to: to.map(contact), cc: cc.map(contact), date: .now, hasUnreadableRecipients: !isComplete).sentTo("ME@example.com") }
        #expect(summary(to: ["Me"]) == "To you" && summary(to: ["Sam", "Me"]) == "To you and 1 other" && summary(to: ["Sam"], cc: ["Leo", "Me"]) == "To you and 2 others")
        #expect(summary(to: ["Sam"]) == "To Sam" && summary(to: ["Sam", "Leo"], cc: ["Nina"]) == "To Sam and 2 others" && summary(to: []) == nil)
        // Someone else is on it too, but there is no telling how many.
        #expect(summary(to: ["Me"], isComplete: false) == "To you and others" && summary(to: ["Sam", "Leo"], isComplete: false) == "To Sam and others" && summary(to: [], isComplete: false)?.contains("can't be read") == true)
    }

    /// Lines end differently depending on who sent the email. Every one of them is quoted.
    @Test(arguments: ["\n", "\r\n", "\r"]) func everyLineIsQuoted(end: String) {
        let draft = reply(MailMessage(id: "m", from: maya, date: .now, text: ["One", "", "Two", "Three"].joined(separator: end)))
        #expect(draft.quoted.hasSuffix(" wrote:\n> One\n> \n> Two\n> Three") && !draft.quoted.contains("\r"))
    }

    @Test func replyEdgeCases() {
        #expect(reply(MailMessage(id: "m", from: maya, to: [me], replyTo: [leo], date: .now)).to == "leo@example.com")
        let unreadable = reply(MailMessage(id: "m", from: maya, date: .now, unreadableReplyTo: "\"desk one\"@example.com"))
        #expect(unreadable.to.isEmpty && !unreadable.isValid && unreadable.warning?.contains("desk one") == true)
        #expect(reply(MailMessage(id: "m", from: maya, date: .now, hasUnreadableRecipients: true), all: true).warning != nil)
        let own = MailMessage(id: "m", from: me, to: [me, tom], date: .now)
        #expect(reply(own).to == "tom@example.com")
        #expect(reply(MailMessage(id: "m", from: me, to: [me], date: .now)).to == "ME@example.com")
        let bare = reply(MailMessage(id: "m", from: maya, date: .now), subject: MailThread.noSubject)
        #expect(bare.subject == "Re: " && bare.references == nil && bare.to == "maya@example.com")
    }
}

struct GmailParsingTests {
    private func message(_ payload: String, extra: String = "") throws -> GmailMessage {
        try JSONDecoder().decode(GmailMessage.self, from: Data("{\"id\":\"m\",\"internalDate\":\"1700000000000\"\(extra),\"payload\":\(payload)}".utf8))
    }
    private func part(_ type: String, _ text: String, _ more: String = "") -> String {
        "{\"mimeType\":\"\(type)\",\"body\":{\"data\":\"\(Data(text.utf8).base64URL)\",\"size\":\(text.utf8.count)}\(more)}"
    }

    @Test func picksTheMessageNotItsAttachments() throws {
        let attached = part("text/html", "<p>Attachment</p>", ",\"headers\":[{\"name\":\"content-disposition\",\"value\":\"attachment\"}]")
        let forwarded = "{\"mimeType\":\"message/rfc822\",\"parts\":[\(part("text/html", "<p>Forwarded</p>"))]}"
        let mail = MailMessage(try message("{\"mimeType\":\"multipart/mixed\",\"parts\":[\(part("text/plain", "Hello")),\(attached),\(forwarded)]}"))
        #expect(mail.text == "Hello" && mail.html == nil)
        #expect(mail.attachments.map(\.name) == ["Attachment", "Attached email"])
    }

    @Test func alternativesAreOneMessageAndMixedPartsAreJoined() throws {
        let both = "{\"mimeType\":\"multipart/alternative\",\"parts\":[\(part("text/plain", "Café")),\(part("text/html", "<h1>Café</h1>"))]}"
        let mail = MailMessage(try message("{\"mimeType\":\"multipart/mixed\",\"parts\":[\(both),\(part("text/plain", "Sent <later>"))]}"))
        #expect(mail.text == "Café\n\nSent <later>")
        #expect(mail.html?.cleaned.hasPrefix("<h1>Café</h1>") == true && mail.html?.cleaned.contains("Sent &lt;later>") == true)
    }

    @Test func showsOneFormatAndSkipsAttachedFolders() throws {
        let formats = "{\"mimeType\":\"multipart/alternative\",\"parts\":[\(part("text/plain", "Plain")),\(part("text/html", "<p>Old</p>")),\(part("text/html", "<h1>Best</h1>"))]}"
        let folder = "{\"mimeType\":\"multipart/mixed\",\"headers\":[{\"name\":\"Content-Disposition\",\"value\":\"attachment\"}],\"parts\":[\(part("text/html", "<p>Inside</p>"))]}"
        let mail = MailMessage(try message("{\"mimeType\":\"multipart/mixed\",\"parts\":[\(formats),\(folder)]}"))
        #expect(mail.html?.cleaned == "<h1>Best</h1>" && mail.text == "Plain" && mail.attachments.count == 1)
    }

    @Test func remembersAnUnreadableReplyAddress() throws {
        let mail = MailMessage(try message("{\"mimeType\":\"text/plain\",\"headers\":[{\"name\":\"Reply-To\",\"value\":\"\\\"help desk\\\"@example.com\"}]}"))
        #expect(mail.replyTo.isEmpty && mail.unreadableReplyTo == "\"help desk\"@example.com")
    }

    @Test func characterSets() throws {
        func text(_ data: Data, _ charset: String) throws -> String? {
            MailMessage(try message("{\"mimeType\":\"text/plain\",\"headers\":[{\"name\":\"Content-Type\",\"value\":\"text/plain; charset=\(charset)\"}],\"body\":{\"data\":\"\(data.base64URL)\"}}")).text
        }
        #expect(try text(Data([0x43, 0x61, 0x66, 0xE9]), "ISO-8859-1") == "Café")
        #expect(try text("こんにちは".data(using: .iso2022JP)!, "ISO-2022-JP") == "こんにちは")
        #expect(try text(Data("Café".utf8), "ISO-8859-1") == "Café")
    }

    @Test func threadsLeaveOutDraftsAndNameEveryRecipient() throws {
        func json(_ id: String, _ label: String, _ to: String) -> String {
            "{\"id\":\"\(id)\",\"labelIds\":[\"\(label)\"],\"payload\":{\"headers\":[{\"name\":\"To\",\"value\":\"\(to)\"},{\"name\":\"Date\",\"value\":\"Mon, 21 Dec 2026 18:00:00 -0500\"}]}}"
        }
        let data = Data("{\"id\":\"t\",\"messages\":[\(json("a", "SENT", "Alice <a@example.com>, Bob <b@example.com>")),\(json("b", "DRAFT", "c@example.com"))]}".utf8)
        let thread = try #require(MailThread(try JSONDecoder().decode(GmailThread.self, from: data)))
        #expect(thread.sender == "To: Alice, Bob" && thread.count == 1 && thread.messages.map(\.id) == ["a"] && thread.subject == MailThread.noSubject)
        #expect(thread.date == Date(timeIntervalSince1970: 1_797_894_000))
    }

    @Test func previewsAreUnescapedOnce() {
        #expect("Fish &amp; chips &#39;n&#39; &amp;lt; it&#8217;s &hellip; &#x41; &bogus;".unescapingHTML == "Fish & chips 'n' &lt; it’s … A &bogus;")
    }
}

struct SimpleHTMLTests {
    private func plain(_ html: String) -> String? { SimpleHTML.text(html).map { String($0.characters) } }

    @Test func ordinaryEmailsBecomeText() {
        #expect(plain("<div dir=\"ltr\">Hello</div>\r\n") == "Hello")
        #expect(plain("<div dir=\"ltr\">Hi Sam,<div><br></div><div>See you\n at  7 &amp; bring cake.</div><div>Maya</div></div>") == "Hi Sam,\n\nSee you at 7 & bring cake.\nMaya")
        #expect(plain("<p>One</p><p>Two</p>Three<br>Four") == "One\n\nTwo\n\nThree\nFour")
        #expect(plain("<ul><li>Milk</li><li>Eggs</li></ul>") == "• Milk\n• Eggs")
        #expect(plain("<ol class=\"x\"><li>One</li><li>Two<ul><li>Dot</li></ul></li><li>Three</li></ol><ol><li>Again</li></ol>") == "1. One\n2. Two\n• Dot\n3. Three\n1. Again")
        #expect(plain("<ol start=\"3\"><li>x</li></ol>") == nil && plain("<ol type=a><li>x</li></ol>") == nil && plain("<ol><li value=\"4\">x</li></ol>") == nil)
        #expect(plain("5 &lt; 6 <b>bold</b> text") == "5 < 6 bold text")
    }

    @Test func linksAndEmphasisSurvive() throws {
        let text = try #require(SimpleHTML.text("See <a href=\"https://example.com/?a=1&amp;b=2\">this</a> and <b>that</b><a href=\"javascript:alert(1)\">x</a>"))
        #expect(text.runs.compactMap(\.link) == [URL(string: "https://example.com/?a=1&b=2")!])
        #expect(text.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
    }

    @Test func aLinkGoesWhereItsOwnAddressSays() {
        let text = SimpleHTML.text("<a data-href=\"https://wrong.example\" title=\"href='https://wrong.example'\" href='https://right.example'>x</a>")
        #expect(text?.runs.compactMap(\.link) == [URL(string: "https://right.example")!])
    }

    @Test(arguments: ["<a href=https://example.com>x</a>", "<a title=\"a > b\" href=\"https://example.com\">x</a>", "<a href=\"https://example.com\" download>x</a>", "<div title=\"a > b\">x</div>",
                      "<a href=\"https://example.com/a&sol;b\">x</a>", "<a href=\"https://example.com/?a=1&copy\">x</a>",
                      "<a href=\"https://example.com/a&#47b\">x</a>", "<a href=\"https://example.com/a&#x2Fb\">x</a>", "<a href=\"https://a.example\">x<a href=\"https://b.example\">y</a></a>"])
    func anUnusualTagIsLeftToTheWebPage(html: String) { #expect(SimpleHTML.text(html) == nil) }

    @Test(arguments: ["<table><tr><td>x</td></tr></table>", "<div style=\"color:red\">x</div>", "<img src=x>", "<style>p{}</style>x", "<h1>x</h1>", "<script>x</script>", "broken <", "<div", "<div> </div>", ""])
    func anythingElseStaysAWebPage(html: String) { #expect(SimpleHTML.text(html) == nil) }
}

struct AddressEntryTests {
    @Test(arguments: [
        ("sam@example.com", [], "sam@example.com"),
        ("sam@example.com,", ["sam@example.com"], ""),
        ("sam@example.com ", ["sam@example.com"], ""),
        ("a@example.com; b@example.com\nc@exam", ["a@example.com", "b@example.com"], "c@exam"),
        ("a@example.com b@example.com", ["a@example.com"], "b@example.com"),
        ("sam,", ["sam"], ""),
        ("Sam Lee", [], "Sam Lee"),
        ("Sam <sam@example.com", [], "Sam <sam@example.com"),
        ("Sam <sam@example.com>", ["sam@example.com"], ""),
        ("\"Lee, Sam\" <sam@example.com>, b@example.com,", ["sam@example.com", "b@example.com"], ""),
        ("\"old@example.com\" <new@example.com>", ["new@example.com"], ""),
        (" ,; ", [], ""),
        ("Alice <alice@example.com> bob@example.com,", [], "Alice <alice@example.com> bob@example.com,"),
        ("Alice <alice@example.com> \"Bob\",", [], "Alice <alice@example.com> \"Bob\","),
    ] as [(String, [String], String)])
    func addressesFinishAsYouType(typed: String, done: [String], rest: String) {
        let result = AddressEntry.split(typed)
        #expect(result.done == done && result.rest == rest)
    }
}

struct DraftFileTests {
    /// A photo as a camera makes it, with where it was taken.
    private func photo(_ width: Int, _ height: Int, clear: Bool = false) throws -> Data {
        let info = clear ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: clear ? 0.5 : 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData(), type = clear ? UTType.png : .jpeg
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 10.0, kCGImagePropertyGPSLatitudeRef: "N"]] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
    private func properties(_ data: Data) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    @Test func photosLoseTheirLocationAndExtraSize() throws {
        let original = try photo(4000, 3000)
        #expect(try properties(original)[kCGImagePropertyGPSDictionary] != nil)
        let file = try #require(DraftFile.image(original, name: "IMG_1.HEIC")), found = try properties(file.data)
        #expect(file.name == "IMG_1.jpg" && file.type == "image/jpeg" && file.preview != nil)
        #expect(found[kCGImagePropertyGPSDictionary] == nil)
        #expect(found[kCGImagePropertyPixelWidth] as? Int == 2560)
        #expect(DraftFile.image(try photo(40, 30, clear: true), name: "logo.png")?.type == "image/png")
        #expect(DraftFile.image(Data("not an image".utf8), name: "x.jpg") == nil)
    }

    @Test func movingPicturesKeepMovingAndLoseTheRest() throws {
        let picture = try #require(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(try photo(20, 10) as CFData, nil)!, 0, nil)), made = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(made, UTType.gif.identifier as CFString, 3, nil))
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 4]] as CFDictionary)
        for _ in 0..<3 { CGImageDestinationAddImage(destination, picture, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.5]] as CFDictionary) }
        #expect(CGImageDestinationFinalize(destination))
        // A comment, which is where a GIF can hold anything at all. It goes before the closing byte.
        let secret = Data("Taken at home".utf8), original = (made as Data).dropLast() + Data([0x21, 0xFE, UInt8(secret.count)]) + secret + Data([0, 0x3B])
        let file = try #require(DraftFile.image(original, name: "wave.gif")), source = try #require(CGImageSourceCreateWithData(file.data as CFData, nil))
        #expect(file.type == "image/gif" && file.data.range(of: secret) == nil && original.range(of: secret) != nil)
        #expect(CGImageSourceGetCount(source) == 3)
        #expect((try properties(file.data)[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFDelayTime] as? Double == 0.5)
        #expect(((CGImageSourceCopyProperties(source, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFLoopCount] as? Int == 4)
    }

    @Test func filesAreSentAsTheyAre() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let small = folder.appending(path: "Notes.pdf"), big = folder.appending(path: "Film.mov"), odd = folder.appending(path: "thing.zzunknown")
        for url in [small, odd] { try Data([1, 2, 3]).write(to: url) }
        FileManager.default.createFile(atPath: big.path(), contents: nil)
        // Takes no real space, but says it is too big.
        try FileHandle(forWritingTo: big).truncate(atOffset: UInt64(DraftFile.limit + 1))
        let long = folder.appending(path: "long.bin"), bytes = Data((0..<300_000).map { UInt8($0 % 251) })
        try bytes.write(to: long)
        #expect(try DraftFile.file(at: long).data == bytes)
        let file = try DraftFile.file(at: small)
        #expect(file.name == "Notes.pdf" && file.type == "application/pdf" && file.data == Data([1, 2, 3]))
        #expect(try DraftFile.file(at: odd).type == "application/octet-stream")
        #expect(throws: DraftFile.Problem.tooBig) { try DraftFile.file(at: big) }
        #expect(throws: DraftFile.Problem.unreadable) { try DraftFile.file(at: folder.appending(path: "gone.pdf")) }
    }

    @Test func scannedPagesBecomeOnePDF() async throws {
        let page = try #require(UIImage(data: try photo(600, 800)))
        let file = try await DraftFile.scan(ScannedPages(count: 2) { _ in page }, name: "Scan")
        #expect(file.name == "Scan.pdf" && file.type == "application/pdf" && file.preview != nil)
        #expect(CGPDFDocument(CGDataProvider(data: file.data as CFData)!)?.numberOfPages == 2)
        await #expect(throws: DraftFile.Problem.unreadable) { try await DraftFile.scan(ScannedPages(count: 0) { _ in page }, name: "Scan") }
    }

    @Test func imagesTravelBesideTheText() throws {
        var draft = Draft(to: "a@example.com", subject: "Hi", body: "Look")
        draft.files = [DraftFile(name: "caf\u{e9} \"1\"\r\nX: y.jpg", type: "image/jpeg", data: Data([1, 2, 3]))]
        let text = draft.encoded, edge = "nightjar-\(draft.id.uuidString)"
        let parts = text.components(separatedBy: "\r\n--\(edge)")
        #expect(parts.count == 4 && parts[3] == "--\r\n")
        #expect(parts[0].contains("Content-Type: multipart/mixed; boundary=\"\(edge)\""))
        #expect(parts[1].hasSuffix("\r\n\r\nLook"))
        #expect(parts[2].hasSuffix("\r\n\r\nAQID"))
        #expect(parts[2].contains("filename=\"caf_ _1_ X: y.jpg\"; filename*=UTF-8''caf%C3%A9%20%221%22%20X%3A%20y.jpg\r\n"))
        #expect(!parts[2].contains("\r\nX: y"))
    }
}

struct RichTextTests {
    private typealias Run = RichText.Run
    private let everything = RichText(paragraphs: [
        .init(runs: [Run(text: "Big & <bold>", style: .init(isBold: true, size: 28, color: 0x6B45E8))], alignment: .center),
        .init(),
        .init(runs: [Run(text: "Some "), Run(text: "leaning", style: .init(isItalic: true, isUnderlined: true)), Run(text: " and "), Run(text: "gone", style: .init(isStruck: true, size: 13, font: "Georgia"))]),
        .init(runs: [Run(text: "One")], list: .decimal), .init(runs: [Run(text: "Two")], list: .decimal),
        .init(runs: [Run(text: "Dash")], indent: 1, list: .hyphen), .init(runs: [Run(text: "Dot")], list: .disc),
        .init(runs: [Run(text: "Set  in")], alignment: .right, indent: 2),
    ])

    @Test func formattingSurvivesBecomingHTMLAndBack() throws {
        #expect(try #require(RichText(html: everything.html)) == everything)
        #expect(!everything.html.contains("<bold>"))
        #expect(everything.plain == "Big & <bold>\n\nSome leaning and gone\n1. One\n2. Two\n    - Dash\n• Dot\n        Set  in")
        #expect(!everything.isPlain && RichText("a\n\nb").isPlain && RichText("a\n\nb").plain == "a\n\nb")
    }

    @Test @MainActor func formattingSurvivesTheScreenAndBack() {
        for scale in [1.0, 1.35] {
            #expect(RichText(everything.attributed(scale: scale), scale: scale) == everything)
            for text in ["", "a", "a\n", "\n", "a\n\nb", "\u{1F469}\u{200D}\u{1F680} x"] { #expect(RichText(RichText(text).attributed(scale: scale), scale: scale).plain == text) }
        }
    }

    @Test(arguments: ["<a href=\"https://x.example\">x</a>", "<img src=\"x\">", "<div class=\"x\">x</div>", "<div style=\"position:fixed\">x</div>", "<b>x", "<b><i>x</b></i>", "<ul><li>a<ul><li>b</li></ul></li></ul>", "<script>x</script>", "<div"])
    func formattingItCannotKeepIsRefused(html: String) { #expect(RichText(html: html) == nil) }

    @Test(arguments: ["  Set in", "    Four", " One", "End ", "End  ", "a   b", "&nbsp; typed", "   "])
    func spacesSurvive(words: String) throws {
        for style in [RichText.Style(), .init(isBold: true)] {
            let text = RichText(paragraphs: [.init(runs: [Run(text: "x", style: .init(isItalic: true))]), .init(runs: [Run(text: words, style: style)])])
            #expect(try #require(RichText(html: text.html)) == text)
        }
    }

    @Test func aFontNameCannotBreakOutOfItsStyle() {
        let text = RichText(paragraphs: [.init(runs: [Run(text: "x", style: .init(font: "A'\"><script>"))])])
        #expect(!text.html.contains("<script") && RichText(html: text.html) != nil)
    }

    @Test func anEmailWithFormattingCarriesBothKinds() {
        var draft = Draft(to: "a@example.com", body: "x", quoted: "On Monday, Sam wrote:\n> hi")
        #expect(!draft.encoded.contains("text/html"))
        draft.rich = RichText(paragraphs: [.init(runs: [Run(text: "x", style: .init(isBold: true))])])
        draft.files = [DraftFile(name: "a.jpg", type: "image/jpeg", data: Data([1]))]
        let text = draft.encoded, html = "<div><b>x</b></div><div><br></div><div>On Monday, Sam wrote:</div><div>&gt; hi</div>"
        #expect(text.contains("multipart/mixed") && text.contains("multipart/alternative") && text.contains("text/plain"))
        #expect(text.replacing("=\r\n", with: "").contains(html))
        #expect(text.contains("--nightjar-text-\(draft.id.uuidString)--\r\n--nightjar-\(draft.id.uuidString)\r\n"))
    }
}

@MainActor
struct BodyEditorTests {
    /// Asks the editor what Apple's panel would ask it.
    private func editor(_ text: RichText, select range: NSRange) -> (BodyEditor, UITextView, () -> RichText) {
        let editor = BodyEditor(), view = UITextView()
        view.attributedText = text.attributed(scale: 1)
        view.selectedRange = range
        editor.attach(view)
        return (editor, view, { RichText(view.attributedText, scale: BodyEditor.scale) })
    }

    @Test func onlyTheHighlightedWordsChange() {
        let (editor, view, now) = editor(RichText("One two three"), select: NSRange(location: 4, length: 3))
        editor.textFormattingViewController(UITextFormattingViewController(), didChangeValue: .bold(true))
        #expect(now().paragraphs[0].runs.map(\.text) == ["One ", "two", " three"])
        #expect(now().paragraphs[0].runs.map(\.style.isBold) == [false, true, false])
        // Still highlighted, so more can be done to the same words.
        #expect(view.selectedRange == NSRange(location: 4, length: 3))
        editor.textFormattingViewController(UITextFormattingViewController(), didChangeValue: .italic(true))
        #expect(now().paragraphs[0].runs[1].style.isBold && now().paragraphs[0].runs[1].style.isItalic)
        editor.textFormattingViewController(UITextFormattingViewController(), didChangeValue: .bold(false))
        #expect(!now().paragraphs[0].runs[1].style.isBold && now().paragraphs[0].runs[1].style.isItalic)
    }

    /// With the cursor in the text and nothing highlighted, each choice adds to the last.
    @Test func choicesAddUpBeforeTyping() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first), window = UIWindow(windowScene: scene)
        let editor = BodyEditor(), view = UITextView(frame: CGRect(x: 0, y: 0, width: 200, height: 100)), root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        root.view.addSubview(view)
        view.delegate = editor
        view.typingAttributes = BodyEditor.plain
        editor.attach(view)
        try #require(view.becomeFirstResponder())
        editor.showFormat()
        let panel = try #require(root.presentedViewController as? UITextFormattingViewController)
        editor.textFormattingViewController(panel, didChangeValue: .bold(true))
        editor.textFormattingViewController(panel, didChangeValue: .italic(true))
        view.insertText("x")
        let style = try #require(RichText(view.attributedText, scale: BodyEditor.scale).paragraphs[0].runs.first?.style)
        #expect(style.isBold && style.isItalic)
        root.dismiss(animated: false)
        window.isHidden = true
    }

    @Test func pastingShowsWhatWillBeSent() {
        let pasted = NSMutableAttributedString(string: "See ")
        pasted.append(NSAttributedString(string: "this", attributes: [.link: URL(string: "https://example.com/a")!]))
        pasted.append(NSAttributedString(attachment: NSTextAttachment(image: UIImage())))
        pasted.append(NSAttributedString(string: " example.com", attributes: [.link: URL(string: "https://example.com/")!]))
        pasted.append(NSAttributedString(string: " a@example.com", attributes: [.link: "mailto:a@example.com"]))
        let result = BodyEditor.sendable(pasted)
        #expect(result.string == "See this (https://example.com/a) example.com a@example.com")
        result.enumerateAttribute(.link, in: NSRange(location: 0, length: result.length)) { link, _, _ in #expect(link == nil) }
    }

    @Test func everyPromptCanBeEscaped() {
        #expect(Prompt(title: "", choices: [.init(title: "OK")]).escape?.title == "OK")
        #expect(Prompt(title: "", choices: [.init(title: "Delete", role: .destructive), .init(title: "Keep", role: .cancel)]).escape?.title == "Keep")
        #expect(Prompt(title: "", choices: [.init(title: "A"), .init(title: "B")]).escape == nil)
    }

    @Test func headingsAndListsTakeWholeLines() {
        let (editor, _, now) = editor(RichText("One\nTwo\nThree"), select: NSRange(location: 5, length: 1))
        editor.textFormattingViewController(UITextFormattingViewController(), didChangeValue: .formattingStyle("title"))
        editor.textFormattingViewController(UITextFormattingViewController(), didChangeValue: .textList(.decimal))
        editor.textFormattingViewController(UITextFormattingViewController(), didChangeValue: .increaseIndentation)
        #expect(now().paragraphs.map(\.list) == [nil, .decimal, nil] && now().paragraphs.map(\.indent) == [0, 1, 0])
        #expect(now().paragraphs.map { $0.runs[0].style.isBold } == [false, true, false])
        editor.textFormattingViewController(UITextFormattingViewController(), didChangeValue: .textList(nil))
        #expect(now().paragraphs[1].list == nil && now().paragraphs[1].indent == 1)
    }
}

struct DateTests {
    @Test func openEmailsShowAShortDate() throws {
        let calendar = Calendar.current, now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 22)))
        func shown(_ days: Int) throws -> String { try #require(calendar.date(byAdding: .day, value: -days, to: now)).inFull(now: now) }
        #expect(try shown(0).hasPrefix("Today, "))
        #expect(try shown(1).hasPrefix(now.addingTimeInterval(-86_400).formatted(.dateTime.weekday(.abbreviated)) + ", "))
        #expect(try !shown(30).contains("2026") && shown(30).contains(", "))
        #expect(try shown(400).contains("2025") && shown(400).hasSuffix(now.formatted(date: .omitted, time: .shortened)))
    }
}

struct MailboxTests {
    private func thread(_ labels: Set<String>...) -> MailThread {
        MailThread(id: "a", sender: "", subject: "", snippet: "", date: .now, messages: labels.enumerated().map { MessageRef(id: "\($0)", labels: $1) })
    }

    @Test func unreadFilterForPrimary() {
        #expect(GmailService.filter(.primary, unread: true).compactMap(\.value) == ["INBOX", "UNREAD", "category:primary"])
    }

    @Test func membership() {
        #expect(!Mailbox.primary.contains(thread(["CATEGORY_PERSONAL"])) && Mailbox.allMail.contains(thread(["CATEGORY_PERSONAL"])))
        #expect(!Mailbox.starred.contains(thread(["STARRED", "TRASH"])))
        #expect(!Mailbox.primary.contains(thread(["INBOX", "CATEGORY_SOCIAL"], ["CATEGORY_PERSONAL"])))
        // As Gmail does: email it hasn't sorted, and email whose tab is turned off.
        #expect(Mailbox.primary.contains(thread(["INBOX"])) && !Mailbox.primary.contains(thread(["INBOX", "CATEGORY_UPDATES"])))
        #expect(Mailbox.primary.contains(thread(["INBOX", "CATEGORY_UPDATES"]), folded: ["CATEGORY_UPDATES"]) && !Mailbox.primary.contains(thread(["INBOX", "CATEGORY_SOCIAL"]), folded: ["CATEGORY_UPDATES"]))
        #expect(Mailbox.updates.contains(thread(["INBOX", "CATEGORY_UPDATES"]), folded: ["CATEGORY_UPDATES"]))
        #expect(Mailbox.inbox.covers(.primary) && Mailbox.inbox.covers(.social) && Mailbox.primary.covers(.primary) && !Mailbox.primary.covers(.social) && !Mailbox.social.covers(.primary))
    }

    @Test func editsCoverOnlyWhatReallyChanges() {
        let edits = LabelEdit.edits(for: thread(["INBOX", "UNREAD"], ["INBOX"]).messages, LabelChange(remove: ["UNREAD"]))
        #expect(edits == [LabelEdit(messageIDs: ["0"], change: LabelChange(remove: ["UNREAD"]))])
        #expect(edits[0].inverse.change == LabelChange(add: ["UNREAD"]))
    }
}

struct HTMLBodyTests {
    @Test func nothingLoadsUntilAsked() {
        let html = "<link rel=\"dns-prefetch\" href=\"//track.example.com\"><META http-equiv=refresh content=0><base href=x><p>Hi</p>"
        let page = HTMLBody(html).page(loadsImages: false)
        #expect(!page.contains("track.example.com") && !page.contains("refresh") && !page.contains("<base") && page.contains("<p>Hi</p>"))
        #expect(page.contains("img-src data:;"))
        #expect(HTMLBody("").page(loadsImages: true).contains("img-src data: https:;"))
    }

    /// Anything that could contact a server, however it is hidden.
    @Test(arguments: ["<li<link>nk rel=\"preconnect\" href=\"https://x.example\">", "<<link>link rel=preconnect href=//x.example>", "<link title=\"<\" rel=preconnect href=//x.example>", "<p title=\"<link rel=preconnect href=//x.example>\">",
                      "< <LINK\nrel=preconnect href=//x.example>", "<li<li<link>nk>nk rel=preconnect href=//x.example>", "x<link rel=preconnect href=//x.example ", "<me<base>ta http-equiv=refresh content=0>", "<link/rel=preconnect/href=//x.example>",
                      "<iframe src=//x.example></iframe>", "</link><object data=//x.example>", "<\u{e9}<link rel=preconnect>"])
    func nothingUnsafeSurvivesCleaning(html: String) {
        let page = HTMLBody(html + "<p>Hi</p>").cleaned.lowercased()
        #expect(page.firstMatch(of: /<\/?(?:link|meta|base|iframe|object|embed)\b/) == nil)
        // Cleaning it again changes nothing.
        #expect(HTMLBody(page).cleaned == page)
    }

    @Test func ordinaryEmailsAreLeftAsTheyAre() {
        for html in ["<p>1 < 2 and <3</p>", "<table><tr><td>a</td></tr></table>", "<baseline>x</baseline><metadata>", "a <", "", "<img alt=\"a > b\" src=\"cid:x\">", "Links and linked", "<p>\u{1F469}\u{200D}\u{1F680}<b>\u{05E9}</b></p>"] {
            #expect(HTMLBody(html).cleaned == html)
        }
        #expect(HTMLBody("a<link rel=x>b<p>c</p>").cleaned == "a b<p>c</p>")
    }

    @Test func brokenEmailsAreCleanedQuickly() {
        let clock = ContinuousClock()
        for piece in ["<", "<link ", "<img ", "<img srcset=", "<p color", "background= ", "url( ", "<a '\"", "<li<link>nk ", "src="] {
            let time = clock.measure { _ = HTMLBody(String(repeating: piece, count: 20_000)) }
            #expect(time < .seconds(5), "\(piece)")
        }
        // One long run of spaces where an address should be.
        let spaces = String(repeating: " ", count: 60_000)
        for start in ["url(", "background", "background=", "<img src", "<img src=", "<img srcset="] {
            let time = clock.measure { _ = HTMLBody(start + spaces + "x") }
            #expect(time < .seconds(5), "\(start)")
        }
    }

    @Test func noticesRemoteImages() {
        #expect(HTMLBody("<img srcset=\"data:x 1x, https://x.example.com/b.png 2x\">").hasRemoteImages && HTMLBody("<img srcset=\"https://x.example.com/a.png 2x\">").hasRemoteImages && HTMLBody("<img width=1 src='https://x.example.com/a.png'>").hasRemoteImages && HTMLBody("<td style=\"background-image:url(https://x.example.com/a)\">").hasRemoteImages)
        #expect(HTMLBody("<img alt=\"<\" src=//x.example.com/a.png>").hasRemoteImages && HTMLBody("<img src=https://x.example.com/a.png").hasRemoteImages && HTMLBody("<style>p{background:url(//x.example.com/a)}</style>").hasRemoteImages)
        #expect(!HTMLBody("<a href='https://example.com'>Link</a><img src='cid:1'>").hasRemoteImages)
        // A ">" in a description isn't the end of the picture.
        #expect(HTMLBody("<img alt=\"Price > $10\" src=\"https://x.example.com/a.png\">").hasRemoteImages && HTMLBody("<source title='a > b' srcset='https://x.example.com/a.png 2x'>").hasRemoteImages)
        #expect(!HTMLBody("<img alt=\"Price > $10\" src=\"cid:1\">").hasRemoteImages)
    }

    @Test func onlyUncolouredEmailsFollowDarkMode() {
        #expect(HTMLBody("<div>Background: we met, color: blue</div>").followsDarkMode)
        #expect(!HTMLBody("<td BGCOLOR = '#fff'>").followsDarkMode && !HTMLBody("<p style='color:#000'>").followsDarkMode)
    }
}
