import Foundation
import SailAPI
import SailKitTestSupport
import SailSurface
@testable import SailTerminal
import SailTerminalWire
import SailVT
@testable import sail_term_probe
import Testing

@Suite(.timeLimit(.minutes(1))) struct SessionTests {
    let create = SessionCreate(
        session: "work", command: [], workingDirectory: "/tmp", project: "", room: "", size: TerminalSize(columns: 80, rows: 24)
    )

    @Test func aLocalSessionSaysHelloBlankCreatesThenAttachesForWriting() async throws {
        let host = try FakeHost()
        let session = TerminalSession(open: create, door: .local(host.address), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        #expect(try await peer.welcome() == "")
        #expect(try await peer.read() == .create(create))
        try peer.send(.accepted)
        #expect(try await peer.read().unnamed == .attach(session: "work", write: true, reads: SessionFolder.reads))
        try peer.send(.accepted)
        try await watch.attached()
        #expect(session.state.hostBootID == "boot-1")
        session.close()
    }

    /// A session resumed without the person asking (a restore) asks for the keyboard without taking
    /// it from their other live client, and names itself the same on every connection, so the host
    /// gives it back from its own lost connection.
    @Test func aResumedSessionNeverTakesTheKeyboardAndNamesItselfTheSameEachTime() async throws {
        let host = try FakeHost()
        let session = TerminalSession(
            attach: "work", write: true, takes: false, door: .local(host.address), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep
        )
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        _ = try await peer.welcome()
        let first = try await peer.read()
        #expect(first.unnamed == .attach(session: "work", write: true, takes: false, reads: SessionFolder.reads))
        try peer.send(.accepted)
        try await watch.attached()
        peer.close()
        let again = try await host.accept()
        _ = try await again.welcome()
        let second = try await again.read()
        guard case let .attach(_, _, named, _, _, _, _) = first, case let .attach(_, _, renamed, _, _, _, _) = second else { throw HostError("no attach: \(second)") }
        #expect(!named.isEmpty && named == renamed, "one client, one name across its reconnects")
        session.close()
    }

    /// T1 and T4: a runner session differs only in where it connects and the token it presents, a
    /// ticket asked for each connection and presented once.
    @Test func aRunnerSessionPresentsAFreshTicketOnEveryConnection() async throws {
        let host = try FakeHost(tcp: ())
        let desk = TicketDesk(address: host.address)
        let naps = Naps()
        let session = TerminalSession(open: create, door: .runner(desk), screen: try screen(), timeout: Patience.answer, sleep: naps.sleep)
        let watch = Watch(session)
        session.start()
        let first = try await host.accept()
        #expect(try await first.welcome() == "ticket-1")
        _ = try await first.acceptAttach()
        try await watch.attached()
        first.close()
        let second = try await host.accept()
        #expect(try await second.welcome() == "ticket-2")
        #expect(try await second.read().unnamed == .attach(session: "work", write: true, takes: false, resumeFrom: 0, reads: SessionFolder.reads), "a reconnect never takes the keyboard from another live client")
        #expect(desk.requests == [.open(project: "", workspace: ""), .attach(session: "work")])
        session.close()
    }

    /// A session opened in a workspace asks a ticket naming that workspace, and its reconnect asks
    /// an attach for the session, which names no workspace.
    @Test func aWorkspaceSessionsTicketNamesItsWorkspaceAndItsReconnectAttaches() async throws {
        let host = try FakeHost(tcp: ())
        let desk = TicketDesk(address: host.address)
        var inTry = create
        inTry.project = "acme"
        inTry.workspace = "try"
        let session = TerminalSession(open: inTry, door: .runner(desk), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let first = try await host.accept()
        _ = try await first.welcome()
        #expect(try await first.read() == .create(inTry))
        try first.send(.accepted)
        _ = try await first.read()
        try first.send(.accepted)
        try await watch.attached()
        first.close()
        let second = try await host.accept()
        _ = try await second.welcome()
        #expect(try await second.read().unnamed == .attach(session: "work", write: true, takes: false, reads: SessionFolder.reads), "a reconnect never takes the keyboard from another live client")
        #expect(desk.requests == [.open(project: "acme", workspace: "try"), .attach(session: "work")])
        session.close()
    }

    /// A ticket refused ends the session with the server's refusal whole, its fix included, so the
    /// app can say what the person can do.
    @Test func aRefusedTicketEndsTheSessionWithTheRefusalWhole() async throws {
        let desk = TicketDesk(address: .tcp(host: "127.0.0.1", port: 9))
        let refusal = Refusal(
            code: .known(.forbiddenNotAssignee), message: "Workspace 'dock' belongs to 'uday', not you.",
            action: "Ask uday to enter it, or have an admin do it."
        )
        desk.refuse(refusal)
        let session = TerminalSession(open: create, door: .runner(desk), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        try await watch.until("ended") { session.state.phase == .ended(.ticketRefused(refusal)) }
        #expect(SessionEnd.ticketRefused(refusal).description == "Workspace 'dock' belongs to 'uday', not you.")
        session.close()
    }

    /// A ticket the API refuses because the session ended ends the terminal as a sign-in it needs, in
    /// the welcome's words: nothing of the server's, and nothing tried again on its own.
    @Test(arguments: ["refusal-missing-bearer-token", "refusal-invalid-bearer-token"])
    func anEndedSessionEndsTheTerminalAsASignInInTheWelcomesWords(_ golden: String) async throws {
        let ended = try Exchange(golden)
        let server = RecordedServer([Exchange(method: "POST", path: "/v1/terminal/tickets", status: ended.status, body: ended.body)])
        let session = TerminalSession(open: create, door: .runner(SailClient(transport: server, token: "tok")), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        try await watch.until("ended") { session.state.phase == .ended(.signIn(.ended)) }
        #expect(SessionEnd.signIn(.ended).said == ["Your sign-in ended.", "Your sessions on the runner kept running.", "Sign in again with your passkey."])
        #expect(await server.requests.count == 1)
        session.close()
    }

    /// T3: output reaches the screen in order, and a resize lands after the bytes before it.
    @Test func outputAndResizesReachTheScreenInTheOrderTheyCame() async throws {
        let (host, session, peer, watch) = try await attachedLocally(columns: 10, rows: 3)
        try peer.send([output("abcdefghij"), .resized(TerminalSize(columns: 5, rows: 3)), output("\r\nxyz")])
        try await watch.text("xyz")
        #expect(try session.screen.frame().size == GridSize(columns: 5, rows: 3))
        #expect(try session.screen.text().hasSuffix("xyz"))
        try await watch.until("told the resize") { watch.seen.contains(.resized(TerminalSize(columns: 5, rows: 3))) }
        session.close()
        _ = host
    }

    /// T5 and scenario 6: a replay starts from a clean screen and ends at the bottom; a view that is
    /// not focused owes a program that asked for focus reports a focus-lost.
    @Test func aReplayStartsCleanAndAnUnfocusedViewReportsFocusLost() async throws {
        let (host, session, peer, watch) = try await attachedLocally(columns: 20, rows: 3)
        try peer.send(output("before the drop"))
        try await watch.text("before the drop")
        session.setFocused(false)
        try peer.send([.replayBegin(safe: true), output("\u{1b}[?1004hafter"), .replayEnd])
        #expect(try await peer.read() == .input(sequence: 1, bytes: Array("\u{1b}[O".utf8)))
        #expect(try session.screen.text() == "after")
        session.close()
        _ = host
    }

    /// A reattach to a program that set bracketed paste and pushed its Kitty keyboard flags before
    /// the host's journal let go of them, answered with the frames the host sends then (its
    /// `PtySessionTest` records them): the replay starts the screen again from nothing and its
    /// first bytes restore both, so a paste is bracketed without asking and Shift-Return is still
    /// `CSI 13;2u`.
    @Test func aReattachAfterTheJournalLetGoOfTheProgramsModesKeepsThem() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        try peer.send(output("\u{1b}[?2004h\u{1b}[>1u"))
        try await watch.until("took the modes") { session.screen.paste("a\nb") != .needsConfirmation }
        peer.close()
        let again = try await host.accept()
        try await again.welcome()
        #expect(try await again.read().unnamed == .attach(session: "work", write: true, takes: false, resumeFrom: 13, reads: SessionFolder.reads))
        try again.send(.accepted)
        try again.send(raw: Goldens.frames("replay/modes-restored.json").flatMap(\.wire))
        try await watch.until("replayed") { session.replays == 2 }
        #expect(session.screen.paste("a\nb") == .send(Array("\u{1b}[200~a\nb\u{1b}[201~".utf8)))
        let shiftReturn = MacKeyEvent(keyCode: 0x24, modifierFlags: 1 << 17 | 0x02, characters: "\r", charactersWithoutControl: "\r", unmodified: "\r")
        let keys = Typing.inputs(for: shiftReturn, committed: [], composedBefore: false, composingNow: false)
        #expect(keys.flatMap { session.screen.encode($0) } == Array("\u{1b}[13;2u".utf8))
        session.close()
        _ = host
    }

    /// Scenario 12: the reply a stream's query provokes goes to the host as input.
    @Test func aDeviceStatusRequestIsAnsweredAsInput() async throws {
        let (host, session, peer, _) = try await attachedLocally()
        try peer.send(output("ab\u{1b}[6n"))
        #expect(try await peer.read() == .input(sequence: 1, bytes: Array("\u{1b}[1;3R".utf8)))
        session.close()
        _ = host
    }

    /// T6: a host that welcomes a reconnect with a new boot id lost every session it held.
    @Test func aWelcomeWithANewBootIDEndsTheSessionAsTheHostRestarted() async throws {
        let naps = Naps()
        let (host, _, peer, watch) = try await attachedLocally(sleep: naps.sleep)
        peer.close()
        let again = try await host.accept()
        try await again.welcome(bootID: "boot-2")
        try await watch.phase(.ended(.hostRestarted))
        #expect(SessionEnd.hostRestarted.description == "the host restarted, which ends every session it held")
    }

    @Test func aRefusedAttachEndsTheSessionWithTheHostsWords() async throws {
        let host = try FakeHost()
        let session = TerminalSession(
            attach: "theirs", write: true, door: .local(host.address), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep
        )
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        try await peer.welcome()
        #expect(try await peer.read().unnamed == .attach(session: "theirs", write: true, reads: SessionFolder.reads))
        let refusal = HostRefusal(message: "There is no session 'theirs' on this box that you may attach.", remedy: [])
        try peer.send(.refused(refusal))
        try await watch.phase(.ended(.refused(refusal)))
    }

    /// M1: a refused open keeps the host's refusal whole, its typed remedy included, and a person
    /// reads its sentence and, for a fix the app knows, what they can do: never a command.
    @Test func aRefusedOpenIsKeptWholeAndSaidWithoutACommand() async throws {
        let host = try FakeHost()
        let session = TerminalSession(open: create, door: .local(host.address), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        try await peer.welcome()
        _ = try await peer.read()
        let absent = HostRefusal(message: "Project 'acme' has no workspace 'try' on this box.", remedy: [
            .words("List them with: "), .command(run: .known(.sail), verb: "project workspace list", args: ["acme"]), .words("."),
        ])
        try peer.send(.refused(absent))
        try await watch.phase(.ended(.refused(absent)))
        #expect(SessionEnd.refused(absent).said == ["Project 'acme' has no workspace 'try' on this box."])
        let token = HostRefusal(
            message: "Workspace 'try' fetches acme's repo app, and uday keeps no token for it.",
            remedy: [.words("Store one with "), .command(run: .known(.sail), verb: "git login", args: ["github.com"]), .words(".")]
        )
        #expect(SessionEnd.refused(token).said == [
            "Workspace 'try' fetches acme's repo app, and uday keeps no token for it.", "An admin stores it on the runner for now.",
        ])
        let build = HostRefusal(message: "Not ready.", remedy: [.words("Run "), .command(run: .known(.sail), verb: "project template build", args: ["acme"]), .words(".")])
        #expect(SessionEnd.refused(build).said == ["Not ready."], "a project command WIRE no longer names is left out: the sentence alone")
        let gone = HostRefusal(message: "Its owner is gone.", remedy: [.command(run: .known(.sail), verb: "project workspace delete", args: ["acme", "try", "--force"])])
        #expect(SessionEnd.refused(gone).said == ["Its owner is gone.", "Ask an admin to delete it."], "owner_gone's remedy is said by who acts")
    }

    /// Scenario 8, the client's half: the API's refusal of the attach ticket is the end, in its words.
    @Test func aRefusedTicketEndsTheSessionWithTheAPIsWords() async throws {
        let desk = TicketDesk(address: .tcp(host: "127.0.0.1", port: 9))
        let words = "There is no session 'theirs' on this box that you may attach."
        let refusal = Refusal(code: .known(.notFound), message: words)
        desk.refuse(refusal)
        let session = TerminalSession(attach: "theirs", write: true, door: .runner(desk), screen: try screen())
        let watch = Watch(session)
        session.start()
        try await watch.phase(.ended(.ticketRefused(refusal)))
        #expect(desk.requests == [.attach(session: "theirs")])
    }

    /// Scenario 9: after 5 failures in a row, waiting 0.5, 1, 2, 4 and 8 s before them, the session
    /// parks; reconnectNow tries at once.
    @Test func aHostThatNeverAnswersParksTheSessionUntilReconnectNow() async throws {
        let naps = Naps()
        let (host, session, peer, watch) = try await attachedLocally(sleep: naps.sleep)
        host.stop()
        peer.close()
        try await watch.until("parked") {
            if case .parked = session.state.phase { return true }
            return false
        }
        #expect(naps.durations == TerminalSession.retryWaits)
        guard case let .parked(reason) = session.state.phase else { return }
        #expect(reason.contains("could not be reached"))
        try host.restart()
        session.reconnectNow()
        let again = try await host.accept()
        try await again.welcome()
        #expect(try await again.read().unnamed == .attach(session: "work", write: true, takes: false, resumeFrom: 0, reads: SessionFolder.reads), "a reconnect never takes the keyboard from another live client")
        #expect(naps.durations == TerminalSession.retryWaits)
        session.close()
    }

    /// A runner's door keeps trying for a minute before it parks: past the five waits its waits go
    /// on at their 8 s cap until 60 s or more of them are spent, so a cut of 20 s is ridden out and
    /// one of 70 s parks, after which Reconnect Now tries at once. A ticket asked while the door
    /// cannot be reached is never presented, so the next attempts use it again while it is under
    /// 20 s old (m8): the person's tickets, which the host bounds, are not spent on a dead door. The
    /// session's clock is the test's and moves by the session's own waits alone, so its attempts
    /// take no time however long the runner takes over them, and the ticket asked after the first
    /// wait (0.5 s) is asked again after the sixth (23.5 s) and the ninth (47.5 s).
    @Test func aRunnerKeepsTryingForAMinuteAtTheCapThenParksUntilReconnectNow() async throws {
        let host = try FakeHost(tcp: ())
        let desk = TicketDesk(address: host.address)
        let naps = Naps()
        let hands = Hands()
        let session = TerminalSession(
            open: create, door: .runner(desk), screen: try screen(), timeout: Patience.answer,
            sleep: { wait in
                hands.advance(wait)
                try await naps.sleep(wait)
            },
            now: { hands.now }
        )
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        try await peer.welcome()
        _ = try await peer.acceptAttach()
        try await watch.attached()
        host.stop()
        peer.close()
        try await watch.until("parked") {
            if case .parked = session.state.phase { return true }
            return false
        }
        let waits = TerminalSession.retryWaits + Array(repeating: Duration.seconds(8), count: 6)
        #expect(naps.durations == waits)
        #expect(naps.durations.dropLast().reduce(.zero, +) < TerminalSession.runnerPatience)
        #expect(naps.durations.reduce(.zero, +) >= TerminalSession.runnerPatience)
        try await watch.until("told its 11th attempt") { watch.seen.contains(.phase(.reconnecting(attempt: 11))) }
        let attach = TicketRequest.attach(session: "work")
        #expect(desk.requests == [.open(project: "", workspace: ""), attach, attach, attach], "a ticket never presented serves the attempts of its 20 s")
        let attempts = naps.durations.count
        session.reconnectNow()
        try await watch.until("tried again at once") { naps.durations.count > attempts }
        session.close()
    }

    /// The second ticket the host refuses as one it never issued ends the session, in its words: a ticket is asked again once.
    @Test func aSecondTicketTheHostNeverIssuedEndsTheSession() async throws {
        let host = try FakeHost(tcp: ())
        let desk = TicketDesk(address: host.address)
        let session = TerminalSession(open: create, door: .runner(desk), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let refusal = HostRefusal(message: "This is not a ticket this host issued; ask the API for a new one.", remedy: [])
        for ticket in ["ticket-1", "ticket-2"] {
            let peer = try await host.accept()
            #expect(try await peer.hello() == ticket)
            try peer.send(.refused(refusal))
        }
        try await watch.phase(.ended(.refused(refusal)))
        #expect(desk.requests.count == 2)
    }

    /// A ticket the API issued just before the host restarted is refused as one the host never issued, though it was never kept: it
    /// is asked again, once, and the new one attaches.
    @Test func aFreshTicketTheHostNeverIssuedIsAskedAgainOnce() async throws {
        let host = try FakeHost(tcp: ())
        let desk = TicketDesk(address: host.address)
        let session = TerminalSession(open: create, door: .runner(desk), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let stale = try await host.accept()
        #expect(try await stale.hello() == "ticket-1")
        try stale.send(.refused(HostRefusal(message: "This is not a ticket this host issued; ask the API for a new one.", remedy: [])))
        let fresh = try await host.accept()
        #expect(try await fresh.welcome() == "ticket-2")
        _ = try await fresh.acceptAttach()
        try await watch.attached()
        #expect(desk.requests.count == 2)
        session.close()
    }

    /// A refusal that names its kind is the host's answer to the person, not to the ticket: the session ends on it, asking no
    /// other ticket.
    @Test func aRefusalWithAKindAtAdmissionEndsTheSessionAskingNoOtherTicket() async throws {
        let host = try FakeHost(tcp: ())
        let desk = TicketDesk(address: host.address)
        let session = TerminalSession(open: create, door: .runner(desk), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let refusal = HostRefusal(message: "This workspace is not yours.", remedy: [], code: "forbidden")
        let peer = try await host.accept()
        _ = try await peer.hello()
        try peer.send(.refused(refusal))
        try await watch.phase(.ended(.refused(refusal)))
        #expect(desk.requests.count == 1)
    }

    /// A tab attached when the host restarts is told the host restarted, never refused, whichever ticket it presents: one the new
    /// host never issued is asked again, and the new one is welcomed under a new boot id.
    @Test(arguments: [false, true])
    func anAttachedTabWhoseHostRestartedEndsAsHostRestarted(_ refusedFirst: Bool) async throws {
        let host = try FakeHost(tcp: ())
        let desk = TicketDesk(address: host.address)
        let session = TerminalSession(open: create, door: .runner(desk), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let first = try await host.accept()
        try await first.welcome(bootID: "boot-1")
        _ = try await first.acceptAttach()
        try await watch.attached()
        first.close()
        if refusedFirst {
            let stale = try await host.accept()
            _ = try await stale.hello()
            try stale.send(.refused(HostRefusal(message: "This is not a ticket this host issued; ask the API for a new one.", remedy: [])))
        }
        let restarted = try await host.accept()
        try await restarted.welcome(bootID: "boot-2")
        try await watch.phase(.ended(.hostRestarted))
    }

    /// n6: a runner's patience counts the time its attempts took, not its waits alone. The host
    /// takes each attempt's connection and, a second later on the session's clock, which only the
    /// test moves, closes it unanswered; the waits begin at 1 s, and with patience half a second
    /// past those four waits, the attempts' seconds park it after the fourth, where the waits alone
    /// would take a fifth.
    @Test func aRunnersPatienceCountsTheTimeItsAttemptsTook() async throws {
        let host = try FakeHost(tcp: ())
        let desk = TicketDesk(address: host.address)
        let naps = Naps()
        let hands = Hands()
        let waits = Array(TerminalSession.retryWaits.dropFirst())
        let patience = waits.reduce(.zero, +) + .milliseconds(500)
        let session = TerminalSession(
            open: create, door: .runner(desk), screen: try screen(), timeout: Patience.answer, sleep: naps.sleep, patience: patience,
            now: { hands.now }
        )
        let watch = Watch(session)
        session.start()
        for _ in 0 ... waits.count {
            let attempt = try await host.accept()
            hands.advance(.seconds(1))
            attempt.close()
        }
        try await watch.until("parked, or waited a fifth time") {
            if case .parked = session.state.phase { return true }
            return naps.durations.count > waits.count
        }
        #expect(naps.durations == waits, "\(naps.durations)")
        session.close()
        host.stop()
    }

    /// A runner whose control plane cannot be reached says so in words, which a parked tab shows.
    @Test func aTicketThatCannotBeAskedIsSaidInWords() async throws {
        struct Lost: TicketSource {
            func ticket(for _: TicketRequest) async throws(SailError) -> TerminalTicket {
                throw .unreachable("The network connection was lost.")
            }
        }
        await #expect(throws: TerminalError.controlPlane(.unreachable("The network connection was lost."))) {
            _ = try await Door.runner(Lost()).entry(for: .attach(session: "work"))
        }
        #expect(TerminalError.controlPlane(.unreachable("The network connection was lost.")).description
            == "Sail could not reach the server: The network connection was lost.")
    }

    /// Scenario 10 and T7: keys typed while reconnecting are dropped and counted, never sent later.
    @Test func keysTypedWhileReconnectingAreDroppedAndCounted() async throws {
        let timeline = Timeline()
        let (host, session, peer, watch) = try await attachedLocally(sleep: timeline.sleep)
        peer.close()
        try await watch.phase(.reconnecting(attempt: 1))
        for letter in ["a", "b", "c"] {
            session.send(KeyInput(key: .a, text: letter))
        }
        #expect(session.state.droppedInputs == 3)
        try await timeline.until(held: [TerminalSession.retryWaits[0]])
        timeline.passAll()
        let again = try await host.accept()
        try await again.welcome()
        _ = try await again.acceptAttach()
        try await watch.attached()
        session.send(KeyInput(key: .z, text: "z"))
        #expect(try await again.read() == .input(sequence: 1, bytes: Array("z".utf8)))
        #expect(session.state.droppedInputs == 3)
        session.close()
    }

    /// Scenario 15: a bracketed paste larger than an input frame goes as frames of 64 KiB, numbered
    /// in order. The paste is written on the test's thread, and the fake host takes it as it comes.
    @Test func aLargePasteIsSplitAtSixtyFourKiB() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        try peer.send(output("\u{1b}[?2004hready"))
        try await watch.text("ready")
        let text = String(repeating: "line of text\n", count: 12000)
        let expected = Array("\u{1b}[200~\(text)\u{1b}[201~".utf8)
        guard case .send = session.paste(text) else {
            Issue.record("a paste into a program that asked was not sent")
            return
        }
        var received: [UInt8] = []
        var sequences: [Int64] = []
        var largest = 0
        while received.count < expected.count {
            guard case let .input(sequence, bytes) = try await peer.read() else { continue }
            largest = max(largest, bytes.count)
            sequences.append(sequence)
            received += bytes
        }
        #expect(largest <= 64 * 1024)
        #expect(received == expected)
        #expect(sequences == Array(1 ... Int64(sequences.count)))
        #expect(sequences.count == 3)
        session.close()
        _ = host
    }

    /// Scenario 14: a multi-line paste into a program that did not ask sends nothing until confirmed.
    @Test func aPasteThatNeedsConfirmationSendsNothing() async throws {
        let (host, session, peer, _) = try await attachedLocally()
        #expect(session.paste("one\ntwo\nthree") == .needsConfirmation)
        session.send(KeyInput(key: .x, text: "x"))
        #expect(try await peer.read() == .input(sequence: 1, bytes: Array("x".utf8)))
        session.close()
        _ = host
    }

    /// Scenario 16: the screen resizes at once; the host hears one size, once it held for 60 ms. A view that left the pty's size
    /// and came back inside the hold still tells the host: the screen was reflowed away and back, and the program redraws it.
    @Test func aSizeIsSentOnceItHasHeldForSixtyMilliseconds() async throws {
        let timeline = Timeline()
        let (host, session, peer, watch) = try await attachedLocally(sleep: timeline.sleep)
        try session.resize(GridSize(columns: 132, rows: 40))
        #expect(try session.screen.frame().size == GridSize(columns: 132, rows: 40))
        try session.resize(GridSize(columns: 80, rows: 24))
        #expect(try session.screen.frame().size == GridSize(columns: 80, rows: 24))
        try await timeline.until(held: [TerminalSession.resizeHold])
        timeline.passAll()
        #expect(try await peer.read() == .resize(TerminalSize(columns: 80, rows: 24)))
        session.send(KeyInput(key: .q, text: "q"))
        #expect(try await peer.read() == .input(sequence: 1, bytes: Array("q".utf8)))
        session.close()
        _ = host
    }

    /// A view that never left the pty's size, however often it says so, tells the host nothing: it would raise `SIGWINCH` and the
    /// program would redraw its whole screen for nothing.
    @Test func aViewThatNeverLeftThePtysSizeSendsNothing() async throws {
        let timeline = Timeline()
        let (host, session, peer, _) = try await attachedLocally(sleep: timeline.sleep)
        for _ in 0 ..< 3 {
            try session.resize(GridSize(columns: 80, rows: 24))
            try await timeline.until(held: [TerminalSession.resizeHold])
            timeline.passAll()
        }
        session.send(KeyInput(key: .q, text: "q"))
        #expect(try await peer.read() == .input(sequence: 1, bytes: Array("q".utf8)))
        session.close()
        _ = host
    }

    /// A changed size is sent once, however many times the view then says it again.
    @Test func aChangedSizeIsSentOnceAfterTheHold() async throws {
        let timeline = Timeline()
        let (host, session, peer, _) = try await attachedLocally(sleep: timeline.sleep)
        for _ in 0 ..< 3 {
            try session.resize(GridSize(columns: 100, rows: 30))
        }
        try await timeline.until(held: [TerminalSession.resizeHold])
        timeline.passAll()
        #expect(try await peer.read() == .resize(TerminalSize(columns: 100, rows: 30)))
        try session.resize(GridSize(columns: 100, rows: 30))
        try await timeline.until(held: [TerminalSession.resizeHold])
        timeline.passAll()
        session.send(KeyInput(key: .q, text: "q"))
        #expect(try await peer.read() == .input(sequence: 1, bytes: Array("q".utf8)))
        session.close()
        _ = host
    }

    /// WIRE.md 4n, I27: made the writer before its view has a size, the first size the view gives, the pty's own, still goes to the
    /// host, so the program redraws over a replay laid out at no size of this client's.
    @Test func aWriterWhoseViewComesAfterBecomingWriterSendsThePtysSizeOnce() async throws {
        let timeline = Timeline()
        let host = try FakeHost()
        let session = TerminalSession(
            attach: "work", write: true, door: .local(host.address), screen: try screen(columns: 80, rows: 24), timeout: Patience.answer,
            stableAfter: .zero, sleep: timeline.sleep
        )
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        try await peer.welcome()
        _ = try await peer.read()
        try peer.send([.accepted, .resized(TerminalSize(columns: 80, rows: 24)), .replayBegin(safe: true), output("kept"), .replayEnd, .writerChanged(fde: "ada", yours: true)])
        try await watch.text("kept")
        try await watch.until("writes") { watch.seen.contains(.writerChanged("ada", yours: true)) }
        try session.resize(GridSize(columns: 80, rows: 24))
        try await timeline.until(held: [TerminalSession.resizeHold])
        timeline.passAll()
        #expect(try await peer.read() == .resize(TerminalSize(columns: 80, rows: 24)))
        session.send(KeyInput(key: .q, text: "q"))
        #expect(try await peer.read() == .input(sequence: 1, bytes: Array("q".utf8)))
        session.close()
        _ = host
    }

    /// T8: paused and continued are told, and the client reads on through them.
    @Test func aPausedSessionIsToldAndReadOn() async throws {
        let (host, session, peer, watch) = try await attachedLocally(columns: 20, rows: 3)
        try peer.send([.paused, output("still read")])
        try await watch.text("still read")
        #expect(session.state.paused)
        try peer.send([.continued, .replayBegin(safe: true), output("caught up"), .replayEnd])
        try await watch.text("caught up")
        #expect(!session.state.paused)
        try await watch.until("told the pause and its end") { watch.seen.contains(.paused) && watch.seen.contains(.continued) }
        session.close()
        _ = host
    }

    /// Scenario 17: a 20 MiB burst reaches the screen whole, through a pause the host tells, with
    /// the client's memory bounded by its scrollback rather than by the burst.
    @Test func aTwentyMebibyteBurstReachesTheScreenThroughAPause() async throws {
        let (host, session, peer, watch) = try await attachedLocally(columns: 40, rows: 5)
        let counted = ByteCount()
        session.tapOutput { counted.add($0.count) }
        let line = Array("0123456789abcdefghijklmnopqrstuvwxyzABC\r\n".utf8)
        let frame = Array([[UInt8]](repeating: line, count: (256 * 1024) / line.count).joined())
        let before = residentBytes()
        for index in 0 ..< (20 << 20) / frame.count {
            if index == 40 { try peer.send(.paused) }
            if index == 41 { try peer.send(.continued) }
            try peer.send(.output(lastInputSequence: 0, bytes: frame))
        }
        try peer.send(output("end-of-burst"))
        try await watch.text("end-of-burst")
        #expect(counted.total == (20 << 20) / frame.count * frame.count + "end-of-burst".utf8.count)
        try await watch.until("told the pause and its end") { watch.seen.contains(.paused) && watch.seen.contains(.continued) }
        #expect(!session.state.paused)
        if let before, let after = residentBytes() {
            #expect(after - before < 20 << 20, "grew \(after - before) bytes")
        }
        session.close()
        _ = host
    }

    @Test func theInputNumberAnEchoNamesMarksTheKeysLatency() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        session.send(KeyInput(key: .k, text: "k"))
        #expect(try await peer.read() == .input(sequence: 1, bytes: Array("k".utf8)))
        try peer.send(output("k", applied: 1))
        try await watch.until("measured a key") { session.latencyReport.screen.count == 1 }
        let report = session.latencyReport
        #expect(report.written.count == 1 && report.echoed.count == 1)
        #expect(report.written.max <= report.echoed.max && report.echoed.max <= report.screen.max)
        session.close()
        _ = host
    }

    /// The reader can take a key's echo, and update the screen with it, before the writer has
    /// marked the key sent: the key is still counted, once.
    @Test func anEchoTakenBeforeItsKeyIsMarkedSentCountsTheKeyOnce() {
        let start = ContinuousClock.now
        var recorder = LatencyRecorder()
        recorder.echoed(through: 1, at: start + .milliseconds(1))
        recorder.screenUpdated(at: start + .milliseconds(2))
        recorder.sent(1, handedIn: start, written: start + .milliseconds(3))
        #expect(recorder.report.screen.count == 1)
        recorder.echoed(through: 2, at: start + .milliseconds(5))
        recorder.sent(2, handedIn: start + .milliseconds(4), written: start + .milliseconds(6))
        recorder.screenUpdated(at: start + .milliseconds(7))
        recorder.screenUpdated(at: start + .milliseconds(8))
        let report = recorder.report
        #expect(report.written.count == 2 && report.echoed.count == 2 && report.screen.count == 2)
        #expect(report.echoed.max == 1 && report.screen.max == 3)
    }

    @Test func takeWriteAndDetachAreTheirFrames() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        session.takeWrite()
        #expect(try await peer.read() == .takeWrite)
        session.detach()
        #expect(try await peer.read() == .detach)
        try peer.send(.accepted)
        try await watch.phase(.detached)
        session.attach()
        let again = try await host.accept()
        try await again.welcome()
        #expect(try await again.read().unnamed == .attach(session: "work", write: true, takes: false, resumeFrom: 0, reads: SessionFolder.reads), "a reconnect never takes the keyboard from another live client")
        session.close()
    }

    @Test func aDetachWhileReconnectingStopsTheRetriesAndAttachStartsAgain() async throws {
        let timeline = Timeline()
        let (host, session, peer, watch) = try await attachedLocally(sleep: timeline.sleep)
        peer.close()
        try await timeline.until(held: [TerminalSession.retryWaits[0]])
        session.detach()
        try await watch.phase(.detached)
        try await timeline.until(held: [])
        session.attach()
        let again = try await host.accept()
        try await again.welcome()
        _ = try await again.acceptAttach()
        try await watch.attached()
        #expect(timeline.held.isEmpty)
        session.close()
    }

    @Test func aSessionTheHostEndsIsOverForTheClient() async throws {
        let (host, _, peer, watch) = try await attachedLocally()
        try peer.send(.sessionEnded(reason: "exited 0"))
        try await watch.phase(.ended(.ended("exited 0")))
        _ = host
    }

    /// A host whose magic is not this protocol's ends the session at once, said as another version
    /// of Sail's, never which side is older; nothing is tried again.
    @Test func aHostOfAnotherProtocolEndsTheSessionAsAnotherVersion() async throws {
        let host = try FakeHost()
        let session = TerminalSession(open: create, door: .local(host.address), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        try peer.send(raw: Array("SAILPTY3".utf8))
        let said = "This app and the terminal host are different versions of Sail, so they cannot talk."
        try await watch.phase(.ended(.refused(HostRefusal(message: said, remedy: [], code: HostRefusal.otherVersion))))
    }

    /// A peer that wrote another protocol's magic and left before this client's magic arrived is
    /// still said as another version: what it wrote is read though the send failed, never taken as
    /// nothing having answered. The client's socket is made before the peer leaves, as the app's
    /// are: on Darwin, `SO_NOSIGPIPE` set on a socket whose peer has gone does not take.
    @Test func aPeerThatWroteAnotherMagicAndLeftIsAnotherProtocol() throws {
        var ends: [Int32] = [0, 0]
        #if canImport(Glibc)
        let made = socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &ends)
        #else
        let made = socketpair(AF_UNIX, SOCK_STREAM, 0, &ends)
        #endif
        try #require(made == 0)
        ends.forEach { Descriptors.adopt($0, as: "socketpair") }
        let connection = Connection(socket: Socket(descriptor: ends[0]))
        let wrote = Array("SAILPTY3".utf8).withUnsafeBytes { write(ends[1], $0.baseAddress, $0.count) }
        try #require(wrote == 8)
        Descriptors.close(ends[1], as: "the peer that left")
        #expect(throws: TerminalError.otherProtocol) { try connection.admit(token: "") }
    }

    /// A peer that leaves while its unix socket is still being connected leaves a socket macOS
    /// refuses a write timeout; what it wrote is read all the same.
    @Test func aPeerThatLeftBeforeItsSocketWasConfiguredIsStillHeard() throws {
        var ends: [Int32] = [0, 0]
        #if canImport(Glibc)
        let made = socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &ends)
        #else
        let made = socketpair(AF_UNIX, SOCK_STREAM, 0, &ends)
        #endif
        try #require(made == 0)
        ends.forEach { Descriptors.adopt($0, as: "socketpair") }
        let socket = Socket(descriptor: ends[0])
        let wrote = Array("SAILPTY3".utf8).withUnsafeBytes { write(ends[1], $0.baseAddress, $0.count) }
        try #require(wrote == 8)
        Descriptors.close(ends[1], as: "the peer that left")
        try socket.configure(tcp: false)
        #expect(throws: TerminalError.otherProtocol) { try Connection(socket: socket).admit(token: "") }
    }

    /// A runner whose host speaks another protocol is said as that runner being another version of
    /// Sail, at once: no wait, no retry.
    @Test func aRunnerOfAnotherProtocolEndsTheSessionAsAnotherVersion() async throws {
        let host = try FakeHost(tcp: ())
        let session = TerminalSession(
            attach: "app-a", write: true, door: .runner(TicketDesk(address: host.address)), screen: try screen(), timeout: Patience.answer,
            sleep: Naps().sleep
        )
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        try peer.send(raw: Array("SAILPTY3".utf8))
        let said = TerminalSession.otherVersion(at: .runner(TicketDesk(address: host.address)))
        #expect(said == "This app and that runner are different versions of Sail, so they cannot talk. Bring both to the same version, then open it again.")
        try await watch.phase(.ended(.refused(HostRefusal(message: said, remedy: [], code: HostRefusal.otherVersion))))
    }

    @Test func aHostThatRefusesTheHelloEndsTheSessionInItsWords() async throws {
        let host = try FakeHost()
        let session = TerminalSession(open: create, door: .local(host.address), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        _ = try await peer.hello()
        try peer.send(.refused(HostRefusal(message: "That token is not this machine's person.", remedy: [])))
        try await watch.phase(.ended(.refused(HostRefusal(message: "That token is not this machine's person.", remedy: []))))
    }

    @Test func aHostCwdFrameUpdatesStateAndEmitsEventAfterReplayBeginAndOnChange() async throws {
        let host = try FakeHost()
        let session = TerminalSession(open: create, door: .local(host.address), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        _ = try await peer.welcome()
        _ = try await peer.read()
        try peer.send(.accepted)
        #expect(try await peer.read().unnamed == .attach(session: "work", write: true, reads: SessionFolder.reads))
        try peer.send([
            .accepted,
            .resized(TerminalSize(columns: 80, rows: 24)),
            .replayBegin(safe: true),
            .output(lastInputSequence: -1, bytes: Array("$ ".utf8)),
            .cwd("/home/dev/workspace"),
            .replayEnd,
            .writerChanged(fde: "uday", yours: true),
        ])
        try await watch.until("heard initial cwd") { watch.seen.contains(.cwd("/home/dev/workspace")) }
        #expect(session.state.cwd == "/home/dev/workspace")

        try peer.send([.cwd(""), .cwd("/home/dev/workspace/app")])
        try await watch.until("heard updated cwd") { watch.seen.contains(.cwd("/home/dev/workspace/app")) }
        #expect(session.state.cwd == "/home/dev/workspace/app")
        #expect(!watch.seen.contains(.cwd("")))
        session.close()
    }

    @Test func hostProgramFramesUpdateStateAndEmitEventsIncludingReturnToShell() async throws {
        let host = try FakeHost()
        let session = TerminalSession(open: create, door: .local(host.address), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        _ = try await peer.welcome()
        _ = try await peer.read()
        try peer.send(.accepted)
        #expect(try await peer.read().unnamed == .attach(session: "work", write: true, reads: [Frame.readCwd, Frame.readProgram]))
        try peer.send([
            .accepted,
            .resized(TerminalSize(columns: 80, rows: 24)),
            .replayBegin(safe: true),
            .output(lastInputSequence: -1, bytes: Array("$ ".utf8)),
            .program(argv0: "node", argv1: "codex"),
            .replayEnd,
            .writerChanged(fde: "uday", yours: true),
        ])
        try await watch.until("heard initial program") { watch.seen.contains(.program(argv0: "node", argv1: "codex")) }
        #expect(session.state.program == SessionProgram(argv0: "node", argv1: "codex"))

        try peer.send([.program(argv0: "", argv1: "")])
        try await watch.until("heard shell back in front") { watch.seen.contains(.program(argv0: "", argv1: "")) }
        #expect(session.state.program == SessionProgram.none)
        session.close()
    }
}
