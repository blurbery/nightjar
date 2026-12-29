import SwiftUI
import Testing
@testable import Nightjar

@MainActor
struct NightjarStyleTests {
    private func luminance(_ color: Color, in style: UIUserInterfaceStyle) throws -> Double {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        let resolved = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        try #require(resolved.getRed(&red, green: &green, blue: &blue, alpha: nil))
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// The same colours are used for a filled button, its icon and the selected category.
    @Test func actionsAndUnreadCountsStayLegible() throws {
        let pairs: [(Color, Color)] = [(.nightjarBase, .nightjarButton), (.nightjarGrey, .nightjarRaised), (.nightjarGrey, .nightjarSelected),
                                     (.nightjarGrey, .inboxSurface), (.nightjarGrey, .inboxSelection), (.nightjarEmphasis, .inboxSelection)]
        for style in [UIUserInterfaceStyle.light, .dark] {
            for (ink, background) in pairs {
                let a = try luminance(ink, in: style), b = try luminance(background, in: style)
                #expect((max(a, b) + 0.05) / (min(a, b) + 0.05) >= 4.5)
            }
        }
    }

    @Test func dateGroupsUseLocalDaysWithoutReorderingOrDroppingMail() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Australia/Sydney"))
        // The clocks went forward yesterday. Subtracting 24 hours would miss midnight.
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 5, hour: 12)))
        let start = calendar.startOfDay(for: now)
        let days = try [0, 0, -1, -2, -6, -7].enumerated().map { index, offset in
            let date = try #require(calendar.date(byAdding: .day, value: offset, to: start))
            return MailThread(id: String(index), sender: "Jo", subject: "Update", snippet: "", date: date, messages: [])
        }
        func sections(_ rows: [MailThread], drafts: Bool = false) -> [MailSection] {
            MailSection.sections(rows, drafts: drafts, now: now, calendar: calendar)
        }
        let groups = sections(days)
        #expect(groups.map(\.id) == [.today, .yesterday, .week, .earlier])
        #expect(groups.map { $0.rows.count } == [2, 1, 2, 1])
        #expect(groups.flatMap(\.rows) == days)
        #expect(sections([]).isEmpty)
        #expect(sections([days[5]]).map(\.id) == [.earlier])
        let drafts = [days[3], days[0], days[2]]
        #expect(sections(drafts, drafts: true).flatMap(\.rows) == drafts)
    }

    /// In the menu and Settings, and in the dock or top bar, which draw it differently.
    @Test func profilePhotosKeepTheirColours() throws {
        let bounds = CGRect(x: 0, y: 0, width: 38, height: 38)
        let photo = UIGraphicsImageRenderer(bounds: bounds).pngData { context in UIColor(red: 0.8, green: 0.2, blue: 0.4, alpha: 1).setFill(); context.fill(bounds) }
        func middle(_ image: CGImage?) throws -> [Int] {
            let image = try #require(image), space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                 space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
            return pixel.map(Int.init)
        }
        let menu = try middle(ImageRenderer(content: ProfilePhoto(photo: photo, address: "me@example.com")).cgImage)
        let bar = try middle(ProfilePhoto.barPhoto(photo)?.cgImage)
        for pixel in [menu, bar] {
            #expect(zip(pixel, [204, 51, 102, 255]).allSatisfy { abs($0 - $1) <= 4 }, "\(pixel)")
        }
        #expect(ProfilePhoto.barPhoto(nil) == nil)
    }

    /// Settings, writing and a sender's profile are sheets, which don't take this from the page under them.
    @Test func noPageShowsAScrollBar() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let session = Session(config: nil)
        session.openSample()
        let store = try #require(session.store)
        await store.start()
        defer { store.stop() }
        let window = UIWindow(windowScene: scene), root = UIHostingController(rootView: MailboxView(store: store, session: session).scrollIndicators(.visible))
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        func scrolling(_ view: UIView) -> [UIScrollView] { ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolling) }
        func isClean(_ view: UIView?) -> Bool { view.map(scrolling)?.allSatisfy { !$0.isScrollEnabled || (!$0.showsVerticalScrollIndicator && !$0.showsHorizontalScrollIndicator) } == true }
        await eventually { !scrolling(window).isEmpty }
        #expect(isClean(root.view), "The mailbox")
        let sender = try #require(store.threads.first?.from)
        let sheets: [(name: String, open: () -> Void, close: () -> Void)] = [
            ("Settings", { store.isShowingSettings = true }, { store.isShowingSettings = false }),
            ("Writing", { store.compose() }, { store.draft = nil }),
            ("Sender", { store.showSender(sender) }, { store.sender = nil }),
        ]
        for sheet in sheets {
            sheet.open()
            await eventually { root.presentedViewController.map { scrolling($0.view) }?.contains { $0.bounds.height > 200 } == true }
            #expect(isClean(root.presentedViewController?.view), "\(sheet.name)")
            sheet.close()
            await eventually { root.presentedViewController == nil }
        }
    }

    @Test func initialsUseFirstAndLastNamesAndSkipTheRecipientPrefix() {
        #expect(Avatar(name: "Maya Chen").initials == "MC")
        #expect(Avatar(name: "To: Jo Ellis").initials == "JE")
        #expect(Avatar(name: "  Ana María  Núñez ").initials == "AN")
        #expect(Avatar(name: "港湾").initials == "港")
        #expect(Avatar(name: "8am").initials == "8")
        #expect(Avatar(name: "alex@example.com").initials == "A")
        #expect(Avatar(name: "—").initials == "?")
    }
}
