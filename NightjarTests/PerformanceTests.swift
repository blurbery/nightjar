import Foundation
import Testing
@testable import Nightjar

/// Measures how quickly the app responds. Off by default, because times depend on the machine.
/// To run: `TEST_RUNNER_NIGHTJAR_MEASURE=1 xcodebuild test -scheme Nightjar -only-testing:NightjarTests/PerformanceTests …`
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["NIGHTJAR_MEASURE"] == "1"))
@MainActor
struct PerformanceTests {
    private func report(_ name: String, _ value: String) { print("MEASURED | \(name) | \(value)") }
    private func milliseconds(_ duration: Duration) -> String { String(format: "%.1f ms", Double(duration.components.attoseconds) / 1e15 + Double(duration.components.seconds) * 1000) }

    /// A Gmail mailbox where every request takes 150 ms, like a fair mobile connection.
    private func gmail() -> GmailService {
        let config = GoogleConfig(clientID: "123-abc.apps.googleusercontent.com")!, me = SavedSignIn(refreshToken: "r", address: "me@example.com")
        @Sendable func slow(_ body: String) -> FakeServer.Reply { .init(body: body, delay: 0.15) }
        let session = FakeServer.session { call in
            let path = call.url.path()
            if path == "/token" { return .init(body: "{\"access_token\":\"a\",\"expires_in\":3600}") }
            if path.hasSuffix("/profile") { return slow("{\"emailAddress\":\"me@example.com\"}") }
            if path.hasSuffix("/labels") { return slow("{\"labels\":[{\"id\":\"L\",\"name\":\"Home\",\"type\":\"user\"}]}") }
            if path.hasSuffix("/threads") { return slow("{\"threads\":[\((0..<25).map { "{\"id\":\"t\($0)\",\"historyId\":\"1\"}" }.joined(separator: ","))]}") }
            if path.hasSuffix("/messages"), call.url.query()?.contains("maxResults=40") == true { return slow("{\"messages\":[\((0..<25).map { "{\"id\":\"mt\($0)\",\"threadId\":\"t\($0)\"}" }.joined(separator: ","))]}") }
            if path.contains("/threads/") {
                let id = call.url.lastPathComponent
                return slow("{\"id\":\"\(id)\",\"messages\":[{\"id\":\"m\(id)\",\"labelIds\":[\"INBOX\",\"UNREAD\",\"CATEGORY_PERSONAL\"],\"internalDate\":\"1797894000000\",\"payload\":{\"mimeType\":\"text/plain\",\"body\":{\"data\":\"SGk\"},\"headers\":[{\"name\":\"From\",\"value\":\"A <a@example.com>\"}]}}]}")
            }
            return slow("{\"messages\":[{\"id\":\"mt0\"}]}")
        }
        return GmailService(auth: GoogleAuth(config: config, saved: me, storage: MemoryStorage().storage, session: session), session: session)
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<10_000 where !condition() { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(condition())
    }

    @Test func openingTheAppAndSwitchingViews() async throws {
        let store = MailStore(service: gmail()), clock = ContinuousClock()
        var start = clock.now
        let opening = Task { await store.start() }
        await wait { !store.threads.isEmpty }
        report("First emails after opening", milliseconds(clock.now - start))
        await wait { store.threads.count == 25 }
        report("All 25 emails after opening", milliseconds(clock.now - start))
        await opening.value
        store.show(.social)
        await store.settle()
        start = clock.now
        store.show(.primary)
        await wait { !store.threads.isEmpty }
        report("Emails after going back to a view", milliseconds(clock.now - start))
        await store.settle()
        let before = FakeServer.calls.count
        store.open(store.threads[0])
        await store.settle()
        report("Requests to read one unread email", "\(FakeServer.calls.count - before)")
        store.stop()
    }

    @Test(arguments: [250, 1000]) func workOnTheMainThread(loaded: Int) async {
        let threads = (0..<loaded).map { thread in
            MailThread(id: "t\(thread)", sender: "Sender \(thread)", subject: "S", snippet: "", date: .now,
                       messages: (0..<4).map { MessageRef(id: "\(thread)-\($0)", labels: ["INBOX", "CATEGORY_PERSONAL", "UNREAD"]) })
        }
        let service = ControlledService(threads), store = MailStore(service: service), clock = ContinuousClock()
        await service.page(size: loaded, error: nil)
        await store.start()
        await store.settle()
        var total = Duration.zero
        for index in 0..<20 {
            let target = store.threads[index]
            total += clock.measure { store.archive([target]) }
        }
        report("Archive one of \(store.threads.count + 20) loaded, main thread", milliseconds(total / 20))
        await store.settle()
        store.stop()
    }
}
