import Foundation
import Observation

enum Appearance: String, CaseIterable {
    case device, light, dark
    var title: String { switch self { case .device: "Match device"; case .light: "Light"; case .dark: "Dark" } }
}

enum ImageLoading: String, CaseIterable {
    /// `ask` asks once for each sender, and `important` doesn't ask in Primary or for anything Gmail marks important.
    case ask, important, always
    var title: String { switch self { case .ask: "Ask for each sender"; case .important: "Primary and Important"; case .always: "Always" } }
}

/// Where you go after the open email leaves the list beside it.
enum AfterMoving: String, CaseIterable {
    case next, list
    var title: String { switch self { case .next: "Next email"; case .list: "Back to the list" } }
}

enum SwipeAction: String {
    case archive, delete, read, star, nothing
    /// Only in Bin, Spam and Drafts, so they can't be chosen.
    case restore, deleteDraft

    static let choices: [SwipeAction] = [.archive, .delete, .read, .star, .nothing]
    var title: String {
        switch self {
        case .archive: "Archive"
        case .delete, .deleteDraft: "Delete"
        case .read: "Mark read or unread"
        case .star: "Star"
        case .nothing: "None"
        case .restore: "Restore"
        }
    }

}

/// What swiping one way offers: up to two buttons. The first is nearest the edge, and is what a full swipe does.
struct Swipe: Equatable {
    var first: SwipeAction {
        // Choosing what the second one has makes them change places, so the same button is never there twice.
        didSet { if first == second { second = oldValue } }
    }
    var second: SwipeAction
    var buttons: [SwipeAction] { (first == second ? [first] : [first, second]).filter { $0 != .nothing } }
}

/// Things that aren't obvious from the screen. Each is said until it has been done once, or closed.
enum Tip: String, CaseIterable {
    case select, sender
    var text: String {
        switch self {
        case .select: "Hold an email to select it."
        case .sender: "Tap the circle to see who it's from, and where their email goes."
        }
    }
}

/// What the person has chosen in Settings. Kept on this device, and never holds anything from an email.
///
/// Most of it is the same for every account. The signature, trusted senders and whether rules are allowed belong to one, so each account
/// that is opened gets an object of its own, and nothing late can change another's.
///
/// Anything missing or not understood counts as the usual choice, so a setting from another version can't break the app.
@MainActor @Observable
final class AppSettings {
    var appearance: Appearance { didSet { save(appearance.rawValue, "appearance") } }
    /// How much of each email the list shows under its subject: none, 1 or 2 lines.
    var previewLines: Int { didSet { save(previewLines, "previewLines") } }
    var swipeLeft: Swipe { didSet { save(swipeLeft, "swipeLeft") } }
    var swipeRight: Swipe { didSet { save(swipeRight, "swipeRight") } }
    var images: ImageLoading { didSet { save(images.rawValue, "images") } }
    /// Being tried out, so it is off until it is asked for.
    var darkensEmails: Bool { didSet { save(darkensEmails, "darkensEmails") } }
    var marksReadWhenOpened: Bool { didSet { save(marksReadWhenOpened, "marksReadWhenOpened") } }
    /// Beside the list, and by itself, as on a closed Duo.
    var afterMoving: AfterMoving { didSet { save(afterMoving.rawValue, "afterMoving") } }
    var afterMovingAlone: AfterMoving { didSet { save(afterMovingAlone.rawValue, "afterMovingAlone") } }
    var usesSignature: Bool { didSet { savePersonal(usesSignature, "usesSignature") } }
    var signature: String { didSet { savePersonal(signature.isEmpty ? nil : signature, "signature") } }

    /// Senders whose images load without asking, by a code worked out from each address, so that no address is written here.
    private(set) var trustedSenders: Set<String> { didSet { savePersonal(trustedSenders.isEmpty ? nil : trustedSenders.sorted(), "trustedSenders") } }
    func trustsImages(from address: String) -> Bool { !trustedSenders.isEmpty && trustedSenders.contains(address.accountID) }
    func trustImages(from address: String, _ isTrusted: Bool = true) {
        guard MailContact.isAddress(address), trustsImages(from: address) != isTrusted else { return }
        if isTrusted { trustedSenders.insert(address.accountID) } else { trustedSenders.remove(address.accountID) }
    }
    func forgetTrustedSenders() { trustedSenders = [] }

    /// Google allowed sender rules, so signing in to the same account again asks for them too.
    var allowsRules: Bool { didSet { savePersonal(allowsRules, "allowsRules") } }

    private(set) var doneTips: Set<Tip> { didSet { save(doneTips.map(\.rawValue).sorted(), "doneTips") } }
    func finish(_ tip: Tip) { if !doneTips.contains(tip) { doneTips.insert(tip) } }

    private let defaults: UserDefaults?
    /// Where the account's own choices are kept. Nil once it has signed out, so nothing can bring them back.
    @ObservationIgnored private var personalPrefix: String?

