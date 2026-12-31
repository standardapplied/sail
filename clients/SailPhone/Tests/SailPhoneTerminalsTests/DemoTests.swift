import Foundation
import SailAPI
import SailPhoneSession
import SailPhoneShell
import Testing
@testable import SailPhoneTerminals
import SailPhoneTerminalsDemo
@testable import SailPhoneSessionDemo

/// The Terminals' demo: its script answers the real store's routes from the recorded wire, and the launch arguments ask for it.
@MainActor
@Suite struct DemoTests {
    static let goldens = DemoGoldens(root: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "SailKit/Tests/Goldens"))

    static func list(_ mode: TerminalsScript.Mode) async throws -> Terminals {
        let server = DemoServer(goldens: goldens, scripts: [TerminalsScript(mode: mode)])
        return try await SailClient(transport: server, token: "t").send(.terminals)
    }

    @Test func theDemoListsASandboxInEveryStateFromTheRecordedListings() async throws {
        let listed = try await Self.list(.every)
        #expect(listed.terminals.map(\.computer.state) == [.known(.running), .known(.stopped), .known(.running), .known(.starting), .known(.stopped)])
        #expect(listed.terminals.map(\.kept) == [true, true, false, false, false])
        #expect(listed.terminals[0].sessions.compactMap(\.attention).count == 3)
        #expect(listed.terminals[2].sessions.map(\.name) == ["bill-app-claude", "bill-app-shell"])
    }

    @Test func aStartAndAWorkspaceMadeAreHeldInTheDemosList() async throws {
        let client = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [TerminalsScript(mode: .every, write: .starting)]), token: "t")
        _ = try await client.send(.terminals)
        let started = try await client.send(try .startComputer(DemoThreads.Known.launchChecklist))
        #expect(started.computer.state == .known(.starting) && started.threadID == DemoThreads.Known.launchChecklist)
        let made = try await client.send(try .startThread(
            channel: DemoCompany.recordedChannel, clientID: ClientID(), title: "Billing", text: "Billing", visibility: .restricted, noAgent: true,
            sandbox: NewThreadSandbox(kept: true)
        ))
        let listed = try await client.send(.terminals).terminals
        #expect(listed.count == 6 && listed.first?.threadID == made.id && listed.first?.kept == true && listed.first?.title == "Billing")
        #expect(listed.last?.computer.state == .known(.starting))
    }

    @Test func aWorkspaceMadeIsOfTheTemplateAndOnTheMachinePicked() async throws {
        let client = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [TerminalsScript(mode: .every, write: .starting)]), token: "t")
        _ = try await client.send(.terminals)
        _ = try await client.send(try .startThread(
            channel: DemoCompany.recordedChannel, clientID: ClientID(), title: "Billing", text: "Billing", visibility: .restricted, noAgent: true,
            sandbox: NewThreadSandbox(kept: true, template: "data", runner: "run_demo_1")
        ))
        let made = try #require(try await client.send(.terminals).terminals.first)
        #expect(made.title == "Billing" && made.templateName == "data" && made.runnerID == "run_demo_1" && made.runnerName == "cloud-eu-1")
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
        let server = DemoServer(goldens: Self.goldens, scripts: [TerminalsScript(mode: .every)])
        let client = SailClient(transport: server, token: "t")
        let ticket = try await client.send(try .threadTerminalTicket("t1", session: "bill-app-shell"))
        #expect(ticket.session == "bill-app-shell" && ticket.start == .attach)
        let opened = try await client.send(try .threadTerminalTicket("t1", open: true))
        #expect(opened.start == .open)
        let titled = try await client.send(try .titleSession("bill-app-shell", thread: "t1", title: "Deploys"))
        #expect(titled == SessionTitled(session: "bill-app-shell", title: "Deploys"))
    }

    @Test func theLaunchArgumentsChooseTheState() {
        #expect(TerminalsScript(arguments: ["-fake"]).mode == .every)
        #expect(TerminalsScript(arguments: ["-fake", "-terminals-empty"]).mode == .empty)
        #expect(TerminalsScript(arguments: ["-terminals-failed"]).mode == .failed)
        #expect(TerminalsScript(arguments: ["-terminals-loading"]).mode == .loading)
        #expect(TerminalsScript(arguments: ["-terminals-one"]).mode == .one)
    }

    @Test func aTerminalPlaceOpensTerminalsAndTheShellHoldsTheCount() {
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
