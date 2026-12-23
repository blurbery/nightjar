import Foundation
import Testing
import UIKit
import WebKit
@testable import OpalMail

@MainActor
struct EmailWidthTests {
    private let words = "<table width='900'><tr><td id='words'>Words</td></tr></table>"

    /// How far the page reaches past the view's own edge, once that has settled or the time is up. A new web view can take
    /// seconds to start on a busy machine.
    private func overhang(_ view: MeasuringWebView, for time: Duration = .seconds(12), while going: (String) -> Bool = { _ in true }) async throws -> (points: Double, state: String) {
        var found = (points: Double.infinity, state: "")
        let end = ContinuousClock.now + time
        while ContinuousClock.now < end {
            let read = "(() => { const e = document.getElementById('words'); return e ? [document.documentElement.getBoundingClientRect().left + Math.max(document.documentElement.scrollWidth, e.closest('table').getBoundingClientRect().right), document.readyState] : null; })()"
            if let now = try? await view.evaluateJavaScript(read) as? [Any], let right = now[0] as? Double, let state = now[1] as? String {
                found = (right - view.bounds.width, state)
                if found.points <= 1, going(state) { return found }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        return found
    }

    /// Pictures can be slow, or never come. The words mustn't hang off the edge until they do.
    @Test func aWideEmailFitsBeforeItsPicturesArrive() async throws {
        let view = WebEngine.take()
        defer { view.stopLoading() }
        // An address kept for examples, where nothing ever answers.
        view.show(HTMLBody(words + "<img src='https://192.0.2.1/slow.png' width='50' height='50'>"), loadsImages: true, isDarkened: false)
        let found = try await overhang(view)
        #expect(found.state != "complete", "The picture has to be still on its way, or this proves nothing")
        #expect(found.points <= 1)
    }

    /// As when an email opens: the web view was made ready at one width, and is shown at another. Before it is on screen iOS
    /// can say that the page is as wide as the email, and so that everything fits.
    @Test(arguments: [false, true]) func aWideEmailFitsWhenItOpens(loadsImages: Bool) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for width in [333, 349, 320] as [CGFloat] {
            let window = UIWindow(windowScene: scene), root = UIViewController(), view = WebEngine.take()
            window.rootViewController = root
            window.isHidden = false
            defer { window.isHidden = true }
            view.show(HTMLBody(words + "<img src='data:image/gif;base64,R0lGODlhAQABAAAAACw=' width='560'>"), loadsImages: loadsImages, isDarkened: false)
            root.view.addSubview(view)
            view.frame = CGRect(x: 0, y: 0, width: width, height: 120)
            let found = try await overhang(view) { $0 == "complete" }
            // It has to stay that way too.
            try await Task.sleep(for: .milliseconds(150))
            let later = try await overhang(view, for: .milliseconds(50))
            #expect(found.points <= 1 && later.points <= 1, "At \(width): \(found), \(later)")
        }
    }
}