    /// Without `defaults`, nothing is saved. Tests rely on that, because they run inside the real app.
    /// Without an account, its choices are read from where earlier versions kept them, when there was only one.
    init(defaults: UserDefaults? = nil, account address: String? = nil) {
        self.defaults = defaults
        let personalPrefix = address.map(Self.prefix(for:)) ?? Self.prefix
        self.personalPrefix = personalPrefix
        func saved<Value>(_ key: String, _ prefix: String = AppSettings.prefix) -> Value? { defaults?.object(forKey: prefix + key) as? Value }
        func choice<Value: RawRepresentable<String>>(_ key: String) -> Value? {
            guard let text: String = saved(key) else { return nil }
            return Value(rawValue: text)
        }
        func swipe(_ key: String) -> SwipeAction? { choice(key).flatMap { SwipeAction.choices.contains($0) ? $0 : nil } }
        appearance = choice("appearance") ?? .device
        previewLines = saved("previewLines").flatMap { (0...2).contains($0) ? $0 : nil } ?? 1
        // Earlier versions had one choice each way, and always put Delete beside Archive.
        func swipes(_ key: String, _ usual: SwipeAction) -> Swipe {
            let first = swipe(key) ?? usual
            return Swipe(first: first, second: swipe(key + "Second") ?? (first == .archive ? .delete : .nothing))
        }
        swipeLeft = swipes("swipeLeft", .archive)
        swipeRight = swipes("swipeRight", .read)
        images = choice("images") ?? .ask
        darkensEmails = saved("darkensEmails") ?? false
        marksReadWhenOpened = saved("marksReadWhenOpened") ?? true
        afterMoving = choice("afterMoving") ?? .next
        afterMovingAlone = choice("afterMovingAlone") ?? .list
        usesSignature = saved("usesSignature", personalPrefix) ?? false
        signature = saved("signature", personalPrefix) ?? ""
        allowsRules = saved("allowsRules", personalPrefix) ?? false
        trustedSenders = Set(saved("trustedSenders", personalPrefix) as [String]? ?? [])
        doneTips = Set((saved("doneTips") as [String]? ?? []).compactMap(Tip.init))
    }

    /// The same choices, without anything personal, and never saved.
    func forSample() -> AppSettings {
        let copy = AppSettings()
        copy.takeShared(from: self)
        return copy
    }

    /// Everything that is the same for every account.
    func takeShared(from other: AppSettings) {
        (appearance, previewLines, swipeLeft, swipeRight) = (other.appearance, other.previewLines, other.swipeLeft, other.swipeRight)
        (images, marksReadWhenOpened, afterMoving, afterMovingAlone) = (other.images, other.marksReadWhenOpened, other.afterMoving, other.afterMovingAlone)
        (darkensEmails, doneTips) = (other.darkensEmails, other.doneTips)
    }

    // MARK: Accounts

    /// The same choices with another account's own.
    func opened(for address: String) -> AppSettings {
        let next = AppSettings(defaults: defaults, account: address)
        if defaults == nil { next.takeShared(from: self) }
        return next
    }

    /// For the account opened at launch. Earlier versions didn't say whose signature it was, because there was only one account.
    func belong(to address: String) {
        let prefix = Self.prefix(for: address)
        personalPrefix = prefix
        if let defaults, Self.personalKeys.contains(where: { defaults.object(forKey: prefix + $0) != nil }) {
            let own = AppSettings(defaults: defaults, account: address)
            (usesSignature, signature, allowsRules, trustedSenders) = (own.usesSignature, own.signature, own.allowsRules, own.trustedSenders)
        } else {
            savePersonal(usesSignature, "usesSignature")
            savePersonal(signature.isEmpty ? nil : signature, "signature")
            savePersonal(allowsRules, "allowsRules")
        }
        for key in Self.personalKeys { defaults?.removeObject(forKey: Self.prefix + key) }
    }

    /// Removes what belongs to anyone but these, such as after restoring a backup, which has settings but no sign-ins.
    func forgetAccounts(except addresses: [String]) {
        guard let defaults else { return }
        let kept = addresses.map(Self.prefix(for:))
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.accountPrefix) && !kept.contains(where: key.hasPrefix) { defaults.removeObject(forKey: key) }
        for key in Self.personalKeys { defaults.removeObject(forKey: Self.prefix + key) }
    }

    private static let prefix = "settings."
    private static let accountPrefix = prefix + "account."
    private static let personalKeys = ["usesSignature", "signature", "allowsRules", "trustedSenders"]
    private static func prefix(for address: String) -> String { accountPrefix + address.accountID + "." }
    private func save(_ value: Any?, _ key: String) { defaults?.set(value, forKey: Self.prefix + key) }
    private func save(_ swipe: Swipe, _ key: String) {
        save(swipe.first.rawValue, key)
        save(swipe.second.rawValue, key + "Second")
    }
    private func savePersonal(_ value: Any?, _ key: String) { if let personalPrefix { defaults?.set(value, forKey: personalPrefix + key) } }

    // MARK: Swipes

    func leftSwipe(in box: Mailbox) -> [SwipeAction] {
        switch box {
        case .drafts: [.deleteDraft]
        case .bin: [.restore]
        case .spam: [.restore, .delete]
        default: swipeLeft.buttons
        }
    }

    func rightSwipe(in box: Mailbox) -> [SwipeAction] {
        switch box {
        case .drafts: []
        case .bin, .spam: [.read]
        default: swipeRight.buttons
        }
    }

    // MARK: Signature

    /// What to add to a new email, if anything.
    var signatureToAdd: String? {
        let text = signature.replacing("\r\n", with: "\n").replacing("\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return usesSignature && !text.isEmpty ? text : nil
    }

    /// These belong to whoever is signed in, so they go when they do.
    func forgetAccount() {
        if let personalPrefix { for key in Self.personalKeys { defaults?.removeObject(forKey: personalPrefix + key) } }
        personalPrefix = nil
        trustedSenders = []
        allowsRules = false
        usesSignature = false
        signature = ""
    }
}
