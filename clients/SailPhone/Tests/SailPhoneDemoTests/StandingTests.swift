import Foundation
import Observation
import SailAPI
import SailPanels
import SailPhoneSession
import SailPhoneSessionDemo
import SailPhoneTerminalsDemo
import Synchronization
import Testing
@testable import SailPhoneComposition
@testable import SailPhoneTerminals

/// What the person may do, as the composed app tells it to the Terminals: their sign-in's word, and read again by a page that drew
/// before a check answered.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct StandingTests {
    private static let goldens = DemoGoldens(root: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "SailKit/Tests/Goldens"))

    /// The server refuses who the person is until the test has it answer.
    private final class Starting: DemoScript {
        let up = Mutex(false)

        func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
            up.withLock { $0 } ? nil : await UnreadStanding().answer(request, goldens: goldens)
        }
    }

    private static func composed(_ scripts: [any DemoScript]) -> PhoneComposition {
        PhoneComposition(
            environment: .demo(goldens: goldens, scripts: scripts, suite: "sh.standardapplied.sail.demo.test.\(UUID().uuidString)").environment,
            terminalLinks: { _ in DemoTerminalLinks() }
        )
    }

    @Test func theTerminalsOfferWhatTheSignInSaysThePersonMayDo() async {
        let composition = Self.composed([])
        #expect(!composition.terminals.createsWorkspaces, "no one is known yet")
        await composition.app.launchApp()
        #expect(composition.terminals.list.standing().writes && composition.terminals.createsWorkspaces)
    }

    @Test func aPageDrawnWhileTheStandingIsUnreadIsDrawnAgainOnceItIsRead() async {
        let server = Starting()
        let composition = Self.composed([server])
        await composition.app.launchApp()
        let hub = composition.terminals
        let redrawn = Mutex(false)
        let drawn = withObservationTracking { (hub.createsWorkspaces, hub.standingUnread) } onChange: { redrawn.withLock { $0 = true } }
        #expect(!drawn.0 && drawn.1?.hasPrefix("Sail can’t check what you may change. ") == true)
        server.up.withLock { $0 = true }
        await composition.app.flow.refresh()
        #expect(redrawn.withLock { $0 } && hub.createsWorkspaces && hub.standingUnread == nil)
    }
}
