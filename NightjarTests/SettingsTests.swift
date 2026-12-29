import SwiftUI
import Testing
@testable import Nightjar

@MainActor
struct SettingsTests {
    private let inbox: Set<String> = ["INBOX", "CATEGORY_PERSONAL"]
    private var unread: Set<String> { inbox.union(["UNREAD"]) }

    /// All from the same moment, so they stay in the order they are given.
    private static let today = Date.now
    private func thread(_ id: String, _ labels: Set<String>...) -> MailThread {
        MailThread(id: id, sender: id, subject: id, snippet: "", date: Self.today, messages: labels.enumerated().map { MessageRef(id: "\(id)\($0)", labels: $1) })
    }
    private func opened(_ service: ControlledService, _ settings: AppSettings, _ mailbox: Mailbox = .primary) async -> MailStore {
        let store = MailStore(service: service, address: "me@example.com", settings: settings, retryDelay: .seconds(600))
        await store.start()
        if mailbox != .primary { store.show(mailbox) }
        await store.settle()
        return store
    }
    private func find(_ id: String, _ store: MailStore) throws -> MailThread { try #require(store.threads.first { $0.id == id }) }

    /// Storage of its own, removed afterwards.
    private func withDefaults(_ work: (UserDefaults) throws -> Void) throws {
        let name = "settings-tests-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try work(defaults)
    }
    private func expectUsual(_ settings: AppSettings) {
        #expect(settings.appearance == .device && settings.previewLines == 1)
        #expect(settings.swipeLeft == Swipe(first: .archive, second: .delete) && settings.swipeRight == Swipe(first: .read, second: .nothing))
        #expect(settings.images == .ask && settings.marksReadWhenOpened && settings.afterMoving == .next && settings.afterMovingAlone == .list && !settings.darkensEmails)
        #expect(!settings.allowsRules && !settings.usesSignature && settings.signature.isEmpty && settings.signatureToAdd == nil)
    }

    // MARK: Saving

    @Test func startsAsTheAppAlwaysWas() throws {
        expectUsual(AppSettings())
        try withDefaults { expectUsual(AppSettings(defaults: $0)) }
    }

    @Test func choicesAreKept() throws {
        try withDefaults { defaults in
            let settings = AppSettings(defaults: defaults)
            settings.appearance = .dark
            settings.previewLines = 0
            settings.swipeLeft = Swipe(first: .nothing, second: .nothing)
            settings.swipeRight = Swipe(first: .star, second: .archive)
            settings.images = .always
            settings.marksReadWhenOpened = false
            settings.darkensEmails = true
            settings.afterMoving = .list
            settings.afterMovingAlone = .next
            settings.usesSignature = true
            settings.signature = "Me"
            settings.allowsRules = true
            settings.trustImages(from: "Shop@example.com")
            let again = AppSettings(defaults: defaults)
            #expect(again.trustsImages(from: "shop@example.com") && !again.trustsImages(from: "shop@example.org"))
            // The address itself is never written.
            #expect(!defaults.dictionaryRepresentation().description.lowercased().contains("shop@example"))
            #expect(again.appearance == .dark && again.previewLines == 0 && again.swipeLeft == Swipe(first: .nothing, second: .nothing) && again.swipeRight == Swipe(first: .star, second: .archive))
            #expect(again.images == .always && !again.marksReadWhenOpened && again.darkensEmails && again.afterMoving == .list && again.afterMovingAlone == .next && again.signatureToAdd == "Me" && again.allowsRules)
        }
    }

    @Test func valuesItDoesNotKnowCountAsTheUsualOnes() throws {
        let keys = ["appearance", "previewLines", "swipeLeft", "swipeLeftSecond", "swipeRight", "swipeRightSecond", "images", "marksReadWhenOpened", "darkensEmails", "afterMoving", "afterMovingAlone", "usesSignature", "signature", "allowsRules", "trustedSenders"].map { "settings." + $0 }
        for bad in ["purple", 7, -1, Data([1]), ["x"]] as [Any] {
            try withDefaults { defaults in
                // Any words at all are a good signature.
                for key in keys where !(bad is String && key.hasSuffix(".signature")) { defaults.set(bad, forKey: key) }
                let settings = AppSettings(defaults: defaults)
                // Numbers can be read as words, so only what is added matters.
                settings.signature = ""
                expectUsual(settings)
            }
        }
        // Real actions, but not ones that can be chosen.
        try withDefaults { defaults in
            defaults.set("restore", forKey: "settings.swipeLeft")
            defaults.set("deleteDraft", forKey: "settings.swipeRight")
            expectUsual(AppSettings(defaults: defaults))
        }
    }

    // MARK: Swipes

    @Test func swipesFollowTheChoiceExceptWhereMailIsSpecial() {
        let settings = AppSettings()
        #expect(settings.leftSwipe(in: .primary) == [.archive, .delete] && settings.rightSwipe(in: .primary) == [.read])
        // The first is what a full swipe does, and by default that never deletes email.
        // The menu leaves none out, and shows none twice.
        #expect(Set(Mailbox.groups.joined()) == Set(Mailbox.main + Mailbox.folders) && Mailbox.groups.joined().count == Mailbox.main.count + Mailbox.folders.count)
        for box in Mailbox.main + Mailbox.folders where box != .drafts { #expect(settings.leftSwipe(in: box).first != .delete && settings.rightSwipe(in: box).first != .delete) }
        for (left, right) in [(SwipeAction.archive, SwipeAction.read), (.delete, .archive), (.nothing, .nothing), (.star, .delete)] {
            settings.swipeLeft = Swipe(first: left, second: .nothing)
            settings.swipeRight = Swipe(first: right, second: .nothing)
            #expect(settings.leftSwipe(in: .bin) == [.restore] && settings.rightSwipe(in: .bin) == [.read])
            #expect(settings.leftSwipe(in: .spam) == [.restore, .delete] && settings.rightSwipe(in: .spam) == [.read])
            #expect(settings.leftSwipe(in: .drafts) == [.deleteDraft] && settings.rightSwipe(in: .drafts).isEmpty)
        }
        #expect(settings.leftSwipe(in: .allMail) == [.star] && settings.rightSwipe(in: .allMail) == [.delete])
        settings.swipeLeft = Swipe(first: .nothing, second: .nothing)
        #expect(settings.leftSwipe(in: .primary).isEmpty)
        settings.swipeLeft = Swipe(first: .nothing, second: .star)
        #expect(settings.leftSwipe(in: .primary) == [.star])
    }

    @Test func aSwipeNeverHasTheSameButtonTwice() {
        var swipe = Swipe(first: .archive, second: .delete)
        swipe.first = .delete
        #expect(swipe.buttons == [.delete, .archive])
        swipe.first = .star
        #expect(swipe.buttons == [.star, .archive])
        swipe.first = .nothing
        #expect(swipe.buttons == [.archive])
        #expect(Swipe(first: .read, second: .read).buttons == [.read])
    }

    /// There was one choice each way, and Archive always had Delete beside it.
    @Test func swipesChosenInAnEarlierVersionStay() throws {
        for (saved, buttons) in [("archive", [.archive, .delete]), ("delete", [.delete]), ("star", [.star]), ("nothing", [])] as [(String, [SwipeAction])] {
            try withDefaults { defaults in
                defaults.set(saved, forKey: "settings.swipeRight")
                #expect(AppSettings(defaults: defaults).swipeRight.buttons == buttons)
            }
        }
    }

    // MARK: Reading

    @Test func tipsGoOnceTheyHaveBeenUsedOrClosed() async throws {
        try withDefaults { defaults in
            let settings = AppSettings(defaults: defaults)
            #expect(settings.doneTips.isEmpty)
            settings.finish(.select)
            #expect(AppSettings(defaults: defaults).doneTips == [.select])
            defaults.set(["select", "unknown"], forKey: "settings.doneTips")
            #expect(AppSettings(defaults: defaults).doneTips == [.select])
        }
        let settings = AppSettings(), store = await opened(ControlledService([thread("a", inbox)]), settings)
        store.toggleSelection(try find("a", store))
        #expect(settings.doneTips == [.select])
        store.showSender(MailContact(name: "A", address: "a@example.com"))
        #expect(settings.doneTips == [.select, .sender])
        await store.settle()
    }

    /// On a closed Duo or an iPhone the choice is its own, and starts as going back to the list.
    @Test func theNextEmailCanFollowWithoutAListBesideIt() async throws {
        let settings = AppSettings(), service = ControlledService(["a", "b", "c", "d"].map { thread($0, inbox) }), store = await opened(service, settings)
        store.open(try find("a", store))
        store.archive([try find("a", store)])
        #expect(store.openThread == nil)
        settings.afterMovingAlone = .next
        settings.afterMoving = .list
        store.open(try find("b", store))
        store.archive([try find("b", store)])
        #expect(store.openThread?.id == "c")
        // Unfolded, so the other choice counts.
        store.isBesideList = true
        store.bin([try find("c", store)])
        #expect(store.openThread == nil)
        await store.settle()
    }

    @Test func openingLeavesEmailsUnreadWhenAsked() async throws {
        let settings = AppSettings(), service = ControlledService([thread("a", unread), thread("b", unread), thread("c", unread)])
        settings.marksReadWhenOpened = false
        let store = await opened(service, settings)
        store.isBesideList = true
        store.open(try find("a", store))
        await store.settle()
        #expect(store.reading?.expanded == ["a0"])
        // The next email opens by itself, and stays unread too.
        store.archive([try find("a", store)])
        await store.settle()
        #expect(store.openThread?.id == "b")
        store.isInFront = false
        store.isInFront = true
        store.compose()
        store.draft = nil
        await store.settle()
        #expect(await service.unread(in: .allMail) == ["a0", "b0", "c0"])
        // Turning it on again is for what you open from then on.
        settings.marksReadWhenOpened = true
        store.isShowingSettings = true
        store.isShowingSettings = false
        await store.settle()
        #expect(await service.unread(in: .primary) == ["b0", "c0"])
        store.open(try find("c", store))
        await store.settle()
        #expect(await service.unread(in: .primary) == ["b0"])
    }

    @Test func youCanStillMarkAsReadYourself() async throws {
        let settings = AppSettings(), service = ControlledService([thread("a", unread)])
        settings.marksReadWhenOpened = false
        let store = await opened(service, settings)
        store.open(try find("a", store))
        await store.settle()
        store.setRead(true, [try find("a", store)])
        await store.settle()
        #expect(await service.unread(in: .primary).isEmpty)
    }

    @Test func aReplyThatArrivesBehindSettingsStaysUnreadUntilYouAreBack() async throws {
        let service = ControlledService([thread("a", inbox)]), store = await opened(service, AppSettings())
        store.open(try find("a", store))
        await store.settle()
        store.isShowingSettings = true
        await service.setThreads([thread("a", inbox, unread)])
        await store.refresh()
        await store.settle()
        #expect(store.reading?.messages?.count == 2)
        #expect(await service.labels(of: "a1") == unread)
        store.isShowingSettings = false
        await store.settle()
        #expect(await service.labels(of: "a1") == inbox)
    }

    @Test func goesBackToTheListWhenAsked() async throws {
        let settings = AppSettings(), service = ControlledService([thread("a", unread), thread("b", unread), thread("c", unread)])
        let store = await opened(service, settings)
        store.isBesideList = true
        settings.afterMoving = .list
        store.open(try find("a", store))
        store.archive([try find("a", store)])
        #expect(store.openThread == nil && store.reading == nil)
        // The choice counts at once.
        settings.afterMoving = .next
        store.open(try find("b", store))
        store.bin([try find("b", store)])
        #expect(store.openThread?.id == "c")
        await store.settle()
    }

    @Test func imagesNeverLoadByThemselvesInSpamOrBin() async throws {
        let settings = AppSettings(), service = ControlledService([thread("a", inbox, ["TRASH"], ["SPAM"]), thread("s", ["SPAM"]), thread("t", ["TRASH"])])
        let store = await opened(service, settings)
        func loading(_ id: String) async throws -> [String] {
            store.open(try find(id, store))
            await store.settle()
            return try #require(store.reading?.messages).filter(store.loadsImagesUnasked).map(\.id)
        }
        #expect(try await loading("a").isEmpty)
        settings.images = .always
        // Only the first, though all three are in the conversation.
        #expect(store.reading?.messages?.count == 3)
        #expect(try await loading("a") == ["a0"])
        // Gmail has put it in Spam since the list was loaded.
        #expect(!store.loadsImagesUnasked(in: MailMessage(id: "a0", from: .unknown, date: .now, labels: ["SPAM"])))
        // Nothing is known about this one, so it waits to be asked.
        #expect(!store.loadsImagesUnasked(in: MailMessage(id: "new", from: .unknown, date: .now)))
        for (box, id) in [(Mailbox.spam, "s"), (.bin, "t"), (.bin, "a")] {
            store.show(box)
            await store.settle()
            #expect(try await loading(id).isEmpty)
        }
    }

    private func email(_ labels: Set<String>?, id: String = "new", from address: String = "shop@example.com") -> MailMessage {
        MailMessage(id: id, from: MailContact(name: "Shop", address: address), date: .now, labels: labels)
    }

    @Test func loadingImagesOnceTrustsTheSender() async throws {
        let store = await opened(ControlledService([thread("a", inbox)]), AppSettings())
        store.open(try find("a", store))
        await store.settle()
        #expect(!store.loadsImagesUnasked(in: email(inbox)))
        store.loadImages(in: email(inbox))
        #expect(store.reading?.imagesAllowed == ["new"] && store.toast != nil)
        store.closeThread()
        #expect(store.loadsImagesUnasked(in: email(inbox, id: "later", from: "Shop@Example.com")))
        #expect(!store.loadsImagesUnasked(in: email(inbox, from: "other@example.com")))
        // Anyone can say they are the shop, and Gmail puts most of those in Spam.
        #expect(!store.loadsImagesUnasked(in: email(["SPAM"])) && !store.loadsImagesUnasked(in: email(["TRASH"])) && !store.loadsImagesUnasked(in: email(nil)))
        store.settings.trustImages(from: "shop@example.com", false)
        #expect(!store.loadsImagesUnasked(in: email(inbox)))
    }

    @Test func loadingImagesInSpamTrustsNobody() async throws {
        let store = await opened(ControlledService([thread("a", inbox), thread("s", ["SPAM"])]), AppSettings())
        store.open(try find("a", store))
        await store.settle()
        store.loadImages(in: email(["SPAM"]))
        store.show(.spam)
        await store.settle()
        store.open(try find("s", store))
        await store.settle()
        store.loadImages(in: email(inbox, id: "s0"))
        #expect(store.settings.trustedSenders.isEmpty && store.reading?.imagesAllowed == ["s0"])
    }

    @Test func imagesInPrimaryAndImportant() async throws {
        let settings = AppSettings(), store = await opened(ControlledService([thread("a", inbox)]), settings)
        store.open(try find("a", store))
        await store.settle()
        settings.images = .important
        for labels in [["INBOX"], ["INBOX", "CATEGORY_PERSONAL"], ["CATEGORY_PERSONAL"], ["INBOX", "CATEGORY_PROMOTIONS", "IMPORTANT"]] as [Set<String>] { #expect(store.loadsImagesUnasked(in: email(labels)), "\(labels)") }
        for labels in [["INBOX", "CATEGORY_PROMOTIONS"], ["CATEGORY_SOCIAL"], ["SPAM", "IMPORTANT"], ["TRASH"]] as [Set<String>] { #expect(!store.loadsImagesUnasked(in: email(labels)), "\(labels)") }
        #expect(!store.loadsImagesUnasked(in: email(nil)))
    }

    // MARK: Signature

    private func signing(_ text: String = "Me\n+44") -> AppSettings {
        let settings = AppSettings()
        settings.usesSignature = true
        settings.signature = text
        return settings
    }

    @Test func aSignatureIsAddedOnlyWhenThereIsOne() {
        let settings = signing(" \n Me\r\n+44 \n")
        #expect(settings.signatureToAdd == "Me\n+44")
        settings.usesSignature = false
        #expect(settings.signatureToAdd == nil && settings.signature.contains("Me"))
        #expect(signing(" \n ").signatureToAdd == nil)
        #expect(Draft().signed(nil).body.isEmpty)
    }

    @Test func newEmailsAndRepliesAreSignedOnce() async throws {
        let service = ControlledService([thread("a", inbox)]), store = await opened(service, signing())
        await service.setMessages([MailMessage(id: "a0", from: MailContact(name: "A", address: "a@example.com"), date: .now, text: "Hello")], in: "a")
        store.compose()
        let new = try #require(store.draft)
        #expect(new.body == "\n\nMe\n+44" && new.signed("Me").body == new.body)
        store.draft = nil
        store.open(try find("a", store))
        await store.settle()
        store.reply(to: try #require(store.replyTarget), all: false)
        let reply = try #require(store.draft)
        #expect(reply.isReply && reply.fullBody.hasPrefix("\n\nMe\n+44\n\nOn ") && reply.fullBody.hasSuffix("> Hello"))
        #expect(reply.fullBody.components(separatedBy: "+44").count == 2)
        store.draft = nil
        await store.settle()
    }

    @Test func forwardsAreSignedAboveTheOriginal() async throws {
        let store = await opened(ControlledService([thread("a", inbox)]), signing())
        store.open(try #require(store.threads.first))
        await store.settle()
        let newest = try #require(store.replyTarget)
        store.forward(newest)
        let draft = try #require(store.draft)
        #expect(draft.isForward && draft.body == "\n\nMe\n+44" && draft.quoted.hasPrefix("---------- Forwarded message"))
        #expect(draft.fullBody.hasPrefix(draft.body) && !draft.hasChanges(since: draft))
    }

    @Test func aSavedDraftIsNotSignedAgain() async throws {
        let saved = MailThread(id: "d", sender: "", subject: "", snippet: "", date: .now, messages: [MessageRef(id: "d0", labels: ["DRAFT"])], drafts: ["d0"])
        let store = await opened(ControlledService([saved]), signing(), .drafts)
        store.open(try find("d", store))
        await eventually { store.draft != nil }
        #expect(store.draft?.body == "d0" && store.draft?.isSigned == false)
        #expect(store.draft?.signed("Me").body == "d0")
    }

    @Test func emptyingASavedSampleDraftIsStillAChange() async throws {
        let service: any MailService = SampleMailService(), new = Draft().signed("Me")
        try await service.save(new)
        let saved = try #require(try await service.draft(messageID: new.id.uuidString))
        var emptied = saved
        emptied.body = ""
        #expect(!saved.isSigned && emptied.hasChanges(since: saved))
    }

    @Test func aSignatureByItselfIsNothingToSave() {
        let start = Draft().signed("Me")
        var draft = start
        #expect(!draft.hasChanges(since: start))
        // Taken out, wholly or with its empty lines left behind.
        for body in ["", "\n\n"] { draft.body = body; #expect(!draft.hasChanges(since: start)) }
        draft.subject = "Hi"
        #expect(draft.hasChanges(since: start))
        draft = start
        draft.body = "Hi\n\nMe"
        #expect(draft.hasChanges(since: start))
        // Without a signature, emptying a draft is still a change.
        let saved = Draft(body: "Words", savedID: "s")
        draft = saved
        draft.body = ""
        #expect(draft.hasChanges(since: saved) && !saved.hasChanges(since: saved))
    }

    @Test func writingStartsAboveTheSignature() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let editor = BodyEditor(), window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: BodyField(editor: editor, start: RichText("\n\nMe"), prompt: "", startsAtTop: true) { _ in })
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        func search(_ view: UIView) -> BodyView? { view as? BodyView ?? view.subviews.lazy.compactMap(search).first }
        let field = try #require(search(window))
        #expect(field.text == "\n\nMe" && field.selectedRange == NSRange(location: 0, length: 0))
    }

    @Test func signingOutForgetsTheSignature() async throws {
        let name = "settings-tests-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults), saved = SavedSignIn(refreshToken: "x", address: "me@example.com")
        let session = Session(config: GoogleConfig(clientID: "123-abc.apps.googleusercontent.com"), storage: MemoryStorage(saved).storage, network: FakeServer.session { _ in .init() }, settings: settings)
        let store = try #require(session.store)
        #expect(store.settings === settings)
        settings.usesSignature = true
        settings.signature = "Me"
        settings.appearance = .dark
        settings.allowsRules = true
        settings.trustImages(from: "shop@example.com")
        store.isShowingSettings = true
        await session.signOut()
        #expect(session.store == nil && !store.isShowingSettings)
        #expect(!defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("settings.") && $0.hasSuffix("signature") })
        let again = AppSettings(defaults: defaults, account: "me@example.com")
        #expect(again.signatureToAdd == nil && !again.usesSignature && !again.allowsRules && again.trustedSenders.isEmpty && again.appearance == .dark)
    }

    /// Settings can come back from a backup without the sign-in they belong to.
    @Test func sampleMailNeverShowsYourSignature() async throws {
        let settings = signing("Real name"), session = Session(config: nil, settings: settings)
        settings.appearance = .dark
        session.openSample()
        let store = try #require(session.store)
        store.compose()
        #expect(store.draft?.body == "" && session.settings.appearance == .dark)
        store.settings.signature = "Sample"
        store.settings.appearance = .light
        await session.signOut()
        #expect(session.settings === settings && settings.signature == "Real name" && settings.appearance == .dark)
    }

    @Test func everyUnconfirmedChangeIsCounted() async throws {
        let service = ControlledService([thread("a", inbox), thread("b", inbox)]), store = await opened(service, AppSettings())
        await service.changing.close()
        store.archive([try find("a", store)])
        store.bin([try find("b", store)])
        // The first is being sent right now, so neither counts as waiting.
        #expect(store.unconfirmedChanges == 2 && store.waitingChanges == 0)
        await service.changing.open()
        await store.settle()
        #expect(store.unconfirmedChanges == 0)
    }

    @Test func aDraftBeingDeletedCountsToo() async throws {
        let service = ControlledService([MailThread(id: "d", sender: "d", subject: "", snippet: "", date: .now, messages: [MessageRef(id: "d0", labels: ["DRAFT"])], drafts: ["d0"])])
        let store = await opened(service, AppSettings(), .drafts)
        await service.deleting.close()
        store.deleteDraft(try find("d", store))
        await service.deleting.waitForArrival()
        #expect(store.unconfirmedChanges == 1)
        await service.deleting.open()
        await eventually { store.unconfirmedChanges == 0 }
        await store.settle()
    }

    @Test func markingReadFollowsTheChoiceWhenTheEmailWasOpened() async throws {
        let settings = AppSettings(), service = ControlledService([thread("a", unread)])
        settings.marksReadWhenOpened = false
        let store = await opened(service, settings)
        await service.reading.close()
        store.open(try find("a", store))
        settings.marksReadWhenOpened = true
        await service.reading.open()
        await store.settle()
        #expect(await service.unread(in: .primary) == ["a0"])
        store.closeThread()
        store.open(try find("a", store))
        await store.settle()
        #expect(await service.unread(in: .primary).isEmpty)
    }

    // MARK: Appearance

    /// Only a closed Duo stays upright.
    @Test func aClosedDuoStaysUpright() {
        #expect(OrientationLock.allowed(whenClosed: true, on: .phone) == .portrait)
        #expect(OrientationLock.allowed(whenClosed: false, on: .phone) == .allButUpsideDown && OrientationLock.allowed(whenClosed: false, on: .pad) == .all)
    }

    @Test func appearanceReachesTheWholeWindow() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), view = WindowAppearance.StyleView()
        view.style = .dark
        window.addSubview(view)
        #expect(window.overrideUserInterfaceStyle == .dark)
        view.style = .unspecified
        #expect(window.overrideUserInterfaceStyle == .unspecified)
    }
}
