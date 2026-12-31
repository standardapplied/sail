import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo
import SailPhoneShell
import SailSurface
import SailPhoneTerminalsDemo
import SwiftUI
import Synchronization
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
        let sandbox = Sandbox()
        private var event = 3_000

        init(_ write: TerminalsScript.Write, foundations: DemoFoundations.Mode) {
            server = DemoServer(
                goldens: DemoTests.goldens, scripts: [sandbox, Untold(script: TerminalsScript(mode: .every, write: write)), DemoChannelSetup(), DemoConnectors(mode: foundations)]
            )
            let client = SailClient(transport: Road(to: server, sandbox: sandbox), token: "demo")
            session = PhoneSession(client: client)
            hub = TerminalsHub(links: links, reach: { Reach(handle: "sam", client: client) }, holds: Holds())
            hub.list.standing = { AgentsStanding(admin: false, writes: true) }
            shell = PhoneShellModel(phase: .signedIn(Me(person: .init(id: "p", name: "P"), server: .init(id: "s"), channels: [], inboxOpen: 0)))
        }

        /// The page's feed, as the page takes it each time it is drawn.
        var feed: NewWorkspaceFeed { hub.workspaces.feed(for: session, hub: hub) }
        var model: NewWorkspaceModel { feed.model }
        /// What stands over the list.
        var path: [PhoneDestination] { shell.path(of: .terminals) }

        /// The page is gone and its feed let go, as Back does.
        func leaves() {
            hub.workspaces.held?.close()
        }

        /// The made workspace's sandbox stands as `state`, and the stream tells that it changed.
        func tells(_ state: String) async {
            sandbox.stands(state)
            await tells(of: NewWorkspaceTests.made, state)
        }

        /// The stream tells that the sandbox of `thread` changed.
        func tells(of thread: String, _ state: String) async {
            event += 1
            let object = ["kind": "workspace", "since": "2026-11-27T09:00:00.000Z", "state": state]
            await server.emit(DemoServer.sse("change", id: event, [
                "type": "computer.changed", "thread_id": thread, "channel_id": DemoCompany.recordedChannel, "object": object, "schema_version": 1,
            ]))
        }
    }

    /// The Terminals' script answering alone: what the stream tells of a sandbox, and when, is the test's.
    private struct Untold: DemoScript {
        let script: TerminalsScript

        func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
            await script.answer(request, goldens: goldens)
        }
    }

    /// The way to the demo's server, on which a read of the made workspace's sandbox may fail as the test says.
    private struct Road: Transport {
        let server: DemoServer
        let sandbox: Sandbox

        init(to server: DemoServer, sandbox: Sandbox) {
            (self.server, self.sandbox) = (server, sandbox)
        }

        func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
            if request.method == .get, Sandbox.isIts(request), let failure = sandbox.failure {
                sandbox.failed()
                throw failure
            }
            return try await server.send(request)
        }

        func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
            try await server.open(request)
        }
    }

    /// Whose sandbox reads as the test says, the rest the demo's: the made workspace's, how many times it was read, and each start of it,
    /// refused or held where the test says.
    private final class Sandbox: DemoScript {
        private struct Held {
            var state = "starting"
            var reads = 0
            var starts: [String] = []
            var failure: SailError?
            var refusal: String?
        }

        private let held = Mutex(Held())
        /// With `holds`, a start is answered as the test lets it.
        let holds = Mutex(false)
        let answers = WaitQueue<Bool>()

        func stands(_ state: String) { held.withLock { $0.state = state } }
        /// A read of it fails so, none where nil.
        func fails(_ failure: SailError?) { held.withLock { $0.failure = failure } }
        func failed() { held.withLock { $0.reads += 1 } }
        /// A start of it is refused in the golden's words.
        func refuses(_ golden: String?) { held.withLock { $0.refusal = golden } }
        var failure: SailError? { held.withLock { $0.failure } }
        /// The bodies of the starts asked, "" for none.
        var starts: [String] { held.withLock { $0.starts } }
        var read: Int { held.withLock { $0.reads } }

        static func isIts(_ request: HTTPRequest) -> Bool {
            request.path.hasPrefix("/v1/threads/\(NewWorkspaceTests.made)/computer")
        }

        func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
            guard Self.isIts(request) else { return nil }
            if request.method == .post {
                held.withLock { $0.starts.append(request.body.map { String(decoding: $0, as: UTF8.self) } ?? "") }
                if holds.withLock({ $0 }) { _ = await answers.next() }
                if let refusal = held.withLock({ $0.refusal }) { return try? goldens.exchange(refusal).response }
                stands("starting")
                return try? goldens.exchange("thread-computer-start").response
            }
            let state = held.withLock { held in
                held.reads += 1
                return held.state
            }
            if state == "gone" { return try? goldens.exchange("refusal-thread-files-no-computer").response }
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
        rig.feed.appear(in: rig.shell)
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
        rig.leaves()
        let alone = try await Self.shown(foundations: .empty)
        #expect(NewWorkspaceField.shown(alone.model).map(\.pick) == [.channel, .template], "no machine to choose, no row")
        alone.leaves()
    }

    @Test func createWaitsForATitle() async throws {
        let rig = try await Self.shown()
        #expect(!rig.model.creates && rig.model.create() == nil)
        rig.model.title = "Billing service"
        #expect(rig.model.creates)
        rig.leaves()
    }

    @Test func aWorkspaceMadeWaitsForItsSandboxThenItsPageBecomesItsTerminal() async throws {
        let rig = try await Self.shown()
        rig.links.refuse = .refused(Refusal(code: .known(.conflict), message: "This thread's computer is starting.", action: nil))
        let terminal = try await Self.created(rig)
        #expect(await Wait.until { terminal.said == .stands(.known(.starting), reason: nil) })
        #expect(terminal.thread == Self.made && terminal.stage == .starting && rig.model.leaving == nil, "no ticket is asked, which the server refuses until it runs")
        #expect(TerminalLife(terminal.stage) == .connecting)
        rig.links.refuse = nil
        await rig.tells("running")
        #expect(await Wait.until { rig.path == [.terminal(Self.terminal)] }, "Back from it is the list")
        #expect(rig.hub.entries[Self.terminal] == .held)
        #expect(await Wait.until { rig.hub.workspaces.held == nil }, "its page is the terminal's now")
    }

    @Test func aSandboxThatCannotStartIsSaidAndStartedOnceMore() async throws {
        let rig = try await Self.shown()
        let terminal = try await Self.created(rig)
        let why = "Incus could not clone the channel's template: the storage pool is full."
        await rig.tells("failed")
        #expect(await Wait.until { terminal.stage == .failed(why) })
        #expect(TerminalLife(terminal.stage) == .failed(why) && rig.links.made.isEmpty)
        terminal.again()
        #expect(terminal.stage == .starting)
        #expect(await Wait.until { rig.sandbox.starts == [""] })
        await rig.tells("running")
        #expect(await Wait.until { rig.path == [.terminal(Self.terminal)] })
        rig.leaves()
    }

    @Test func aTerminalWaitsWhileAnotherIsBeingStarted() async throws {
        let rig = try await Self.shown()
        let terminal = try await Self.created(rig)
        rig.links.gated = true
        rig.hub.startSession(in: Bench.thread)
        #expect(await Wait.until { rig.links.waits == 1 })
        await rig.tells("running")
        #expect(await Wait.until { terminal.said == .stands(.known(.running), reason: nil) })
        #expect(terminal.stage == .starting && rig.links.waits == 1, "one terminal is started at a time")
        rig.links.gated = false
        rig.links.answer(0, nil)
        #expect(await Wait.until { rig.path == [.terminal(Self.terminal)] })
        rig.leaves()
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
        #expect(await Wait.until { rig.path == [.terminal(Self.terminal)] })
        rig.leaves()
    }

    @Test func aRefusalOfTheWholeFormIsSaidOverItAndNothingIsOpened() async throws {
        let rig = try await Self.shown(.refused)
        rig.model.title = "Billing service"
        await rig.model.create()?.value
        #expect(rig.model.refusal?.said.hasPrefix("You have 4 computers running") == true && rig.model.refusals.isEmpty)
        #expect(rig.feed.terminal == nil && rig.model.creates && rig.path == [.newWorkspace])
        rig.leaves()
    }

    @Test func aRefusalOfAFieldIsSaidUnderItUntilItChanges() async throws {
        let rig = try await Self.shown()
        rig.model.title = String(repeating: "a", count: NewWorkspaceModel.longestTitle + 1)
        #expect(rig.model.create() == nil)
        #expect(rig.model.refusals[.title]?.said == "A title is at most 200 characters." && rig.model.refusal == nil)
        rig.model.title = "Billing service"
        #expect(rig.model.refusals.isEmpty)
        rig.leaves()
    }

    @Test func leavingWithSomethingTypedIsAskedAndTheAnswerIsKept() async throws {
        let rig = try await Self.shown()
        let feed = rig.feed
        rig.model.title = "Billing service"
        feed.leave()
        #expect(rig.path == [.newWorkspace] && feed.asksLeave, "it waits for the person's word")
        feed.keepEditing()
        feed.discard()
        #expect(rig.path == [.newWorkspace] && !feed.asksLeave, "kept editing: the leave that waited is dropped")
        rig.shell.guardUnsaved(EditWatcher())
        feed.appear(in: rig.shell)
        rig.shell.show(.terminal("a"), on: .terminals)
        #expect(rig.path == [.newWorkspace] && feed.asksLeave, "a page drawn again guards itself again, whatever takes it away")
        feed.discard()
        #expect(rig.path == [.terminal("a")])
        #expect(await Wait.until { !feed.shows } && rig.hub.workspaces.held == nil && rig.session.store.channelSetups.isEmpty)
    }

    @Test func aFormWithNothingTypedIsLeftAtOnce() async throws {
        let rig = try await Self.shown()
        let feed = rig.feed
        feed.leave()
        #expect(rig.path.isEmpty && !feed.asksLeave)
        #expect(await Wait.until { !feed.shows })
    }

    /// Leaving would not undo a create on its way, so nothing is asked, and what it makes is opened by no one.
    @Test func aFormLeftWhileItCreatesAsksNothingAndOpensNothing() async throws {
        let rig = try await Self.shown()
        let feed = rig.feed
        feed.model.title = "Billing service"
        let creating = try #require(feed.model.create())
        feed.leave()
        #expect(rig.path.isEmpty && !feed.asksLeave)
        #expect(await Wait.until { !feed.shows })
        await creating.value
        #expect(feed.model.created == Self.made && feed.terminal == nil)
    }

    // MARK: The page drawn again

    /// The form is on screen twice, as a fold's two shells draw it one after the other: both take the feed the hub holds.
    @Test func aPageDrawnAgainFindsWhatWasTyped() async throws {
        let rig = try await Self.shown()
        let feed = rig.feed
        feed.close()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        defer { window.isHidden = true }
        let page = { UIHostingController(rootView: NewWorkspaceScreen(session: rig.session, hub: rig.hub).environment(\.phoneShell, rig.shell)) }
        window.rootViewController = page()
        window.makeKeyAndVisible()
        #expect(await Wait.until { rig.hub.workspaces.held?.shows == true }, "the page shows the feed the hub holds")
        let held = try #require(rig.hub.workspaces.held)
        held.model.title = "Billing service"
        window.rootViewController = page()
        window.layoutIfNeeded()
        #expect(rig.hub.workspaces.held === held && held.shows && rig.model.title == "Billing service")
        rig.leaves()
    }

    @Test func aPageDrawnAgainMidWaitOpensTheOneTerminal() async throws {
        let rig = try await Self.shown()
        let terminal = try await Self.created(rig)
        rig.feed.appear(in: rig.shell)
        #expect(rig.feed.terminal === terminal)
        await rig.tells("running")
        #expect(await Wait.until { rig.path == [.terminal(Self.terminal)] })
        #expect(rig.links.made.values.map(\.count) == [1])
    }

    /// On a wide layout a tab switch draws the page no more; its terminal still takes its place.
    @Test func aWaitGoesOnBehindAnotherTab() async throws {
        let rig = try await Self.shown()
        _ = try await Self.created(rig)
        rig.shell.selectTab(.inbox)
        await rig.tells("running")
        #expect(await Wait.until { rig.path == [.terminal(Self.terminal)] })
        #expect(rig.shell.tab == .inbox)
    }

    @Test func newWorkspaceChosenAgainIsTheFormTypedInOrAFreshOneOnceOneIsMade() async throws {
        let rig = try await Self.shown()
        let first = rig.feed, opening = rig.hub.workspaces.opening
        first.model.title = "Billing service"
        rig.hub.workspaces.choose()
        #expect(rig.feed === first && rig.hub.workspaces.opening == opening, "the form is there already")
        _ = try await Self.created(rig)
        rig.hub.workspaces.choose()
        #expect(!first.shows && rig.feed !== first && rig.hub.workspaces.opening == opening + 1, "the page is another one")
        #expect(rig.model.title.isEmpty && rig.path == [.newWorkspace])
        rig.feed.appear(in: rig.shell)
        #expect(rig.feed.shows)
        rig.leaves()
    }

    @Test func anotherSessionsPageIsItsOwn() async throws {
        let rig = try await Self.shown()
        weak var first = rig.feed
        #expect(first?.shows == true)
        let other = PhoneSession(client: SailClient(transport: rig.server, token: "other"))
        let next = rig.hub.workspaces.feed(for: other, hub: rig.hub)
        #expect(first == nil && rig.hub.workspaces.held === next && rig.session.store.channelSetups.isEmpty, "the first is let go with what it held")
        rig.hub.bind(nil)
        #expect(rig.hub.workspaces.held === next, "the end of the first session leaves it")
    }

    // MARK: The wait

    @Test func aSandboxThatRunsAlreadyIsOpenedAtItsFirstRead() async throws {
        let rig = try await Self.shown()
        rig.sandbox.stands("running")
        _ = try await Self.created(rig)
        #expect(await Wait.until { rig.path == [.terminal(Self.terminal)] })
    }

    @Test func aReadNotAnsweredWhileTheStreamIsLiveIsSaidAndTriedAgain() async throws {
        let rig = try await Self.shown()
        rig.sandbox.fails(.unreachable("The connection was lost."))
        let terminal = try await Self.created(rig)
        #expect(await Wait.until { terminal.stage == .failed(SailError.unreachable("The connection was lost.").description) })
        rig.sandbox.fails(nil)
        rig.sandbox.stands("running")
        terminal.again()
        #expect(await Wait.until { rig.path == [.terminal(Self.terminal)] })
    }

    /// A read the break failed says nothing, and what changed during the break is read as the stream comes back.
    @Test func aBreakOfTheStreamIsWaitedOutAndReadAfter() async throws {
        let rig = try await Self.shown()
        let terminal = try await Self.created(rig)
        #expect(await Wait.until { terminal.said != nil })
        rig.sandbox.fails(.unreachable("The connection was lost."))
        let read = rig.sandbox.read
        await rig.server.dropStreams()
        #expect(await Wait.until { rig.session.store.connection == .reconnecting && rig.sandbox.read > read })
        await terminal.underWay?.value
        #expect(terminal.stage == .starting)
        rig.sandbox.fails(nil)
        rig.sandbox.stands("running")
        rig.session.store.reconnectNow()
        #expect(await Wait.until { rig.path == [.terminal(Self.terminal)] })
    }

    @Test func aSandboxThatRunsAfterAReadThatFailedOpensByItself() async throws {
        let rig = try await Self.shown()
        let failure = SailError.unexpected(route: "GET computer", status: 502)
        rig.sandbox.fails(failure)
        let terminal = try await Self.created(rig)
        #expect(await Wait.until { terminal.stage == .failed(failure.description) })
        rig.sandbox.fails(nil)
        await rig.tells("starting")
        #expect(await Wait.until { terminal.stage == .starting })
        await rig.tells("running")
        #expect(await Wait.until { rig.path == [.terminal(Self.terminal)] })
    }

    /// A change of another sandbox reads this one while its start is on its way: the read waits for the answer, and the start's refusal
    /// stands over the sandbox having failed as before.
    @Test func aStartsRefusalIsNotLostToAnEvent() async throws {
        let rig = try await Self.shown()
        let terminal = try await Self.created(rig)
        await rig.tells("failed")
        #expect(await Wait.until { terminal.stage != .starting })
        rig.sandbox.holds.withLock { $0 = true }
        rig.sandbox.refuses("refusal-computer-start-over-cap")
        terminal.again()
        #expect(await Wait.until { rig.sandbox.starts.count == 1 })
        let read = rig.sandbox.read
        await rig.tells(of: DemoThreads.Known.backups, "running")
        #expect(await Wait.until { terminal.told })
        #expect(rig.sandbox.read == read && terminal.stage == .starting, "nothing is read over the start")
        let start = terminal.underWay
        rig.sandbox.answers.put(true)
        await start?.value
        await terminal.underWay?.value
        #expect(rig.sandbox.read == read + 1, "read once the start was answered")
        let words = try DemoTests.goldens.exchange("refusal-computer-start-over-cap").object()["error"] as? [String: Any]
        #expect(terminal.stage == .failed(try #require(words?["message"] as? String)))
        await rig.tells("running")
        #expect(await Wait.until { rig.path == [.terminal(Self.terminal)] }, "and one that runs after all opens")
    }

    @Test func aSandboxDeletedElsewhereIsMadeAgainKeptByTryAgain() async throws {
        let rig = try await Self.shown()
        rig.model.host = "run_demo_1"
        let terminal = try await Self.created(rig)
        await rig.tells("gone")
        #expect(await Wait.until { terminal.stage == .failed("This thread has no computer yet: start it to open its files.") })
        terminal.again()
        #expect(await Wait.until { rig.sandbox.starts.count == 1 })
        let sent = try #require(rig.sandbox.starts.first)
        let asked = try #require(try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: Any])
        #expect(asked["runner_id"] as? String == "run_demo_1" && asked["keep_alive"] as? Bool == true)
        await rig.tells("running")
        #expect(await Wait.until { rig.path == [.terminal(Self.terminal)] })
    }

    @Test func backWhileItStartsFollowsTheSandboxNoMore() async throws {
        let rig = try await Self.shown()
        let listening = rig.session.listening
        let terminal = try await Self.created(rig)
        let feed = rig.feed
        #expect(rig.session.listening == listening + 1)
        feed.leave()
        #expect(rig.path.isEmpty && !feed.asksLeave, "a workspace made has nothing to lose")
        #expect(await Wait.until { !feed.shows })
        #expect(rig.session.listening == listening - 1 && terminal.stage == .starting, "neither the form nor the sandbox is told of a change")
    }

    @Test func backWhileItsTerminalOpensLeavesTheNextFormAlone() async throws {
        let rig = try await Self.shown()
        rig.links.gated = true
        rig.sandbox.stands("running")
        _ = try await Self.created(rig)
        let feed = rig.feed
        #expect(await Wait.until { rig.links.waits == 1 })
        feed.leave()
        #expect(await Wait.until { !feed.shows })
        rig.shell.show(.newWorkspace, on: .terminals)
        rig.feed.appear(in: rig.shell)
        rig.links.answer(0, nil)
        #expect(await Wait.until { rig.hub.creating == nil })
        #expect(rig.path == [.newWorkspace] && rig.hub.entries[Self.terminal] == .held, "the terminal is the list's")
        rig.leaves()
    }
}
