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
        window.rootViewController = UIHostingController(rootView: NavigationStack { ThreadListView(store: store, session: session, isWide: isWide) {} }.frame(width: width))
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

    /// Everything VoiceOver would find, by name and place.
    private func spoken(_ object: NSObject, _ window: UIWindow) -> [(name: String, frame: CGRect)] {
        let own = object.isAccessibilityElement ? [(object.accessibilityLabel ?? "", window.convert(object.accessibilityFrame, from: nil))] : []
        let children = (object.accessibilityElements as? [NSObject]) ?? (object as? UIView)?.subviews ?? []
        return own + children.flatMap { spoken($0, window) }
    }

    /// iOS swaps anything that doesn't fit in its bar for a "…" button. While the menu slides the list is too narrow for a
    /// moment, so on a wide screen the menu button and title must not be in one, and must be there at any width.
    @Test(arguments: [231, 300, 475] as [CGFloat]) func menuButtonAndTitleAreAlwaysThere(width: CGFloat) async throws {
        try await withList(isWide: true, width: width) { window in
            #expect(bars(window).isEmpty)
            let found = spoken(window, window), names = found.map(\.name)
            #expect(names.contains("Show menu") && names.contains("Primary"), "\(names)")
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
