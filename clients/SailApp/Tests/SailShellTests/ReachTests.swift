import AppKit
@testable import SailShell
import Testing

/// When the Mac may reach its runners again: every terminal is asked to prove its connection then, so a report that changed
/// nothing asks nothing (the owner's terminals blanking at random, 22 Dec, came on reports of the same path).
@MainActor @Suite struct ReachTests {
    /// A `Reach` on centres of its own and no network, and how many times it said the Mac reaches again.
    @MainActor final class Bench {
        let wakes = NotificationCenter()
        let unlocks = NotificationCenter()
        private(set) var count = 0
        private(set) var reach: Reach?

        init() {
            reach = Reach(center: wakes, unlocks: unlocks, network: nil) { [unowned self] in count += 1 }
        }
    }

    static let wifi = Reach.Route(reaches: true, interfaces: ["wifi en0"], gateways: ["192.168.1.1:0"])

    @Test func theFirstReportSaysWhereTheNetworkStandsAndTheSameRouteAgainIsNoChange() throws {
        let bench = Bench()
        let reach = try #require(bench.reach)
        reach.heard(Self.wifi)
        reach.heard(Self.wifi)
        reach.heard(Reach.Route(reaches: true, interfaces: ["wifi en0"], gateways: ["192.168.1.1:0"]))
        #expect(bench.count == 0)
    }

    @Test func comingBackFromNoRouteIsSaidOnce() throws {
        let bench = Bench()
        let reach = try #require(bench.reach)
        reach.heard(Self.wifi)
        reach.heard(Reach.Route(reaches: false))
        reach.heard(Reach.Route(reaches: false, interfaces: ["wifi en0"]))
        #expect(bench.count == 0, "losing the network reaches nothing")
        reach.heard(Self.wifi)
        reach.heard(Self.wifi)
        #expect(bench.count == 1)
    }

    @Test func anotherInterfaceOrGatewayIsAChange() throws {
        let bench = Bench()
        let reach = try #require(bench.reach)
        reach.heard(Self.wifi)
        reach.heard(Reach.Route(reaches: true, interfaces: ["wifi en0", "other utun4"], gateways: ["192.168.1.1:0"]))
        #expect(bench.count == 1, "an interface came")
        reach.heard(Reach.Route(reaches: true, interfaces: ["other utun4", "wifi en0"], gateways: ["192.168.1.1:0"]))
        #expect(bench.count == 1, "the same interfaces in another order")
        reach.heard(Reach.Route(reaches: true, interfaces: ["wifi en0", "other utun4"], gateways: ["10.0.0.1:0"]))
        #expect(bench.count == 2, "another gateway")
        reach.heard(Self.wifi)
        #expect(bench.count == 3, "an interface went")
    }

    @Test func aWakeAndAnUnlockAreEachSaid() throws {
        let bench = Bench()
        _ = try #require(bench.reach)
        bench.wakes.post(name: NSWorkspace.didWakeNotification, object: nil)
        bench.unlocks.post(name: Reach.unlocked, object: nil)
        #expect(bench.count == 2)
    }
}
