import Foundation
import SailAPI
import SailPhoneSession
import SailPhoneShell
import Testing
@testable import SailPhoneTerminals
import SailPhoneTerminalsDemo

/// The Terminals' demo: its script answers the real store's routes from the recorded wire, and the launch arguments ask for it.
@MainActor
@Suite struct DemoTests {
    static let goldens = DemoGoldens(root: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "SailKit/Tests/Goldens"))

    static func list(_ mode: TerminalsScript.Mode) async throws -> Terminals {
        let server = DemoServer(goldens: goldens, scripts: [TerminalsScript(mode: mode)])
        return try await SailClient(transport: server, token: "t").send(.terminals)
    }

    @Test func theDemoListsTwoComputersFromTheRecordedAttentionListing() async throws {
        let listed = try await Self.list(.two)
        #expect(listed.terminals.count == 2)
        #expect(listed.terminals[0].sessions.compactMap(\.attention).count == 3)
        #expect(listed.terminals[1].sessions.map(\.name) == ["bill-app-claude", "bill-app-shell"])
    }

    @Test func theOtherLaunchStatesAreTheRecordedEmptyListAndRefusal() async throws {
        #expect(try await Self.list(.empty).terminals.isEmpty)
        #expect(try await Self.list(.one).terminals.count == 1)
        do {
            _ = try await Self.list(.failed)
            Issue.record("expected the refusal")
        } catch {
            #expect("\(error)".contains("acts for no person") || "\(error)".contains("forbidden"))
        }
    }

    @Test func aTicketAndATitleAreAnsweredForTheSessionAsked() async throws {
        let server = DemoServer(goldens: Self.goldens, scripts: [TerminalsScript(mode: .two)])
        let client = SailClient(transport: server, token: "t")
        let ticket = try await client.send(try .threadTerminalTicket("t1", session: "bill-app-shell"))
        #expect(ticket.session == "bill-app-shell" && ticket.start == .attach)
        let opened = try await client.send(try .threadTerminalTicket("t1", open: true))
        #expect(opened.start == .open)
        let titled = try await client.send(try .titleSession("bill-app-shell", thread: "t1", title: "Deploys"))
        #expect(titled == SessionTitled(session: "bill-app-shell", title: "Deploys"))
    }

    @Test func theLaunchArgumentsChooseTheState() {
        #expect(TerminalsScript(arguments: ["-fake"]).mode == .two)
        #expect(TerminalsScript(arguments: ["-fake", "-terminals-empty"]).mode == .empty)
        #expect(TerminalsScript(arguments: ["-terminals-failed"]).mode == .failed)
        #expect(TerminalsScript(arguments: ["-terminals-loading"]).mode == .loading)
        #expect(TerminalsScript(arguments: ["-terminals-one"]).mode == .one)
    }

    @Test func aTerminalPlaceOpensTerminalsAndTheShellHoldsTheCount() {
        #expect(PhoneLaunch(arguments: ["-fake", "-place", "terminal:app-shell"]).place == .destination(.terminals))
        let shell = PhoneShellModel()
        shell.setTerminalsNeedYou(3)
        #expect(shell.terminalsNeedYou == 3)
        shell.setTerminalsNeedYou(-1)
        #expect(shell.terminalsNeedYou == 0)
        shell.setTerminalsNeedYou(2)
        shell.signOut()
        #expect(shell.terminalsNeedYou == 0)
    }
}
