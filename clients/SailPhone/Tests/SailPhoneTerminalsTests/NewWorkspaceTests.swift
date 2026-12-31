import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailPhoneSession
@testable import SailPhoneSessionDemo
import SailPhoneShell
import SailSurface
import SailPhoneTerminalsDemo
import Testing
@testable import SailPhoneTerminals

/// The New workspace page over the demo's server: its fields, what is refused and where it is said, what leaving asks, and the workspace
/// made, whose page waits for its sandbox and becomes its first terminal.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct NewWorkspaceTests {
    private nonisolated static let made = "00000000-0000-7000-8000-000000000057"
    private static let terminal = CloudTerminalsModel.id(thread: made, session: "app-new")

    @MainActor
    private final class Rig {
        let server: DemoServer
        let session: PhoneSession
        let links = FakeLinks()
        let hub: TerminalsHub
        let shell: PhoneShellModel
        let feed: NewWorkspaceFeed
        let sandbox = Sandbox()
        var opened: [String] = []
        private var event = 3_000

        init(_ write: TerminalsScript.Write, foundations: DemoFoundations.Mode) {
            server = DemoServer(
                goldens: DemoTests.goldens, scripts: [sandbox, TerminalsScript(mode: .every, write: write), DemoChannelSetup(), DemoConnectors(mode: foundations)]
            )
            let client = SailClient(transport: server, token: "demo")
            session = PhoneSession(client: client)
            hub = TerminalsHub(links: links, reach: { Reach(handle: "sam", client: client) }, holds: Holds())
            hub.list.standing = { AgentsStanding(admin: false, writes: true) }
            shell = PhoneShellModel(phase: .signedIn(Me(person: .init(id: "p", name: "P"), server: .init(id: "s"), channels: [], inboxOpen: 0)))
            feed = NewWorkspaceFeed(session: session, hub: hub)
            feed.onTerminal = { [weak self] id in
                self?.opened.append(id)
                self?.shell.replace(.newWorkspace, with: .terminal(id))
            }
        }

        var model: NewWorkspaceModel { feed.model }

        /// The made workspace's sandbox was read once more than `count` times, and the answer had the turns it takes to land.
        func read(after count: Int) async {
            #expect(await Wait.until { sandbox.read > count })
            for _ in 0 ..< 50 { await Turns.one() }
        }

        /// The made workspace's sandbox stands as `state`, and the stream tells that it changed.
        func tells(_ state: String) async {
            sandbox.stands(state)
            event += 1
            let object = ["kind": "workspace", "since": "2026-11-27T09:00:00.000Z", "state": state]
            await server.emit(DemoServer.sse("change", id: event, [
                "type": "computer.changed", "thread_id": NewWorkspaceTests.made, "channel_id": DemoCompany.recordedChannel, "object": object, "schema_version": 1,
            ]))
        }
    }

    /// Whose sandbox reads as the test says, the rest the demo's: the made workspace's, and how many times it was started.
    private final class Sandbox: DemoScript, @unchecked Sendable {
        private let lock = NSLock()
        private var state = "starting", starts = 0, reads = 0

        func stands(_ state: String) { lock.withLock { self.state = state } }
        var started: Int { lock.withLock { starts } }
        var read: Int { lock.withLock { reads } }

        func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
            guard request.path.hasPrefix("/v1/threads/\(NewWorkspaceTests.made)/computer") else { return nil }
            if request.method == .post {
                lock.withLock { (state, starts) = ("starting", starts + 1) }
                return try? goldens.exchange("thread-computer-start").response
            }
            let state = lock.withLock {
                reads += 1
                return self.state
            }
            guard let recorded = try? goldens.exchange(state == "failed" ? "thread-computer-failed" : "thread-computer"), var body = try? recorded.object() else { return nil }
            body["state"] = state
            return try? recorded.with(body: body).response
        }
    }

    /// The form shown, its choices read.
    private static func shown(_ write: TerminalsScript.Write = .starting, foundations: DemoFoundations.Mode = .full) async throws -> Rig {
        let rig = Rig(write, foundations: foundations)
        rig.session.start()
        rig.hub.bind(rig.session)
        rig.shell.select(.newWorkspace)
        rig.feed.appear()
        try #require(await Wait.until { !rig.model.templates.isEmpty && rig.session.store.foundations.runners?.value != nil && rig.session.store.connection == .live })
        return rig
    }

    /// The form's Create pressed with a title, and answered.
    private static func created(_ rig: Rig) async throws -> WorkspaceTerminal {
        rig.model.title = "Billing service"
        await rig.model.create()?.value
        return try #require(rig.feed.terminal)
    }

    @Test func itsRowsAreTheChannelAndWhateverThereIsAChoiceOf() async throws {
        let rig = try await Self.shown()
        #expect(NewWorkspaceField.shown(rig.model) == [
            .init(pick: .channel, value: "# app"), .init(pick: .template, value: "The channel’s template"), .init(pick: .host, value: "Sail chooses"),
        ])
        (rig.model.template, rig.model.host) = ("data", "run_demo_1")
        #expect(NewWorkspaceField.shown(rig.model).map(\.value) == ["# app", "Data analysis", "cloud-eu-1"])
        rig.feed.close()
        let alone = try await Self.shown(foundations: .empty)
        #expect(NewWorkspaceField.shown(alone.model).map(\.pick) == [.channel, .template], "no machine to choose, no row")
        alone.feed.close()
    }

    @Test func createWaitsForATitle() async throws {
        let rig = try await Self.shown()
        #expect(!rig.model.creates && rig.model.create() == nil)
        rig.model.title = "Billing service"
        #expect(rig.model.creates)
        rig.feed.close()
    }

    @Test func aWorkspaceMadeWaitsForItsSandboxThenItsPageBecomesItsTerminal() async throws {
        let rig = try await Self.shown()
        rig.links.refuse = .refused(Refusal(code: .known(.conflict), message: "This thread's computer is starting.", action: nil))
        let terminal = try await Self.created(rig)
        await rig.read(after: 0)
        #expect(terminal.thread == Self.made && terminal.stage == .starting && rig.model.leaving == nil, "no ticket is asked, which the server refuses until it runs")
        #expect(NewWorkspaceScreen.life(terminal.stage) == .connecting)
        rig.links.refuse = nil
        await rig.tells("running")
        try #require(await Wait.until { !rig.opened.isEmpty })
        #expect(rig.opened == [Self.terminal] && rig.hub.entries[Self.terminal] == .held)
        #expect(rig.shell.path(of: .terminals) == [.terminal(Self.terminal)], "Back from it is the list")
        rig.feed.close()
    }

    @Test func aSandboxThatCannotStartIsSaidAndStartedOnceMore() async throws {
        let rig = try await Self.shown()
        let terminal = try await Self.created(rig)
        let why = "Incus could not clone the channel's template: the storage pool is full."
        await rig.tells("failed")
        #expect(await Wait.until { terminal.stage == .failed(why) })
        #expect(NewWorkspaceScreen.life(terminal.stage) == .failed(why) && rig.links.made.isEmpty)
        terminal.again()
        #expect(terminal.stage == .starting)
        #expect(await Wait.until { rig.sandbox.started == 1 })
        await rig.tells("running")
        #expect(await Wait.until { rig.opened == [Self.terminal] })
        rig.feed.close()
    }

    @Test func aTerminalWaitsWhileAnotherIsBeingStarted() async throws {
        let rig = try await Self.shown()
        let terminal = try await Self.created(rig)
        rig.links.gated = true
        rig.hub.startSession(in: Bench.thread)
        #expect(await Wait.until { rig.links.waits == 1 })
        let read = rig.sandbox.read
        await rig.tells("running")
        await rig.read(after: read)
        #expect(terminal.stage == .starting && rig.opened.isEmpty)
        rig.links.gated = false
        rig.links.answer(0, nil)
        #expect(await Wait.until { rig.hub.creating == nil })
        terminal.hubIsFree()
        #expect(await Wait.until { rig.opened == [Self.terminal] })
        rig.feed.close()
    }

    @Test func aTerminalThatCannotOpenSaysWhyOnItsPageAndTriesAgain() async throws {
        let rig = try await Self.shown()
        let terminal = try await Self.created(rig)
        rig.links.refuse = .refused(Refusal(code: .known(.conflict), message: "This thread's computer is starting.", action: nil))
        await rig.tells("running")
        #expect(await Wait.until { terminal.stage == .failed("This thread's computer is starting.") })
        #expect(rig.hub.creationFailure == nil, "said once, where it was asked")
        rig.links.refuse = nil
        terminal.again()
        #expect(await Wait.until { rig.opened == [Self.terminal] })
        rig.feed.close()
    }

    @Test func aRefusalOfTheWholeFormIsSaidOverItAndNothingIsOpened() async throws {
        let rig = try await Self.shown(.refused)
        rig.model.title = "Billing service"
        await rig.model.create()?.value
        #expect(rig.model.refusal?.said.hasPrefix("You have 4 computers running") == true && rig.model.refusals.isEmpty)
        #expect(rig.feed.terminal == nil && rig.model.creates && rig.shell.path(of: .terminals) == [.newWorkspace])
        rig.feed.close()
    }

    @Test func aRefusalOfAFieldIsSaidUnderItUntilItChanges() async throws {
        let rig = try await Self.shown()
        rig.model.title = String(repeating: "a", count: NewWorkspaceModel.longestTitle + 1)
        #expect(rig.model.create() == nil)
        #expect(rig.model.refusals[.title]?.said == "A title is at most 200 characters." && rig.model.refusal == nil)
        rig.model.title = "Billing service"
        #expect(rig.model.refusals.isEmpty)
        rig.feed.close()
    }

    @Test func leavingWithSomethingTypedIsAskedAndAFormGoneOpensNothing() async throws {
        let rig = try await Self.shown()
        #expect(rig.model.leaving == nil)
        rig.model.title = "Billing service"
        #expect(rig.model.leaving == .unsaved)
        let watcher = EditWatcher()
        watcher.page = .newWorkspace
        watcher.holds = { [model = rig.model] in model.leaving != nil }
        watcher.ask = { true }
        rig.shell.guardUnsaved(watcher)
        rig.shell.pop(.newWorkspace)
        #expect(rig.shell.path(of: .terminals) == [.newWorkspace], "it waits for the person's word")
        let creating = rig.model.create()
        rig.shell.releaseUnsaved(watcher)
        #expect(watcher.goOn() && rig.shell.path(of: .terminals).isEmpty)
        rig.feed.close()
        await creating?.value
        #expect(rig.feed.terminal == nil && rig.opened.isEmpty && rig.session.store.channelSetups.isEmpty)
    }
}
