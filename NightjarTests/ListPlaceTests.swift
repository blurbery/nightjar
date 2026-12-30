import SwiftUI
import Testing
@testable import Nightjar

/// Where the list is after going back from an email on a closed Duo or an iPhone.
@MainActor @Suite(.serialized)
struct ListPlaceTests {
    /// Weeks ago, so that all of them are under one heading whatever the time is.
    private func mail(_ number: Int, minutesAgo: Double) -> MailThread {
        let from = MailContact(name: "Sender \(number)", address: "sender\(number)@example.com")
        return MailThread(id: "t\(number)", sender: from.name, subject: "Subject \(number)", snippet: "Hello", date: .now.addingTimeInterval(-40 * 86_400 - 60 * minutesAgo),
                          messages: [MessageRef(id: "m\(number)", labels: [GmailLabel.inbox])], from: from)
    }

    private enum NewMail { case none, whileReading, whileOpening }

    /// Scrolls, opens an email, lets three new ones arrive and goes back. Returns how far down the list was before and
    /// after, and how far the first email on screen is then from where the first one was.
    private func goBack(scrolled: CGFloat, lastScrolledTo saved: String? = nil, newMail: NewMail = .none, archives: Bool = false, searching: Bool = false, folds: Bool = false) async throws -> (before: CGFloat, after: CGFloat, slip: CGFloat) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first), before = scene.keyWindow
        let session = Session(config: nil)
        session.openSample()
        let old = (0..<30).map { mail($0, minutesAgo: Double($0) * 20 + 30) }
        let service = ControlledService(old), store = MailStore(service: service)
        await store.start()
        if searching {
            store.search("Subject")
            await eventually { store.activeSearch != nil && store.threads.count == 30 }
        }
        // Folding makes a new list, under the email that is already open.
        if folds {
            store.topEmails[store.mailbox] = saved
            store.open(store.threads[12])
        }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: PhoneMailbox(store: store, session: session, isWide: false).dynamicTypeSize(.large))
        window.makeKeyAndVisible()
        defer {
            store.stop()
            window.isHidden = true
            window.rootViewController = nil
            before?.makeKey()
        }
        func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }
        func list() -> UICollectionView? { views(window).compactMap { $0 as? UICollectionView }.first }
        func place() -> CGFloat? { list().map { $0.contentOffset.y + $0.adjustedContentInset.top } }
        /// Where an email is on screen. How far down the list is can't tell once emails are added out of sight above, because
        /// iOS may still be guessing their heights.
        func top(of id: String) -> CGFloat? {
            guard let list = list(), let item = store.threads.firstIndex(where: { $0.id == id }) else { return nil }
            return list.cellForItem(at: IndexPath(item: item, section: 0)).map { $0.convert($0.bounds, to: window).minY }
        }
        func receive() async throws {
            await service.setThreads((0..<3).map { mail(100 + $0, minutesAgo: Double($0 + 1)) } + old)
            await store.refresh()
            try #require(store.threads.count == 33)
        }
        if folds {
            try await Task.sleep(for: .milliseconds(1000))
            store.closeThread()
            await eventually { list() != nil }
            try await Task.sleep(for: .milliseconds(700))
            return (0, try #require(place()), try #require(top(of: "t10")) - (list()?.adjustedContentInset.top ?? 0))
        }
        await eventually { (list()?.visibleCells.count ?? 0) > 3 }
        try await Task.sleep(for: .milliseconds(300))
        if scrolled > 0 { try #require(list()).contentOffset.y += scrolled }
        store.topEmails[store.mailbox] = saved
        try await Task.sleep(for: .milliseconds(300))
        // At 200 points down, "t2" is the first email that isn't under the header.
        let left = try #require(place()), first = try #require(top(of: "t2"))
        store.open(store.threads[2])
        if newMail == .whileOpening {
            try await Task.sleep(for: .milliseconds(50))
            try #require(list() != nil, "It should still be sliding in")
            try await receive()
        }
        await eventually { list() == nil }
        // SwiftUI counts the list as gone only once the slide is over, and going back sooner never moved it.
        try await Task.sleep(for: .milliseconds(700))
        if newMail == .whileReading { try await receive() }
        if archives { store.archive([try #require(store.openThread)]) }
        store.closeThread()
        await eventually { list() != nil }
        // The slide back, and anything that moves the list after it.
        try await Task.sleep(for: .milliseconds(700))
        return (left, try #require(place()), try #require(top(of: archives ? "t3" : "t2") ?? (scrolled > 0 ? nil : first)) - first)
    }

    /// It used to move to the nearest email, or to the top.
    @Test(arguments: [false, true]) func goingBackLeavesTheListWhereItWas(searching: Bool) async throws {
        let place = try await goBack(scrolled: 200, lastScrolledTo: searching ? nil : "t2", searching: searching)
        #expect(place.before > 150 && abs(place.after - place.before) <= 1, "\(place)")
    }

    /// It went to the email that was last scrolled to: the first one, now with newer ones above it, or one far down the list
    /// if the status bar was tapped to get to the top.
    @Test(arguments: ["t0", "t8"]) func newEmailsShowAtTheTopAfterGoingBack(lastScrolledTo: String) async throws {
        let place = try await goBack(scrolled: 0, lastScrolledTo: lastScrolledTo, newMail: .whileReading)
        #expect(abs(place.before) <= 1 && abs(place.after) <= 1, "\(place)")
    }

    /// Further down, the emails that were on screen stay there, to the nearest email. A row is about 84 points.
    @Test(arguments: [false, true]) func newEmailsAboveDoNotPushTheListAlong(whileOpening: Bool) async throws {
        let place = try await goBack(scrolled: 200, lastScrolledTo: "t2", newMail: whileOpening ? .whileOpening : .whileReading)
        #expect(abs(place.slip) < 42, "\(place)")
    }

    /// The list went to the top once the email it would have gone back to was archived.
    @Test(arguments: [false, true]) func archivingTheTopEmailOnScreenKeepsThePlace(newMail: Bool) async throws {
        let place = try await goBack(scrolled: 200, lastScrolledTo: "t2", newMail: newMail ? .whileReading : .none, archives: true)
        #expect(newMail ? abs(place.slip) < 42 : abs(place.after - place.before) <= 1, "\(place)")
    }

    @Test func goingBackAfterFoldingFindsThePlace() async throws {
        let place = try await goBack(scrolled: 0, lastScrolledTo: "t10", folds: true)
        // Just under the header and the heading.
        #expect((0..<42).contains(place.slip), "\(place)")
    }

    @Test func thePlaceIsTheTopOrTheEmailsOnScreen() {
        let threads = (0..<6).map { mail($0, minutesAgo: Double($0)) }, onScreen: Set = ["t2", "t3", "t4"]
        #expect(ThreadListView.place(in: threads, onScreen: onScreen, isAtTop: true) == nil)
        #expect(ThreadListView.place(in: threads, onScreen: [], isAtTop: false) == nil)
        let left = ThreadListView.place(in: threads, onScreen: onScreen, isAtTop: false)
        #expect(left == .init(ids: ["t2", "t3", "t4"], above: 2))
        func moved(_ change: ([MailThread]) -> [MailThread]) -> String? { ThreadListView.moved(from: left, in: change(threads)) }
        #expect(moved { $0 } == nil)
        #expect(moved { [mail(9, minutesAgo: 0)] + $0 } == "t2")
        #expect(moved { Array($0.dropFirst()) } == "t2")
        // The next one takes the place of one that has gone.
        #expect(moved { $0.filter { $0.id != "t2" } } == nil)
        #expect(moved { [mail(9, minutesAgo: 0)] + $0.filter { $0.id != "t2" } } == "t3")
        #expect(moved { Array($0.prefix(2)) } == nil)
    }
}
