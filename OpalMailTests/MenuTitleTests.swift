import SwiftUI
import Testing
@testable import OpalMail

@MainActor
struct MenuTitleTests {
    /// Shows the list at this width and hands over its window once it has emails.
    private func withList(isWide: Bool, width: CGFloat, _ check: (UIWindow) throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first), before = scene.keyWindow
        let window = UIWindow(windowScene: scene), session = Session(config: nil)
        session.openSample()
        let store = try #require(session.store)
        window.rootViewController = UIHostingController(rootView: NavigationStack { ThreadListView(store: store, session: session, isWide: isWide) {} }.frame(width: width).frame(maxWidth: .infinity, alignment: .leading))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            before?.makeKey()
        }
        for _ in 0..<100 where !views(window).contains(where: { $0 is UICollectionView }) { try await Task.sleep(for: .milliseconds(20)) }
        try #require(views(window).contains { $0 is UICollectionView }, "The list never appeared")
        try check(window)
    }
    private func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }
    private func bars(_ window: UIWindow) -> [UIView] { views(window).filter { $0 is UINavigationBar && !$0.isHidden && $0.alpha > 0 } }

    /// Whether anything is drawn here, told by its brightness not being the same all over. VoiceOver's names for things would
    /// say more, but iOS only makes those while something like VoiceOver is on.
    private func isDrawn(_ rect: CGRect, _ window: UIWindow) throws -> Bool {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            window.drawHierarchy(in: CGRect(origin: CGPoint(x: -rect.minX, y: -rect.minY), size: window.bounds.size), afterScreenUpdates: true)
        }
        let width = Int(rect.width), height = Int(rect.height)
        var pixels = [UInt8](repeating: 0, count: width * height)
        let context = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.draw(try #require(image.cgImage), in: CGRect(x: 0, y: 0, width: width, height: height))
        return Int(pixels.max()!) - Int(pixels.min()!) > 100
    }

    /// iOS swaps anything that doesn't fit in its bar for a "…" button. While the menu slides the list is too narrow for a
    /// moment, so on a wide screen the menu button and title must not be in one, and must be there at any width.
    @Test(arguments: [231, 300, 475] as [CGFloat]) func menuButtonAndTitleAreAlwaysThere(width: CGFloat) async throws {
        try await withList(isWide: true, width: width) { window in
            #expect(bars(window).isEmpty)
            // Inside the button's circle, where the title starts, and the gap under both.
            let button = try isDrawn(CGRect(x: 24, y: 35, width: 26, height: 26), window), title = try isDrawn(CGRect(x: 68, y: 35, width: 60, height: 26), window)
            let gap = try isDrawn(CGRect(x: 68, y: 71, width: 60, height: 18), window)
            #expect(button && title && !gap, "button \(button), title \(title), gap \(gap)")
        }
    }

    @Test func aNarrowScreenKeepsItsBar() async throws {
        try await withList(isWide: false, width: 390) { #expect(!bars($0).isEmpty) }
    }

    @Test func whereTheMenuButtonGoes() {
        // An open Duo on its side and upright, an iPad, and a large iPhone on its side.
        #expect(WideLayout.menuButtonTop(inset: 0, isPad: false, isShort: false) == 27)
        #expect(WideLayout.menuButtonTop(inset: 84, isPad: false, isShort: false) == 27)
        #expect(WideLayout.menuButtonTop(inset: 24, isPad: true, isShort: false) == 28)
        #expect(WideLayout.menuButtonTop(inset: 0, isPad: false, isShort: true) == 4)
    }
}
