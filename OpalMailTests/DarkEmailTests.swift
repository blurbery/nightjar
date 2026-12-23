import Foundation
import Testing
import WebKit
@testable import OpalMail

/// Draws real emails, because only the web view can say what colours they end up.
@MainActor
struct DarkEmailTests {
    private let style = "<style>p{margin:0}</style>"

    /// The words and background of each element asked for, once it has been redrawn. `ready` says whether it can be seen.
    private func drawn(_ html: String, _ ids: [String], loadsImages: Bool = false, isDarkened: Bool = true) async throws -> [String: String] {
        let view = WebEngine.take()
        view.show(HTMLBody(style + html), loadsImages: loadsImages, isDarkened: isDarkened)
        let read = "(() => { const s = getComputedStyle(document.documentElement), r = { ready: document.readyState + ' ' + s.visibility }; for (const i of \(ids)) { const e = document.getElementById(i); if (!e) return {}; const c = getComputedStyle(e); r[i] = c.color + ' on ' + c.backgroundColor; r[i + ' line'] = c.borderTopColor; } return r; })()"
        for _ in 0..<200 {
            if let found = try? await view.evaluateJavaScript(read) as? [String: String], found["ready"] == "complete visible" { return found }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Never drawn")
        return [:]
    }
    private func numbers(_ text: Substring) -> [Double] { text.matches(of: /[\d.]+/).compactMap { Double($0.0) } }
    private func light(_ color: Substring) -> Double {
        let c = numbers(color).prefix(3).map { $0 / 255 }.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return c.count == 3 ? 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] : -1
    }
    private func parts(_ drawn: String?) throws -> (words: Substring, back: Substring) {
        let found = try #require(drawn?.firstRange(of: " on ")), text = try #require(drawn)
        return (text[..<found.lowerBound], text[found.upperBound...])
    }
    private func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

    @Test func aWhiteEmailTurnsDarkAndStaysReadable() async throws {
        let page = try await drawn("<div id='card' style='background:#ffffff;color:#222'><p id='grey' style='color:#666'>Quiet</p><a id='link' style='color:#1a0dab'>Link</a></div><div id='pale' style='background:#fdf3d8;color:#000;border-top:1px solid #ddd'>Note</div>", ["card", "grey", "link", "pale"])
        for id in ["card", "pale"] {
            let (words, back) = try parts(page[id])
            #expect(light(back) < 0.05 && contrast(light(words), light(back)) > 7, "\(id): \(page[id] ?? "")")
        }
        // On the card's black.
        for id in ["grey", "link"] { #expect(contrast(light(try parts(page[id]).words), 0.005) >= 4.5, "\(id): \(page[id] ?? "")") }
        // The link is still blue, and quiet words are still quieter.
        let link = numbers(try parts(page["link"]).words)
        #expect(link[2] > link[0] + 40)
        #expect(light(try parts(page["grey"]).words) < light(try parts(page["card"]).words))
        #expect(light(page["pale line"]![...]) < 0.2)
    }

    @Test func buttonsBannersAndPicturesStayAsDesigned() async throws {
        let html = "<a id='button' style='background:#1a73e8;color:#fff'>Buy</a><div id='banner' style='background:#23344d;color:#fff'>Sale</div><div id='photo' style='background:#fff url(data:image/gif;base64,R0lGODlhAQABAAAAACw=);color:#111'><p id='over' style='color:#111'>On a photo</p><div id='box' style='background:#fff;color:#111'>Box</div></div><div id='fade' style='background:linear-gradient(#fff,#eee);color:#222'>x</div>"
        let before = try await drawn(html, ["button", "banner", "photo", "over", "fade"], isDarkened: false), after = try await drawn(html, ["button", "banner", "photo", "over", "fade", "box"])
        #expect(after["button"] == before["button"] && after["banner"] == before["banner"] && after["photo"] == before["photo"])
        #expect(after["over"] == before["over"])
        #expect(try parts(after["fade"]).words == parts(before["fade"]).words && light(try parts(after["fade"]).back) > 0.9)
        // A plain box on a photo is a page of its own.
        #expect(light(try parts(after["box"]).back) < 0.05)
    }

    /// Without its pictures there is nothing behind the words, so they can't be left dark.
    @Test func aPictureThatIsNotLoadedCountsForNothing() async throws {
        let html = "<div id='a' style='background:#fff url(https://x.example.com/a.png);color:#111'>x</div>"
        #expect(light(try parts(try await drawn(html, ["a"])["a"]).back) < 0.05)
    }

    @Test func wordsHiddenOnPurposeStayHidden() async throws {
        let (words, back) = try parts(try await drawn("<div id='a' style='background:#fff;color:#fefefe'>Preview line</div>", ["a"])["a"])
        #expect(contrast(light(words), light(back)) < 1.1)
    }

    @Test func aHugeEmailIsShownAsItIs() async throws {
        let html = "<div id='a' style='background:#fff;color:#111'>x</div>" + String(repeating: "<i></i>", count: 12_500)
        #expect(try await drawn(html, ["a"])["a"] == "rgb(17, 17, 17) on rgb(255, 255, 255)")
    }

    @Test func onlyWhiteEmailsAreRedrawn() {
        #expect(!HTMLBody("<h1>Hi</h1>").page(loadsImages: false, isDarkened: true).contains("visibility:hidden"))
        #expect(HTMLBody("<p style='color:red'>Hi</p>").page(loadsImages: false, isDarkened: true).contains("visibility:hidden"))
        #expect(!HTMLBody("<p style='color:red'>Hi</p>").page(loadsImages: false).contains("visibility:hidden"))
    }
}
