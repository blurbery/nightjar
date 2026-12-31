import SwiftUI
import Testing
import UIKit
@testable import Nightjar

/// iOS turns one page's buttons into the next page's by itself, as long as they are still there when it starts.
@MainActor @Suite(.serialized) struct DockTests {
    private func shown(isWide: Bool, _ check: (MailStore, [UINavigationController]) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let session = Session(config: nil)
        session.openSample()
        let store = try #require(session.store)
        await store.start()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: PhoneMailbox(store: store, session: session, isWide: isWide)
            .frame(width: isWide ? 900 : nil).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading))
        window.isHidden = false
        defer { window.isHidden = true; store.stop() }
        func bars(_ page: UIViewController?) -> [UINavigationController] {
            guard let page else { return [] }
            return (page as? UINavigationController).map { [$0] } ?? page.children.flatMap(bars)
        }
        // The list and the email beside it each have one.
        await eventually { bars(window.rootViewController).count == (isWide ? 2 : 1) && self.button("Write an email", in: bars(window.rootViewController)) != nil }
        // The buttons beside the list follow the page from just after it appears.
        try await Task.sleep(for: .milliseconds(100))
        try await check(store, bars(window.rootViewController))
    }

    private func buttons(_ page: UIViewController?) -> [UIBarButtonItem] {
        guard let page else { return [] }
        let top = page.navigationItem
        return ((page.toolbarItems ?? []) + top.trailingItemGroups.flatMap(\.barButtonItems)).filter { !$0.isHidden }
    }

    private func button(_ title: String, in pages: [UINavigationController]) -> UIBarButtonItem? {
        pages.flatMap { buttons($0.topViewController) }.first { $0.title == title }
    }

    private func tap(_ button: UIBarButtonItem) throws {
        if let action = button.primaryAction { return action.performWithSender(button, target: nil) }
        #expect(UIApplication.shared.sendAction(try #require(button.action), to: button.target, from: button, for: nil))
    }

    /// Notes how the buttons are set while this runs.
    private func noting(_ check: () async throws -> Void) async throws {
        let set = try #require(class_getInstanceMethod(UIViewController.self, #selector(UIViewController.setToolbarItems(_:animated:))))
        let noted = try #require(class_getInstanceMethod(UIViewController.self, #selector(UIViewController.noteToolbarItems(_:animated:))))
        method_exchangeImplementations(set, noted)
        defer { method_exchangeImplementations(set, noted); UIViewController.changes = [] }
        try await check()
    }

    /// Whether every change `act` makes to which buttons there are is animated, and nothing cuts one short.
    private func isAnimated(in pages: [UINavigationController], _ act: () throws -> Void) async throws -> Bool {
        UIViewController.changes = []
        try act()
        try await Task.sleep(for: .seconds(0.8))
        let changes = UIViewController.changes.filter { change in pages.contains { $0.topViewController === change.page } }
        guard let first = changes.firstIndex(where: \.isNew) else { return false }
        return changes[first...].allSatisfy { change in change.isAnimated || !change.isNew && change.time - changes[first].time > 0.25 }
    }

    /// They went as soon as the email closed, so going back shrank an empty shape.
    @Test func anEmailKeepsItsButtonsWhileItSlidesAway() async throws {
        try await shown(isWide: false) { store, all in
            let pages = try #require(all.first)
            store.open(store.threads[0])
            await eventually { pages.viewControllers.count == 2 && self.buttons(pages.topViewController).count >= 5 }
            let page = try #require(pages.topViewController), before = self.buttons(page).count
            try #require(before >= 5)
            store.closeThread()
            await eventually { pages.viewControllers.count == 1 }
            #expect(self.buttons(page).count == before)
        }
    }

    /// Beside the list, every change was a different toolbar swapped in within a single frame.
    @Test func theButtonsBesideTheListAreAnimated() async throws {
        try await noting {
            try await shown(isWide: true) { store, pages in
                // A phone without a dock keeps these along the top, where iOS doesn't say.
                guard pages.contains(where: { $0.topViewController?.toolbarItems?.contains { $0.title == "Write an email" } == true }) else { return }
                let steps: [(String, () -> Void)] = [("open", { store.open(store.threads[3]) }), ("select", store.beginSelecting), ("stop", store.endSelecting)]
                for (name, act) in steps {
                    let isAnimated = try await self.isAnimated(in: pages, act)
                    #expect(isAnimated, "\(name)")
                }
                // iOS can't animate the top and the bottom emptying together, so a picture of them fades instead.
                let window = try #require(pages[0].view.window), before = window.windowScene?.keyWindow
                window.makeKey()
                defer { before?.makeKey() }
                func pictures() -> Int { window.subviews.count { $0.layer.cornerRadius > 0 } }
                #expect(pictures() == 0)
                store.closeThread()
                await eventually { pictures() == 2 }
                await eventually { pictures() == 0 }
                #expect(self.button("Archive", in: pages) == nil && self.button("Expand email", in: pages) == nil)
            }
        }
    }

    /// Archive ended selecting smoothly, but this and the other small changes swapped the dock at once.
    @Test func markingTheSelectionUnreadIsAnimated() async throws {
        try await noting {
            try await shown(isWide: false) { store, pages in
                let read = try #require(store.threads.first { !$0.isUnread })
                store.toggleSelection(read)
                await eventually { self.button("Mark as unread", in: pages)?.isEnabled == true }
                try await Task.sleep(for: .seconds(0.5))
                let unread = try #require(self.button("Mark as unread", in: pages))
                let isAnimated = try await self.isAnimated(in: pages) { try self.tap(unread) }
                #expect(isAnimated && !store.isSelecting)
            }
        }
    }

    /// Beside the list, an email's buttons are in the dock a moment longer than the email.
    @Test func theLastEmailsButtonsDoNothingBesideTheList() async throws {
        try await shown(isWide: true) { store, pages in
            let open = store.threads[3]
            store.open(open)
            await eventually { self.button("Expand email", in: pages) != nil && self.button("Reply", in: pages)?.isEnabled == true }
            let archive = try #require(self.button("Archive", in: pages)), expand = try #require(self.button("Expand email", in: pages))
            store.beginSelecting()
            try self.tap(archive)
            #expect(store.isSelecting)
            #expect(store.threads.contains { $0.id == open.id })
            store.endSelecting()
            await eventually { self.button("Expand email", in: pages) != nil }
            store.closeThread()
            try self.tap(expand)
            store.open(store.threads[4])
            await eventually { self.button("Expand email", in: pages) != nil || self.button("Show list", in: pages) != nil }
            try await Task.sleep(for: .seconds(0.5))
            #expect(self.button("Show list", in: pages) == nil)
            // It still works for an email that is open.
            try self.tap(try #require(self.button("Expand email", in: pages)))
            await eventually { self.button("Show list", in: pages) != nil }
        }
    }

    /// The dock was empty until the first tick, so Search and Write an email had nothing to turn into.
    @Test func selectingShowsItsButtonsBeforeAnythingIsTicked() async throws {
        try await shown(isWide: false) { store, all in
            let pages = try #require(all.first)
            store.beginSelecting()
            await eventually { self.buttons(pages.topViewController).contains { $0.title == "Archive" } }
            let actions = (pages.topViewController?.toolbarItems ?? []).filter { $0.title?.isEmpty == false }
            #expect(actions.count == 4)
            #expect(!actions.contains { $0.isEnabled })
            store.toggleSelection(store.threads[0])
            await eventually { self.buttons(pages.topViewController).contains { $0.title == "Archive" && $0.isEnabled } }
        }
    }

    /// A second tap on Delete as the email goes would otherwise change it again, or the wrong one.
    @Test func buttonsOnlyWorkForWhatIsOpen() async throws {
        let session = Session(config: nil)
        session.openSample()
        let store = try #require(session.store)
        await store.start()
        defer { store.stop() }
        let thread = store.threads[0]
        store.open(thread)
        await eventually { store.replyTarget != nil }
        let reading = try #require(store.reading), items = ActionItems.forOpenEmail(in: store, placement: .bottomBar)
        var done = 0
        items.act { done += 1 }
        #expect(done == 1)
        store.beginSelecting()
        items.act { done += 1 }
        store.endSelecting()
        store.open(store.threads[1])
        items.act { done += 1 }
        // The same conversation from another view, where its buttons can be for other emails in it.
        store.open(thread, in: .allMail)
        items.act { done += 1 }
        store.closeThread()
        items.act { done += 1 }
        #expect(done == 1)

        let leaving = ActionItems.forOpenEmail(in: store, leaving: LeavingEmail(thread: thread, reading: reading, box: .bin), placement: .bottomBar)
        #expect(leaving.targets.first?.id == thread.id)
        #expect(leaving.box == .bin && leaving.reply != nil)
        leaving.act { done += 1 }
        #expect(done == 1)
    }

    /// Search and Write an email are 22 pt apart and each have a circle. The actions are 14 pt apart and share one shape.
    @Test func picturesFollowTheShapesInTheDock() {
        let circles = [CGRect(x: 399, y: 611, width: 38, height: 38), CGRect(x: 399, y: 551, width: 38, height: 38)]
        #expect(DockFade.shapes(of: circles).map(\.height) == [54, 54])
        let group = (0..<4).map { CGRect(x: 399, y: 455 + 52 * CGFloat($0), width: 38, height: 38) }
        #expect(DockFade.shapes(of: group) == [CGRect(x: 391, y: 447, width: 54, height: 210)])
        #expect(DockFade.shapes(of: []).isEmpty)
    }

    @Test func replyIsDimmedUntilTheEmailLoads() async throws {
        let session = Session(config: nil)
        session.openSample()
        let store = try #require(session.store)
        await store.start()
        defer { store.stop() }
        store.open(store.threads[0])
        try #require(store.reading?.messages == nil)
        #expect(ActionItems.forOpenEmail(in: store, placement: .bottomBar).reply == nil)
        await eventually { store.replyTarget != nil }
        #expect(ActionItems.forOpenEmail(in: store, placement: .bottomBar).reply != nil)
    }
}

private extension UIViewController {
    static var changes: [(page: UIViewController, isAnimated: Bool, isNew: Bool, time: CFTimeInterval)] = []

    /// Takes the place of iOS's own while a test runs, and passes everything on to it.
    @objc func noteToolbarItems(_ items: [UIBarButtonItem]?, animated: Bool) {
        Self.changes.append((self, animated, (toolbarItems ?? []).count != (items ?? []).count, CACurrentMediaTime()))
        noteToolbarItems(items, animated: animated)
    }
}
