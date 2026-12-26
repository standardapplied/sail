import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
import SailPanels
import SailSession
import Testing

/// A thread's computer's page from the recorded wire (WIRE.md 4i, 4m): each state's words and acts, the owner's alone; busy in place
/// while a start, stop or delete is on its way; the server's refusal in its words; and the delete's sheet from the recorded look.
@Suite struct ComputerPageModelTests {
    private static let me = "fde_me", ada = "fde_ada"
    private static let now = Date(timeIntervalSince1970: 1_795_770_000)

    /// The recorded answer `name` (`wire/`) as the client decodes it with `endpoint`.
    private func answer<Response>(_ name: String, _ endpoint: Endpoint<Response>) throws -> Response {
        let exchange = try Goldens.object("wire/\(name).json")
        let response = try #require(exchange["response"] as? [String: Any])
        let body = try JSONSerialization.data(withJSONObject: try #require(response["body"]))
        return try endpoint.decode(HTTPResponse(status: response["status"] as? Int ?? 200, body: body))
    }

    /// The computer a recorded `computer.changed` (`wire/`) tells.
    private func told(_ name: String) throws -> ChannelThread.Computer {
        let frame = try Goldens.object("wire/\(name).json")
        let object = try #require((frame["data"] as? [String: Any])?["object"])
        return try SailJSON.decode(ChannelThread.Computer.self, from: JSONSerialization.data(withJSONObject: object), route: name)
    }

    private func thread(_ computer: ChannelThread.Computer, owner: String = me) -> ChannelThread {
        ChannelThread(
            id: "t1", channelID: "c1", title: "Northwind renewal", visibility: .known(.channel), owner: owner, participants: [owner],
            last: .init(seq: 1, author: owner, text: "Hi", at: Self.now), lastReadSeq: 1, computer: computer, createdAt: Self.now
        )
    }

    private func page(
        _ computer: ChannelThread.Computer, owner: String = me, facts: ThreadComputerFacts? = nil, ending: ComputerEnd.Verb? = nil, outcome: CommandOutcome? = nil,
        deleted: Bool = false, terminals: Int? = nil
    ) -> ComputerPageModel {
        ComputerPageModel(
            thread: thread(computer, owner: owner), me: Self.me, facts: facts, ending: ending, endOutcome: outcome, deleted: deleted, ownerName: "Ada Lovelace",
            terminals: terminals, now: Self.now
        )
    }

    @Test func aRunningComputerOpensItsTerminalAndStopsQuietlyWithItsFilesInIt() throws {
        let stop = try answer("thread-computer-stop", .stopComputer("t1"))
        #expect(stop.computer.state == .known(.running))
        let since = try #require(stop.computer.since)
        let model = ComputerPageModel(
            thread: thread(stop.computer), me: Self.me, facts: nil, ending: nil, endOutcome: nil, deleted: false, ownerName: nil, terminals: 2,
            now: since.addingTimeInterval(2 * 3600 + 14 * 60)
        )
        #expect(model.stand == .running && model.title == "Running")
        #expect(model.detail == "For 2 h · environment v4")
        #expect(model.primary?.act == .openTerminal && model.primary?.words == "Open terminal" && model.primary?.enabled == true)
        #expect(model.secondary?.act == .stop && model.secondary?.busy == false)
        #expect(model.inIt.map(\.kind) == [.files, .terminals])
        #expect(model.inIt.map(\.count) == [nil, "2"])
        #expect(model.foot?.press.enabled == false && model.foot?.note == ComputerPageWords.stopFirst, "a running computer is refused a delete")
        #expect(model.whose == nil && model.refusal == nil)
    }

    @Test func aComputerOnARunnerOfItsOwnSaysWhereItRunsAndOneOnTheServerSaysNothing() throws {
        let remote = try told("stream-computer-changed-remote-runner")
        let since = try #require(remote.since)
        let model = ComputerPageModel(
            thread: thread(remote), me: Self.me, facts: nil, ending: nil, endOutcome: nil, deleted: false, ownerName: nil, terminals: nil,
            now: since.addingTimeInterval(2 * 3600 + 14 * 60)
        )
        #expect(model.detail == "For 2 h · on studio-mini · environment v2")
        #expect(page(try told("stream-computer-changed-running")).detail?.contains(" on ") == false, "no runner named, none said")
    }

    @Test func aStopThatDidNothingSaysWhyQuietlyToItsOwnerAlone() throws {
        let running = try told("stream-computer-changed-running")
        let why = "An agent is working in this thread's computer: stop its turn first."
        let facts = ThreadComputerFacts(state: .running, ended: why)
        #expect(page(running, facts: facts).ended == why)
        #expect(page(running, owner: Self.ada, facts: facts).ended == nil)
        #expect(page(running, facts: facts, ending: .stop, outcome: .refused("Busy.")).ended == nil, "a refusal says itself alone")
        #expect(page(running).ended == nil)
    }

    @Test func filesSayHowManyChangedWhereTheServerCountedThem() throws {
        let computer = ChannelThread.Computer(kind: .known(.workspace), state: .known(.running), since: Self.now, changedFiles: 12)
        #expect(page(computer).inIt.map(\.count) == ["12 changed"])
        #expect(page(computer, terminals: 0).inIt.map(\.kind) == [.files], "no terminals row while none is open")
    }

    @Test func aStopOnItsWayIsBusyInPlaceUntilTheStreamSaysStopped() throws {
        let running = try told("stream-computer-changed-running")
        let stopping = page(running, ending: .stop, outcome: .underWay)
        #expect(stopping.stand == .stopping && stopping.title == "Stopping")
        #expect(stopping.secondary?.busy == true && stopping.secondary?.busyWords == "Stopping" && stopping.secondary?.enabled == false)
        #expect(stopping.primary?.enabled == false, "no terminal opens into a computer stopping")
        let stopped = page(try told("stream-computer-changed-stopped"))
        #expect(stopped.stand == .stopped && stopped.primary?.act == .start && stopped.secondary == nil)
        #expect(stopped.foot?.press.enabled == true && stopped.foot?.note == ComputerPageWords.deleteNote)
        #expect(stopped.inIt.isEmpty, "Files is offered only while it runs")
    }

    @Test func aStopTheServerRefusedIsSaidInItsWords() throws {
        let running = try told("stream-computer-changed-running")
        let refused = page(running, ending: .stop, outcome: .refused("An agent is working in this thread's computer: stop its turn first."))
        #expect(refused.stand == .running && refused.secondary?.busy == false)
        #expect(refused.refusal == "An agent is working in this thread's computer: stop its turn first.")
        #expect(page(running, ending: .stop, outcome: .unconfirmed("lost")).refusal == ComputerWords.notKnownStopped)
    }

    @Test func eachStateHasItsWordsAndItsOnePrimary() throws {
        let none = page(try told("stream-computer-changed-none"))
        #expect(none.stand == .none && none.title == "No computer yet" && none.primary?.act == .start && none.foot == nil)
        let starting = page(try told("stream-computer-changed-starting"))
        #expect(starting.stand == .starting && starting.primary == nil, "its mark says it starts; no button stands idle beside it")
        let pressed = page(try told("stream-computer-changed-starting"), facts: ThreadComputerFacts(state: .starting, start: .underWay))
        #expect(pressed.primary?.busy == true && pressed.primary?.busyWords == "Starting")
        let failed = page(try told("stream-computer-changed-failed"), facts: ThreadComputerFacts(state: .failed(reason: "The storage pool is full.")))
        #expect(failed.stand == .failed && failed.title == "Couldn’t start" && failed.detail == "The storage pool is full.")
        #expect(failed.primary?.words == "Try again" && failed.foot == nil, "a failed computer is offered neither Stop nor Delete")
        let unread = page(try told("stream-computer-changed-failed"))
        #expect(unread.detail == ComputerPageWords.failedBody, "the reason is its owner's read; until it comes, what Try again does")
        let deleted = page(try told("stream-computer-changed-none"), deleted: true)
        #expect(deleted.stand == .deleted && deleted.title == "Computer deleted" && deleted.primary?.act == .start)
    }

    @Test func aStartOnItsWayIsBusyAndOneRefusedSaysTheServersWords() throws {
        let stopped = try told("stream-computer-changed-stopped")
        let busy = page(stopped, facts: ThreadComputerFacts(state: .stopped, start: .underWay))
        #expect(busy.primary?.busy == true && busy.primary?.enabled == false)
        let words = "You have 1 computer running, in “Docs for the release”. Stop it in its thread first."
        #expect(page(stopped, facts: ThreadComputerFacts(state: .stopped, start: .refused(words))).refusal == words)
    }

    @Test func aDeleteOnItsWayIsTheDeletingPage() throws {
        let stopped = try told("stream-computer-changed-stopped")
        let deleting = page(stopped, ending: .delete(confirm: "abc"), outcome: .underWay)
        #expect(deleting.stand == .deleting && deleting.primary == nil && deleting.foot?.press.busy == true)
    }

    @Test func aNewerEnvironmentIsSaidWhereTheTemplateMoved() throws {
        let behind = page(try told("stream-computer-changed-template-current"))
        #expect(behind.newer == "A new environment is ready (v3). New threads start from it.")
        #expect(behind.detail?.hasSuffix("environment v2") == true)
        #expect(page(try told("stream-computer-changed-running")).newer == nil)
    }

    @Test func someoneNotItsOwnerReadsItsStateAndWhoseItIsAndIsOfferedNothing() throws {
        let model = page(try told("stream-computer-changed-running"), owner: Self.ada, terminals: 3)
        #expect(model.stand == .running && model.owner == false)
        #expect(model.whose == "Ada Lovelace’s computer. Only they can start or open it.")
        #expect(model.primary == nil && model.secondary == nil && model.foot == nil && model.inIt.isEmpty && model.refusal == nil)
    }

    @Test func theDeleteSheetListsWhatTheRecordedLookFoundAndSendsItsWord() throws {
        let holdings = try answer("thread-computer-holdings", .computerHoldings("t1"))
        let sheet = DeleteComputerModel(holdings: holdings, failed: nil, deleting: false)
        guard case let .looked(lines) = sheet.stage else { Issue.record("not looked"); return }
        #expect(lines.map(\.said) == [
            "Deleting it loses this work:", "workspace/app", "2 uncommitted changes", "src/upload.ts", "src/upload.test.ts", "1 untracked file", "notes.md",
            "1 unpushed commit", "4f2a9c1 Retry the upload on a 503", "workspace/docs is not in it.", ComputerWords.notSeen,
        ])
        #expect(sheet.confirm == holdings.confirm && sheet.deletes)
        #expect(DeleteComputerModel(holdings: holdings, failed: nil, deleting: true).deletes == false)
        let looking = DeleteComputerModel(holdings: nil, failed: nil, deleting: false)
        #expect(looking.stage == .looking && looking.confirm == nil && !looking.deletes)
    }

    @Test func aLookTheServerRefusedSaysItsWordsAndDeletesNothing() throws {
        let refusal = Refusal(code: .known(.conflict), message: "This thread's computer is busy: look again in a moment.")
        let sheet = DeleteComputerModel(holdings: nil, failed: .refused(refusal), deleting: false)
        #expect(sheet.stage == .failed("Sail could not look at what it holds. This thread's computer is busy: look again in a moment."))
        #expect(!sheet.deletes)
    }
}
