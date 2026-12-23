import CryptoKit
import Foundation
import Security

extension Data {
    var base64URL: String { base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }

    init?(base64URL text: String) {
        let base = text.replacing("-", with: "+").replacing("_", with: "/").replacing("=", with: "")
        self.init(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4))
    }
}

extension String {
    /// Stands for an account where its address mustn't be written. The same however the address is capitalised.
    var accountID: String { Data(SHA256.hash(data: Data(lowercased().utf8))).base64URL }
    func isSameAccount(as other: String) -> Bool { lowercased() == other.lowercased() }
}

/// Named pieces of data. Tests use memory instead of the Keychain.
struct SecretItems: Sendable {
    /// Oldest first, or nil if they can't be read.
    var all: @Sendable () -> [(name: String, data: Data)]?
    /// Adds one or changes it. If that fails, what was there stays.
    var set: @Sendable (String, Data) -> Bool
    var remove: @Sendable (String) -> Bool

    /// The sign-ins, which only the app itself can read.
    static let keychain = keychain("io.github.blurbery.opalmail.google")
    /// `group` lets the part of the app that writes notifications read them too.
    static func keychain(_ service: String, group: String? = nil) -> SecretItems {
        let keychain = Keychain(service: service, group: group)
        return SecretItems(all: keychain.all, set: keychain.set, remove: keychain.remove)
    }
}

private struct Keychain: Sendable {
    let service: String, group: String?

    private var base: [CFString: Any] {
        var base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service]
        if let group { base[kSecAttrAccessGroup] = group }
        return base
    }
    private func query(_ name: String, _ more: [CFString: Any] = [:]) -> CFDictionary { base.merging([kSecAttrAccount: name]) { a, _ in a }.merging(more) { a, _ in a } as CFDictionary }

    @Sendable func all() -> [(name: String, data: Data)]? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(base.merging([kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true, kSecReturnData: true]) { a, _ in a } as CFDictionary, &found)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = found as? [[String: Any]] else { return nil }
        func date(_ item: [String: Any]) -> Date { item[kSecAttrCreationDate as String] as? Date ?? .distantPast }
        return items.sorted { date($0) < date($1) }.compactMap { item in
            guard let name = item[kSecAttrAccount as String] as? String, let data = item[kSecValueData as String] as? Data else { return nil }
            return (name, data)
        }
    }

    /// Changes an item where it is, because deleting it first could lose it.
    @Sendable func set(_ name: String, _ data: Data) -> Bool {
        let values: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query(name), values as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound && SecItemAdd(query(name, values), nil) == errSecSuccess
    }

    @Sendable func remove(_ name: String) -> Bool { [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query(name))) }
}
