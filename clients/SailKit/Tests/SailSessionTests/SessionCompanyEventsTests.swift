import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// What the stream tells of the company and of lists the store does not hold: the server's new name and logo replace the person's
/// (`server.changed`, WIRE.md 4n), and a terminal session, a foundation, a runner or a person changed is said as what it touched, for
/// the screen that lists it to read it again (`terminal.sessions.changed`, `foundations.changed`, `runner.changed`, `person.changed`;
/// 4n, 4p, 4o).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionCompanyEventsTests {
    @Test func theCompanysNewNameAndLogoReplaceThePersonsServer() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let before = try #require(bench.store.me)
        stream.write(try Wire.frame("server-changed", id: 3))
        await bench.until { bench.store.me?.server.name == "Standard Applied" }
        #expect(bench.said.last == .me && bench.store.me?.server == Me.Server(id: serverID, name: "Standard Applied"))
        #expect(bench.store.me?.channels == before.channels && bench.store.me?.inboxOpen == before.inboxOpen)
        stream.write(try Wire.frame("server-changed", id: 4) { frame in
            frame["object"] = ["server": ["id": serverID, "name": "Stead", "logo": ["url": "/v1/server/logo", "etag": "e2"]]]
        })
        await bench.until { bench.store.me?.server.logo?.etag == "e2" }
        #expect(bench.store.me?.server.name == "Stead")
    }

    /// A `server.changed` at or below the cursor the person was read at is what that read holds already.
    @Test func aServerChangeTheReadHoldsAlreadyIsNotApplied() async throws {
        let bench = Bench()
        let stream = try await bench.launch(at: 5)
        stream.write(try Wire.frame("server-changed", id: 5))
        stream.write(try Wire.frame("channel-changed", id: 6) { $0["object"] = ["id": channelID, "name": "marker", "agents_paused": false] })
        await bench.until { bench.store.cursor == Cursor(6) }
        #expect(bench.store.me?.server.name == nil)
    }

    @Test func eachListTheStoreDoesNotHoldIsSaidChangedByItsEvent() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let told: [(kind: String?, frame: String, said: SessionStore.Changed)] = [
            (nil, "terminal-sessions-changed", .terminals), ("routine", "foundations-changed", .routines), ("skill", "foundations-changed", .skills),
            ("integration", "foundations-changed", .integrations), (nil, "runner-changed", .runners), (nil, "person-changed", .people),
        ]
        for (index, told) in told.enumerated() {
            let (kind, frame, said, event) = (told.kind, told.frame, told.said, 10 + index)
            let bytes = if frame == "terminal-sessions-changed" {
                try Wire.frame(frame, id: event)
            } else {
                try Wire.frame("server-changed", id: event) { data in
                    data["type"] = frame.replacingOccurrences(of: "-", with: ".")
                    let person: [String: Any] = ["person": ["id": "fde_9", "name": "Dee", "handle": "dee", "role": "member", "active": false]]
                    data["object"] = kind.map { ["kind": $0, "id": "f\(event)"] } ?? (frame == "runner-changed" ? ["runner": ["id": "r1", "name": "cloud-eu-1"]] : person)
                }
            }
            stream.write(bytes)
            await bench.until { bench.store.cursor == Cursor(event) }
            #expect(bench.said.last == said, "\(frame) \(kind ?? "")")
        }
        stream.write(try Wire.frame("server-changed", id: 20) { $0["type"] = "foundations.changed"; $0["object"] = ["kind": "portal", "id": "p1"] })
        await bench.until { bench.store.cursor == Cursor(20) }
        #expect(bench.said.last == [], "a kind this app does not know touches nothing")
    }
}
