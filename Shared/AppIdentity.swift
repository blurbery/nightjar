import Foundation

/// The app and its notification extension share the display name set in project.yml.
enum AppIdentity {
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? ProcessInfo.processInfo.processName
}
