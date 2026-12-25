import Foundation
import SailAPI
import SailPhoneSession
import SailSession
import Synchronization
@testable import SailPhoneSessionDemo

/// The demo server's wire with a switch that fails what a person writes, so a refused or lost post can be seen and sent again.
final class Flaky: Transport {
    private let server: DemoServer
    private let failing = Mutex(false)

    init(_ server: DemoServer) {
        self.server = server
    }

    func fail(_ fails: Bool) {
        failing.withLock { $0 = fails }
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        if failing.withLock({ $0 }), request.method == .post, !request.path.hasSuffix(":read") { throw .unreachable("the network is down") }
        return try await server.send(request)
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await server.open(request)
    }
}

@MainActor
enum Support {
    static let goldens = DemoGoldens(
        root: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "SailKit/Tests/Goldens")
    )

    /// A started session on the demo wire, its person read.
    static func session(flaky: Flaky? = nil) async -> (PhoneSession, Flaky) {
        let wire = flaky ?? Flaky(DemoServer(goldens: goldens))
        let store = SessionStore(client: SailClient(transport: wire, token: "demo"))
        // Drafts kept apart from the app's and from every other test's.
        let session = PhoneSession(store: store, drafts: SessionDrafts(defaults: defaults()) { store.me.map { $0.server.id + "." + $0.person.id } })
        session.start()
        _ = await eventually { session.store.me != nil }
        return (session, wire)
    }

    /// A defaults of its own, so nothing is shared between tests or with the app.
    static func defaults() -> UserDefaults {
        let name = "SailPhoneChannelsTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    static func eventually(_ seconds: Double = 10, _ condition: @MainActor () -> Bool) async -> Bool {
        // Counted in turns of 10 ms, not on the wall clock: a process held up (a simulator's font service has stalled a hosted run for
        // minutes) spends none of the wait, so what is waited for still gets its turns once the process runs again.
        for _ in 0 ..< Int(seconds * 100) {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    static let ship = "00000000-0000-7000-8000-000000000701"
    static let release = "00000000-0000-7000-8000-000000000702"
    static let app = "00000000-0000-7000-8000-000000000001"
}
