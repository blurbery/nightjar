import UIKit

/// Asks iOS for a little longer after the app leaves the screen, usually about half a minute, to finish what is on its way.
@MainActor
enum ExtraTime {
    static func finish(_ work: @escaping @MainActor () async -> Void) {
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
        let task = Task {
            await work()
            end()
        }
        id = UIApplication.shared.beginBackgroundTask {
            MainActor.assumeIsolated {
                task.cancel()
                end()
            }
        }
    }
}
