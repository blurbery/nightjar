import Foundation
import Observation

enum Appearance: String, CaseIterable {
    case device, light, dark
    var title: String { switch self { case .device: "Match device"; case .light: "Light"; case .dark: "Dark" } }
}

enum ImageLoading: String, CaseIterable {
    case ask, always
    var title: String { switch self { case .ask: "Ask each time"; case .always: "Always" } }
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

    /// The first button is what a full swipe does. Delete sits beside Archive, so it takes a tap of its own there.
    fileprivate var buttons: [SwipeAction] { switch self { case .nothing: []; case .archive: [.archive, .delete]; default: [self] } }
}

/// Things that aren't obvious from the screen. Each is said until it has been done once, or closed.
enum Tip: String, CaseIterable {
    case select, sender
    var text: String {
        switch self {
        case .select: "Press and hold an email to select it."
        case .sender: "Tap the circle to see who it's from, and where their email goes."
        }
    }
}

/// What the person has chosen in Settings. Kept on this device, and never holds anything from an email.
///
/// Anything missing or not understood counts as the usual choice, so a setting from another version can't break the app.
@MainActor @Observable
final class AppSettings {
    var appearance: Appearance { didSet { save(appearance.rawValue, "appearance") } }
    /// How much of each email the list shows under its subject: none, 1 or 2 lines.
    var previewLines: Int { didSet { save(previewLines, "previewLines") } }
    var swipeLeft: SwipeAction { didSet { save(swipeLeft.rawValue, "swipeLeft") } }
    var swipeRight: SwipeAction { didSet { save(swipeRight.rawValue, "swipeRight") } }
    var images: ImageLoading { didSet { save(images.rawValue, "images") } }
    /// Being tried out, so it is off until it is asked for.
    var darkensEmails: Bool { didSet { save(darkensEmails, "darkensEmails") } }
    var marksReadWhenOpened: Bool { didSet { save(marksReadWhenOpened, "marksReadWhenOpened") } }
    /// Beside the list, and by itself, as on a closed Duo.
    var afterMoving: AfterMoving { didSet { save(afterMoving.rawValue, "afterMoving") } }
    var afterMovingAlone: AfterMoving { didSet { save(afterMovingAlone.rawValue, "afterMovingAlone") } }
    var usesSignature: Bool { didSet { save(usesSignature, "usesSignature") } }
    var signature: String { didSet { save(signature.isEmpty ? nil : signature, "signature") } }

    /// Google allowed sender rules, so signing in to the same account again asks for them too.
    var allowsRules: Bool { didSet { save(allowsRules, "allowsRules") } }

    private(set) var doneTips: Set<Tip> { didSet { save(doneTips.map(\.rawValue).sorted(), "doneTips") } }
    func finish(_ tip: Tip) { if !doneTips.contains(tip) { doneTips.insert(tip) } }

    private let defaults: UserDefaults?

    /// Without `defaults`, nothing is saved. Tests rely on that, because they run inside the real app.
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        func saved<Value>(_ key: String) -> Value? { defaults?.object(forKey: Self.prefix + key) as? Value }
        func choice<Value: RawRepresentable<String>>(_ key: String) -> Value? {
            guard let text: String = saved(key) else { return nil }
            return Value(rawValue: text)
        }
        func swipe(_ key: String) -> SwipeAction? { choice(key).flatMap { SwipeAction.choices.contains($0) ? $0 : nil } }
        appearance = choice("appearance") ?? .device
        previewLines = saved("previewLines").flatMap { (0...2).contains($0) ? $0 : nil } ?? 1
        swipeLeft = swipe("swipeLeft") ?? .archive
        swipeRight = swipe("swipeRight") ?? .read
        images = choice("images") ?? .ask
        darkensEmails = saved("darkensEmails") ?? false
        marksReadWhenOpened = saved("marksReadWhenOpened") ?? true
        afterMoving = choice("afterMoving") ?? .next
        afterMovingAlone = choice("afterMovingAlone") ?? .list
        usesSignature = saved("usesSignature") ?? false
        signature = saved("signature") ?? ""
        allowsRules = saved("allowsRules") ?? false
        doneTips = Set((saved("doneTips") as [String]? ?? []).compactMap(Tip.init))
    }

    /// The same choices, without anything personal, and never saved.
    func forSample() -> AppSettings {
        let copy = AppSettings()
        (copy.appearance, copy.previewLines, copy.swipeLeft, copy.swipeRight) = (appearance, previewLines, swipeLeft, swipeRight)
        (copy.images, copy.marksReadWhenOpened, copy.afterMoving, copy.afterMovingAlone) = (images, marksReadWhenOpened, afterMoving, afterMovingAlone)
        copy.darkensEmails = darkensEmails
        copy.doneTips = doneTips
        return copy
    }

    private static let prefix = "settings."
    private func save(_ value: Any?, _ key: String) { defaults?.set(value, forKey: Self.prefix + key) }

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
        allowsRules = false
        usesSignature = false
        signature = ""
    }
}
