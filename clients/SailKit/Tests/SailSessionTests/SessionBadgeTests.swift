import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The count an app's icon shows (WIRE.md 4zd): the server's `badge_count`, told by a read of the person and by `badge.changed`, and kept
/// true by the cursor each is told at.
@MainActor
@Suite struct SessionBadgeTests {
    /// The recorded read of the person with a badge count (`wire-next/me-badge-count.json`): 2, of 1 in the inbox and 1 in a terminal.
    private func recordedMe() throws -> Me {
        try SailJSON.decode(Me.self, from: try Exchange("me-badge-count", in: "wire-next").body, route: "GET /v1/me")
    }

    @Test func aReadOfThePersonCarriesItsBadgeCountWhenTheServerSentOne() throws {
        let me = try recordedMe()
        #expect(me.badgeCount == 2 && me.inboxNeedsYou == 1)
    }

    @Test func theIconShowsTheServersCountAndTheInboxCountStaysItsOwn() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.hold(try recordedMe(), at: Cursor(5))
        #expect(bench.store.appBadge == 2 && bench.store.me?.inboxNeedsYou == 1)
    }

    /// A server leaves the count out at zero, where the inbox is zero too, and an older server always: the icon shows the inbox's.
    @Test func aReadWithNoBadgeCountFallsBackToWhatNeedsThePersonInTheInbox() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let me = try recordedMe()
        bench.store.hold(Me(person: me.person, server: me.server, channels: me.channels, inboxOpen: 3, inboxNeedsYou: 3), at: Cursor(5))
        #expect(bench.store.appBadge == 3)
        bench.store.hold(Me(person: me.person, server: me.server, channels: me.channels, inboxOpen: 0), at: Cursor(6))
        #expect(bench.store.appBadge == 0)
    }

    @Test func aBadgeChangedSetsTheIconsCountAndWhatNeedsThePersonInTheInbox() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        stream.write(try Wire.frame("badge-changed", in: "wire-next", id: 7))
        await bench.until { bench.store.cursor == Cursor(7) }
        #expect(bench.store.appBadge == 2 && bench.store.me?.inboxNeedsYou == 1 && bench.said.last == .me)
        stream.write(try Wire.frame("badge-changed", in: "wire-next", id: 8) { frame in
            frame["object"] = ["badge_count": 0, "inbox_needs_you": 0, "terminals_attention": 0]
        })
        await bench.until { bench.store.cursor == Cursor(8) }
        #expect(bench.store.appBadge == 0 && bench.store.me?.inboxNeedsYou == 0 && bench.desk.asked.count == 0)
    }

    @Test func aReadOlderThanABadgeChangedDoesNotTakeItsCountBack() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        stream.write(try Wire.frame("badge-changed", in: "wire-next", id: 30))
        await bench.until { bench.store.cursor == Cursor(30) }
        let me = try recordedMe()
        bench.store.hold(Me(person: me.person, server: me.server, channels: me.channels, inboxOpen: 0, inboxNeedsYou: 0, badgeCount: 5), at: Cursor(20))
        #expect(bench.store.appBadge == 2 && bench.store.me?.inboxNeedsYou == 1)
        bench.store.hold(Me(person: me.person, server: me.server, channels: me.channels, inboxOpen: 0, inboxNeedsYou: 0, badgeCount: 5), at: Cursor(40))
        #expect(bench.store.appBadge == 5)
    }
}
