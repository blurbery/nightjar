import SwiftUI
import Testing
@testable import Nightjar

@MainActor
struct ReaderLayoutTests {
    /// Keep the outgoing reader mounted, as the navigation stack does until its transition finishes.
    @Test func goingBackKeepsTheEmailVisibleUntilItLeavesTheScreen() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let sender = MailContact(name: "Maya", address: "maya@example.com")
        let thread = MailThread(id: "t", sender: sender.name, subject: "Dinner", snippet: "Hello", date: .now,
                                messages: [MessageRef(id: "m", labels: [GmailLabel.inbox])], from: sender)
        let service = ControlledService([thread]), store = MailStore(service: service)
        await service.setMessages([MailMessage(id: "m", from: sender, date: thread.date, text: String(repeating: "Hello\n", count: 60))], in: thread.id)
        await store.start()
        defer { store.stop() }
        store.open(thread)
        await store.settle()
        let window = readerWindow(store, in: scene, viewport: 500)
        defer { window.isHidden = true }
        await eventually { height(window) > 1000 }
        let before = height(window)
        store.closeThread()
        #expect(store.reading == nil && store.openThread == nil)
        // Give SwiftUI a display cycle to draw the now-deselected page.
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
        #expect(abs(height(window) - before) <= 1)
    }

    /// Use exactly the same words for the preview and the full email, tall enough to scroll in both.
    /// Any extra height when the recipient arrives would push those words down.
    @Test func loadingRecipientsKeepsTheBodyInPlace() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let sender = MailContact(name: "Maya Chen", address: "maya@example.com")
        let me = MailContact(name: "Alex", address: "alex@example.com")
        let body = String(repeating: "A day on the water.\n", count: 45) + "Maya"
        let thread = MailThread(id: "t", sender: sender.name, subject: "Sailing", snippet: body, date: .now,
                                messages: [MessageRef(id: "m", labels: [GmailLabel.inbox])], from: sender)
        let service = ControlledService([thread]), store = MailStore(service: service, address: me.address)
        await service.setMessages([MailMessage(id: "m", from: sender, to: [me], date: thread.date, text: body)], in: thread.id)
        await service.reading.close()
        store.open(thread)
        await service.reading.waitForArrival()
        let before = await pageHeight(store, in: scene)
        await service.reading.open()
        await eventually { store.reading?.messages != nil }
        let after = await pageHeight(store, in: scene)
        #expect(abs(after - before) <= 1, "Page height changed from \(before) to \(after) when the email loaded")
    }

    /// A collapsed three-message conversation must still have more headers than a two-message one.
    @Test func collapsingTheNewestMessageKeepsItsHeader() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func collapsedHeight(_ count: Int) async throws -> CGFloat {
            let refs = (0..<count).map { MessageRef(id: String($0), labels: [GmailLabel.inbox]) }
            let thread = MailThread(id: "t", sender: "A", subject: "Hello", snippet: "", date: .now, messages: refs, count: count)
            let store = MailStore(service: ControlledService([thread]))
            await store.start()
            defer { store.stop() }
            store.open(thread)
            await store.settle()
            let latest = try #require(store.reading?.messages?.last)
            store.toggleExpanded(latest)
            #expect(store.reading?.expanded.isEmpty == true)
            return await pageHeight(store, in: scene, viewport: 100)
        }
        let two = try await collapsedHeight(2), three = try await collapsedHeight(3)
        #expect(three >= two + 44)
    }

    @Test func aFailedRefreshKeepsTheSenderTipAboveTheEmail() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let sender = MailContact(name: "Maya", address: "maya@example.com")
        var thread = MailThread(id: "t", sender: sender.name, subject: "Reply", snippet: "", date: .now,
                                messages: [MessageRef(id: "m", labels: [GmailLabel.inbox])], from: sender)
        let service = ControlledService([thread]), store = MailStore(service: service)
        store.settings.finish(.select)
        await store.start()
        store.open(thread)
        await store.settle()
        thread.messages.append(MessageRef(id: "reply", labels: [GmailLabel.inbox]))
        thread.count = 2
        await service.setThreads([thread])
        await service.failMessages(.offline)
        await store.refresh()
        await store.settle()
        try #require(store.reading?.errorText != nil && store.reading?.messages?.count == 1)
        let failed = await pageHeight(store, in: scene, viewport: 100)
        store.settings.finish(.sender)
        let dismissed = await pageHeight(store, in: scene, viewport: 100)
        #expect(failed >= dismissed + 44)
    }

    /// WebKit needs a turn of the run loop to measure the document. Check the very first layout,
    /// when the reader must still be showing the same words as the inbox preview.
    @Test(arguments: [false, true]) func aLongPreviewStaysInPlaceWhileHTMLIsMeasured(withFile: Bool) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let sender = MailContact(name: "Maya", address: "maya@example.com")
        let thread = MailThread(id: "t", sender: sender.name, subject: "News", snippet: String(repeating: "Line\n", count: 30),
                                date: .now, messages: [MessageRef(id: "m", labels: [GmailLabel.inbox])], from: sender)
        let service = ControlledService([thread]), store = MailStore(service: service)
        let page = HTMLBody(String(repeating: "<p>Line</p>", count: 60))
        let files = withFile ? [MailAttachment(name: "Guide.pdf", size: 512, attachmentID: "guide")] : []
        await service.setMessages([MailMessage(id: "m", from: sender, date: thread.date, html: page, attachments: files)], in: thread.id)
        await store.start()
        defer { store.stop() }
        await service.reading.close()
        store.open(thread)
        await service.reading.waitForArrival()
        let preview = await pageHeight(store, in: scene)
        await service.reading.open()
        await store.settle()
        let window = readerWindow(store, in: scene, viewport: 500)
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        await eventually { height(window) > 0 }
        #expect(abs(height(window) - preview) <= 1)
        await eventually { height(window) > preview + 500 }
        if withFile {
            // Compare against the measured body without its file, using the same viewport.
            let plain = MailStore(service: service)
            await service.setMessages([MailMessage(id: "m", from: sender, date: thread.date, html: page)], in: thread.id)
            plain.open(thread)
            await eventually { plain.reading?.messages != nil }
            let other = readerWindow(plain, in: scene, viewport: 500)
            defer { other.isHidden = true; plain.stop() }
            await eventually { height(other) > preview + 500 }
            await eventually { height(window) >= height(other) + 60 }
        }
    }

    private func readerWindow(_ store: MailStore, in scene: UIWindowScene, viewport: CGFloat) -> UIWindow {
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ThreadView(store: store, isWide: false)
            .dynamicTypeSize(.large).frame(width: 360, height: viewport))
        window.isHidden = false
        return window
    }

    private func height(_ view: UIView) -> CGFloat {
        max((view as? UIScrollView)?.contentSize.height ?? 0, view.subviews.map(height).max() ?? 0)
    }

    private func pageHeight(_ store: MailStore, in scene: UIWindowScene, viewport: CGFloat = 500) async -> CGFloat {
        let window = readerWindow(store, in: scene, viewport: viewport)
        defer { window.isHidden = true }
        await eventually { height(window) > viewport }
        return height(window)
    }
}
