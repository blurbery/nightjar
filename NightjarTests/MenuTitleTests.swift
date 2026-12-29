import SwiftUI
import Testing
@testable import Nightjar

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

    @Test func choosingUpdatesScrollsItClearOfTheFade() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let session = Session(config: nil)
        session.openSample()
        let store = try #require(session.store)
        await store.start()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ThreadListView(store: store, session: session, isWide: false) {}
            .dynamicTypeSize(.large).frame(width: 344, height: 500))
        window.isHidden = false
        defer { window.isHidden = true; store.stop() }
        func pills() -> UIScrollView? {
            views(window).compactMap { $0 as? UIScrollView }.first { $0.bounds.height < 80 && $0.contentSize.width > 450 }
        }
        await eventually { pills() != nil }
        store.show(.updates)
        await eventually { (pills()?.contentOffset.x ?? 0) > 0 }
        // The first four pills span roughly 370 pt. Merely revealing the last few
        // points leaves Updates under the trailing gradient of this 312 pt viewport.
        let bar = try #require(pills())
        #expect(bar.contentOffset.x + bar.bounds.width > 405)
    }

    /// Adding a duplicate read button under Select all moved the first email down
    /// when the selection went from zero to one in the narrow column.
    @Test func selectingUnreadMailKeepsTheRowsInPlace() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let session = Session(config: nil)
        session.openSample()
        let store = try #require(session.store)
        await store.start()
        defer { store.stop() }
        store.beginSelecting()
        func firstRowTop() async throws -> CGFloat {
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: ThreadListView(store: store, session: session,
                isWide: true, isNarrow: true) {}.dynamicTypeSize(.large).frame(width: 231, height: 600))
            window.isHidden = false
            defer { window.isHidden = true }
            func top() -> CGFloat? {
                views(window).compactMap { $0 as? UICollectionView }.flatMap(\.visibleCells)
                    .map { $0.convert($0.bounds, to: window).minY }.min()
            }
            await eventually { top() != nil }
            return try #require(top())
        }
        let empty = try await firstRowTop()
        store.toggleSelectAll()
        try #require(store.markReadTitle == "Mark all as read")
        let selected = try await firstRowTop()
        #expect(abs(selected - empty) <= 1)
    }

    @Test(arguments: [false, true]) func phoneMenuMovesTheListWithoutRewrappingIt(isWide: Bool) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let session = Session(config: nil)
        session.openSample()
        let store = try #require(session.store)
        await store.start()
        defer { store.stop() }

        func firstRow(open: Bool) async throws -> CGRect {
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView:
                PhoneMailbox(store: store, session: session, isWide: isWide, showsMenu: open)
                    .dynamicTypeSize(.large).frame(width: isWide ? 900 : nil)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading))
            window.isHidden = false
            defer { window.isHidden = true }
            func frame() -> CGRect? {
                // UICollectionView extends its background through the trailing safe
                // area. Measure the space available to the text in both positions.
                views(window).compactMap { $0 as? UICollectionView }.flatMap { list in
                    list.visibleCells.map { cell in
                        let padding = list.safeAreaInsets
                        let origin = cell.convert(CGPoint(x: padding.left, y: 0), to: window)
                        let width = cell.bounds.width - padding.left - padding.right
                        return CGRect(origin: origin, size: CGSize(width: width, height: cell.bounds.height))
                    }
                }.filter { $0.height > 44 }.min { $0.minY < $1.minY }
            }
            await eventually { frame() != nil }
            return try #require(frame())
        }
        let closed = try await firstRow(open: false), revealed = try await firstRow(open: true)
        #expect(abs(revealed.minX - closed.minX - 320) <= 1)
        #expect(abs(revealed.minY - closed.minY) <= 1)
        #expect(revealed.size == closed.size)
    }

    /// iOS used to lay the page out again as it slid away from the edge of the screen, and swapped the dock for bars at the top
    /// and bottom partway, which moved every email down and back. Hold the page at places along the slide. It must keep the
    /// layout it has at rest.
    @Test(arguments: [false, true], [20, 60, 160, 320] as [CGFloat]) func theMenuSlidesThePageWithoutLayingItOutAgain(isWide: Bool, shift: CGFloat) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let session = Session(config: nil)
        session.openSample()
        let store = try #require(session.store)
        await store.start()
        defer { store.stop() }
        if isWide {
            store.open(try #require(store.threads.first))
            await store.settle()
        }

        // The size of each page's bar, then how far down its emails start.
        func layout(shift: CGFloat) async throws -> [CGFloat] {
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView:
                PhoneMailbox(store: store, session: session, isWide: isWide, showsMenu: shift > 0, drag: shift > 0 ? 320 - shift : 0).dynamicTypeSize(.large))
            window.isHidden = false
            defer { window.isHidden = true }
            func pages(_ controller: UIViewController) -> [UINavigationController] {
                ((controller as? UINavigationController).map { [$0] } ?? []) + controller.children.flatMap(pages)
            }
            func measure() -> [CGFloat] {
                window.layoutIfNeeded()
                var sizes: [CGFloat] = []
                for page in window.rootViewController.map(pages) ?? [] {
                    sizes.append(page.navigationBar.bounds.width)
                    for case let scroll as UIScrollView in views(page.view) where scroll.bounds.height > 300 {
                        sizes.append(scroll.convert(scroll.bounds, to: window).minY + scroll.adjustedContentInset.top)
                    }
                }
                return sizes
            }
            await eventually { measure().count >= (isWide ? 4 : 2) }
            // Let the bars settle where they are going to be.
            try await Task.sleep(for: .milliseconds(300))
            return measure()
        }
        let resting = try await layout(shift: 0), moved = try await layout(shift: shift)
        try #require(resting.count >= (isWide ? 4 : 2) && resting.count == moved.count, "\(resting) became \(moved)")
        #expect(zip(resting, moved).allSatisfy { abs($0 - $1) <= 1 }, "\(resting) became \(moved)")
    }

    @Test func aSwipeThatDriftsStillClosesTheMenu() {
        let slanted = CGSize(width: -120, height: 150), further = CGSize(width: -160, height: 200)
        #expect(PhoneMailbox.closes(slanted, heading: further))
        // Scrolling the menu isn't a swipe, and neither is dragging the page back to where it was.
        #expect(!MenuSwipe.starts(slanted))
        #expect(!PhoneMailbox.closes(CGSize(width: -20, height: 0), heading: CGSize(width: -10, height: 0)))
        #expect(MenuSwipe.starts(CGSize(width: -60, height: 5)))
        #expect(PhoneMailbox.closes(CGSize(width: -60, height: 5), heading: CGSize(width: -60, height: 5)))
        // Nor does a swipe to the right choose a row, or close anything.
        let right = CGSize(width: 300, height: 5)
        #expect(MenuSwipe.starts(right) && !PhoneMailbox.closes(right, heading: right))
        // A short flick is heading far enough, and a slow drag of the same length isn't.
        #expect(MenuSwipe.end(of: CGSize(width: -30, height: 0), at: CGSize(width: -600, height: 0)) == CGSize(width: -180, height: 0))
        #expect(!PhoneMailbox.closes(CGSize(width: -30, height: 0), heading: MenuSwipe.end(of: CGSize(width: -30, height: 0), at: .zero)))
    }

    /// The swipe takes the touch from the row it started on, so it must take only what goes sideways and leave the menu to
    /// scroll. SwiftUI adds the gesture when something is touched, so a test can't check that the row itself isn't chosen.
    @Test func onlyASidewaysSwipeTakesTheTouchFromTheMenu() {
        final class Finger: UIPanGestureRecognizer {
            var speed = CGPoint.zero
            override func velocity(in view: UIView?) -> CGPoint { speed }
        }
        let finger = Finger(), decides = MenuSwipe.Coordinator()
        func takes(_ x: CGFloat, _ y: CGFloat) -> Bool {
            finger.speed = CGPoint(x: x, y: y)
            return decides.gestureRecognizerShouldBegin(finger)
        }
        #expect(takes(-400, 60) && takes(400, 60))
        #expect(!takes(-60, -400) && !takes(60, 400) && !takes(0, 0))
    }

    @Test func shortSwipesKeepADismissAreaAndFinishQuickly() {
        #expect(PhoneMailbox.revealWidth(in: 320) == 256)
        #expect(PhoneMailbox.revealWidth(in: 466) == PhoneMailbox.revealWidth(in: 951))
        let long = PhoneMailbox.settleTime(distance: 260, velocity: 0)
        let flick = PhoneMailbox.settleTime(distance: 260, velocity: 2000)
        let nearEdge = PhoneMailbox.settleTime(distance: 42, velocity: 0)
        #expect(nearEdge < flick && flick < long)
        #expect(nearEdge > 0 && long <= 0.32)
    }

    @Test func theFolderMenuStartsClosedOnAWideScreen() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let session = Session(config: nil)
        session.openSample()
        let store = try #require(session.store)
        await store.start()
        let window = UIWindow(windowScene: scene)
        let width: CGFloat = 900 + (UIDevice.current.userInterfaceIdiom == .pad ? SideDock.width : 0)
        window.rootViewController = UIHostingController(rootView: WideLayout(store: store, session: session)
            .dynamicTypeSize(.large).frame(width: width, height: 650))
        window.isHidden = false
        defer { window.isHidden = true; store.stop() }
        func widthOfList() -> CGFloat {
            views(window).compactMap { $0 as? UICollectionView }.flatMap(\.visibleCells).map(\.bounds.width).max() ?? 0
        }
        await eventually { widthOfList() > 0 }
        // A visible menu would squeeze the list into at most 276 points.
        #expect(widthOfList() >= 340)
    }

    /// The menu changes the width of the list from less than 300 pt to more. Every row
    /// must keep its height or the emails below it move when the layout changes.
    @Test(arguments: [1, 2]) func hidingTheMenuKeepsRowsLevel(previewLines: Int) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let session = Session(config: nil)
        // This preview fits on one line only when the menu is hidden.
        let thread = MailThread(id: "t", sender: "Maya Chen", subject: "Dinner", snippet: "Can you book a table for six on Friday?",
                                date: .now, messages: [MessageRef(id: "m", labels: [GmailLabel.inbox])])
        let store = MailStore(service: ControlledService([thread]))
        store.settings.previewLines = previewLines
        await store.start()
        defer { store.stop() }

        func rowSize(showsMenu: Bool) async throws -> CGSize {
            let window = UIWindow(windowScene: scene)
            let width: CGFloat = 900 + (UIDevice.current.userInterfaceIdiom == .pad ? SideDock.width : 0)
            window.rootViewController = UIHostingController(rootView: WideLayout(store: store, session: session, showsMenu: showsMenu)
                .dynamicTypeSize(.large).frame(width: width, height: 650))
            window.isHidden = false
            defer { window.isHidden = true }
            func row() -> UICollectionViewCell? {
                views(window).compactMap { $0 as? UICollectionView }.flatMap(\.visibleCells).first
            }
            await eventually { (row()?.bounds.height ?? 0) > 0 }
            return try #require(row()).bounds.size
        }

        let shown = try await rowSize(showsMenu: true), hidden = try await rowSize(showsMenu: false)
        #expect(shown.width < 300 && hidden.width > 300)
        #expect(abs(shown.height - hidden.height) <= 1, "Row changed from \(shown) to \(hidden)")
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
