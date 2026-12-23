import SwiftUI
import Testing
@testable import OpalMail

@MainActor
struct HTMLMessageTests {
    @Observable final class Page { var width: CGFloat = 360; @ObservationIgnored var heights: [CGFloat] = [] }
    private struct Host: View {
        let page: Page, html: HTMLBody, reading: Reading
        var body: some View {
            HTMLMessage(messageID: "m", html: html, loadsImages: false, reading: reading)
                .frame(width: page.width)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { page.heights.append($0) }
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    /// Shrinking for a moment, while it is measured again, would lose your place in a long email.
    @Test func anEmailStaysTallWhileItsWidthChanges() async throws {
        let page = Page(), html = HTMLBody((0..<60).map { "<p>Line \($0)</p>" }.joined())
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene), window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Host(page: page, html: html, reading: Reading(threadID: "t")))
        window.isHidden = false
        defer { window.isHidden = true }
        func wait(_ done: () -> Bool) async throws { for _ in 0..<250 where !done() { try await Task.sleep(for: .milliseconds(20)) } }
        try await wait { (page.heights.last ?? 0) > 1000 }
        #expect(try #require(page.heights.last) > 1000)
        page.heights = []
        page.width = 300
        try await Task.sleep(for: .seconds(1))
        #expect(page.heights.allSatisfy { $0 > 1000 }, "\(page.heights)")
    }
}
