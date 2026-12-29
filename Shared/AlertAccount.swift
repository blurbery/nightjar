import Foundation

/// An account that has notifications on, with what is needed to ask Gmail what is new while the app is closed. Only the app
/// writes it.
struct AlertAccount: Codable, Equatable, Sendable {
    let address: String
    /// The app's own sign-in for this account, copied, so there is no second one to agree to.
    var refreshToken: String
    /// Lets this device, and no other, change its place at the relay.
    let secret: String
    /// Categories whose tabs are turned off in Gmail, which puts their email in Primary.
    var folded: Set<String> = []

    var id: String { address.accountID }
}

/// How far notifications have got in an account. After the start, only whoever is looking for new email writes it.
struct AlertProgress: Codable, Equatable, Sendable {
    /// Gmail's number for the last change that has been looked at.
    var history: String
    /// The latest emails that were shown, so none is shown twice.
    var shown: [String] = []
}

/// How things stand with Google. Kept apart from the progress, because the app and the notification part both write it, and
/// neither may undo the other's progress.
struct AlertStanding: Codable, Equatable, Sendable {
    /// When Gmail was last asked to say if something changes. It forgets after a week.
    var watched = Date.distantPast
    /// Stands for the sign-in that Google ended, once the person has been told. A new sign-in isn't it.
    var ended: String?
}

/// Kept in the Keychain, where the app and the part of it that writes notifications can both read it, and nothing else can.
struct AlertStorage: Sendable {
    let items: SecretItems

    /// Nil in a build that isn't signed for it.
    static let keychain: AlertStorage? = {
        func setting(_ name: String) -> String? { (Bundle.main.object(forInfoDictionaryKey: name) as? String).flatMap { $0.isEmpty ? nil : $0 } }
        guard let prefix = setting("NightjarKeychainPrefix"), let group = setting("NightjarAlertGroup") else { return nil }
        return AlertStorage(items: .keychain("io.github.blurbery.opalmail.alerts", group: prefix + group))
    }()

    private func all<Value: Decodable>(_ kind: String) -> [Value]? {
        items.all()?.filter { $0.name.hasPrefix(kind + " ") }.compactMap { try? JSONDecoder().decode(Value.self, from: $0.data) }
    }
    private func save(_ value: some Encodable, _ name: String) -> Bool { (try? JSONEncoder().encode(value)).map { items.set(name, $0) } ?? false }

    /// Nil if they can't be read, such as before the device has first been unlocked.
    func accounts() -> [AlertAccount]? { all("account") }
    func account(_ id: String) -> AlertAccount? { accounts()?.first { $0.id == id } }
    func save(_ account: AlertAccount) -> Bool { save(account, "account " + account.id) }

    private func one<Value: Decodable>(_ name: String) -> Value? { items.all()?.first { $0.name == name }.flatMap { try? JSONDecoder().decode(Value.self, from: $0.data) } }
    func progress(_ id: String) -> AlertProgress? { one("progress " + id) }
    @discardableResult func save(_ progress: AlertProgress, of id: String) -> Bool { save(progress, "progress " + id) }

    func standing(_ id: String) -> AlertStanding { one("standing " + id) ?? AlertStanding() }
    func change(_ id: String, _ change: (inout AlertStanding) -> Void) {
        var standing = standing(id)
        change(&standing)
        _ = save(standing, "standing " + id)
    }

    /// The relay still has to be told that this device has gone, which needs a connection.
    struct Leaving: Codable, Equatable, Sendable { let account: String, secret: String }
    func leaving() -> [Leaving] { all("leaving") ?? [] }
    func leave(_ account: AlertAccount) { _ = save(Leaving(account: account.id, secret: account.secret), "leaving " + account.secret) }
    func hasLeft(_ leaving: Leaving) { _ = items.remove("leaving " + leaving.secret) }

    /// From here on nothing of the account is left but what the relay needs to forget it as well.
    func remove(_ account: AlertAccount) -> Bool {
        leave(account)
        // First, because the rest means nothing without it, and it mustn't be left without the rest.
        let isGone = items.remove("account " + account.id)
        for kind in ["progress ", "standing "] { _ = items.remove(kind + account.id) }
        return isGone
    }
}
