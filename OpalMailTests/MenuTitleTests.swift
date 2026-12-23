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

    @Test func theEmailGetsMoreRoomWithoutTheMenu() {
        // An open Duo: beside the menu the list ends at the fold, and without it a little sooner.
        #expect(WideLayout.listWidth(in: 900, menu: 200, fold: 450) == 250)
        #expect(WideLayout.listWidth(in: 900, menu: 0, fold: 450) == 396)
        // No fold to end at: an iPad, with and without the menu, and a Duo held upright.
        #expect(WideLayout.listWidth(in: 1376, menu: 244, fold: nil) == 340)
        #expect(WideLayout.listWidth(in: 1376, menu: 0, fold: nil) == 340)
        #expect(WideLayout.listWidth(in: 640, menu: 0, fold: nil) == 640 * 0.42)
        // An 11-inch iPad held upright, once its dock has had its share: too narrow for the menu as well.
        #expect(!WideLayout.hasRoomForMenu(in: 834 - SideDock.width) && WideLayout.hasRoomForMenu(in: 1024 - SideDock.width))
        // A fold too near an edge to be of use.
        #expect(WideLayout.listWidth(in: 900, menu: 244, fold: 450) == (900 - 244) * 0.42)
    }

    @Test func whereTheListAndTheEmailRest() {
        // An open Duo with the menu, without it, and with the email filling the screen.
        #expect(WideLayout.places(in: 900, menu: 200, fold: 450, isExpanded: false, line: 1) == Places(menuX: 0, listX: 200, listWidth: 250, emailX: 451))
        #expect(WideLayout.places(in: 900, menu: 0, fold: 450, isExpanded: false, line: 1) == Places(menuX: 0, listX: 0, listWidth: 396, emailX: 397))
        #expect(WideLayout.places(in: 900, menu: 200, fold: 450, isExpanded: true, line: 1) == Places(menuX: 0, listX: -250, listWidth: 250, emailX: 1))
        #expect(Places(listX: 200, listWidth: 250).listEnd == 450)
    }

    @Test func aMoveIsLaidOutOnce() {
        let open = Places(listX: 200, listWidth: 250, emailX: 451), closed = Places(listX: 0, listWidth: 396, emailX: 397), full = Places(listX: -250, listWidth: 250, emailX: 1)
        // At rest everything is laid out where it is.
        #expect(Laid(open) == Laid(open).moving(to: open))
        // Closing the menu: the list is as wide as it gets, the page reaches as far left as it gets, and the words are where
        // they will stop.
        let closing = Laid(open).moving(to: closed)
        #expect(closing.listWidth == 396 && closing.pageX == 397 && closing.emailX == 397 && closing.listX == 0)
        // Opening it: neither changes size until it stops.
        let opening = Laid(closed).moving(to: open)
        #expect(opening.listWidth == 396 && opening.pageX == 397 && opening.emailX == 451 && opening.listX == 200)
        // Turned back midway, and then to fill the screen: still the widest list and the furthest page.
        let back = opening.moving(to: closed).moving(to: full)
        #expect(back.listWidth == 396 && back.pageX == 1 && back.emailX == 1 && back.listX == -250)
    }

    @Test func aMoveGlidesToAStop() {
        // From rest it sets off gently, never passes where it is going, and is there within about half a second.
        var place: CGFloat = 0, speed: CGFloat = 0, fastest: CGFloat = 0
        let first = Mover.glide(from: 0, speed: 0, to: 100, after: 1 / 60)
        #expect(first.place > 0 && first.place < 5)
        for _ in 0..<36 {
            (place, speed) = Mover.glide(from: place, speed: speed, to: 100, after: 1 / 60)
            #expect(place <= 100 && speed >= 0)
            fastest = max(fastest, speed)
        }
        #expect(place > 99 && speed < 20 && fastest > 300)
        // A late frame goes as far as the frames it stands in for.
        let two = Mover.glide(from: first.place, speed: first.speed, to: 100, after: 1 / 60), late = Mover.glide(from: 0, speed: 0, to: 100, after: 2 / 60)
        #expect(abs(two.place - late.place) < 0.001 && abs(two.speed - late.speed) < 0.001)
        // Sent back midway, it carries on for a moment before it turns, so there is no jolt.
        let turned = Mover.glide(from: 50, speed: 400, to: 0, after: 1 / 60)
        #expect(turned.place > 50 && turned.speed < 400)
    }

    @Test func movingPartsSitOnWholePixels() {
        let snapped = Places(menuX: -100.4, listX: 10.17, listWidth: 231.5, emailX: 0.2).snapped(to: 1 / 3)
        for place in snapped.all { #expect(abs(place * 3 - (place * 3).rounded()) < 0.0001) }
        #expect(abs(snapped.listX - 10.17) < 1 / 6 + 0.0001)
    }
}
