import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailTerminal
import SailTerminalWire
import SailVT
import Synchronization
@testable import sail_term_probe
import Testing

/// The session's answers to a host that misbehaves, a connection that dies quietly and a person
/// who detaches mid-connect.
@Suite(.timeLimit(.minutes(1))) struct SessionFixTests {
    let create = SessionCreate(
        session: "work", command: [], workingDirectory: "/tmp", project: "", room: "", size: TerminalSize(columns: 80, rows: 24)
    )

    /// Ruling 1: a host that attaches and at once drops is a failed attempt: after the first drop,
    /// five reconnects that each attach and drop, waiting 0.5, 1, 2, 4 and 8 s before them, and the
    /// session parks, where it used to retry every 0.5 s forever.
    @Test func aHostThatAttachesAndDropsParksTheSessionAfterFiveTries() async throws {
        let naps = Naps()
        let hands = Hands()
        let (host, session, peer, watch) = try await attachedLocally(
            stableAfter: TerminalSession.stableAttachment, sleep: naps.sleep, now: { hands.now }
        )
        peer.close()
        try await watch.until("lost the connection") { session.state.phase != .attached }
        var attaches = 1
        for _ in 2 ... 12 {
            guard case .reconnecting = session.state.phase else { break }
            guard let again = try? await host.accept() else { break }
            try await again.welcome()
            _ = try await again.acceptAttach()
            try await watch.attached()
            attaches += 1
            again.close()
            try await watch.until("lost the connection again") { session.state.phase != .attached }
        }
        try await watch.until("parked") {
            if case .parked = session.state.phase { return true }
            return false
        }
        #expect(attaches == 6)
        #expect(naps.durations == TerminalSession.retryWaits)
        session.close()
    }

    /// A connection's writes, as a drop's are, give up after the send timeout until it is paced:
    /// then a write waits as long as the host takes nothing, a slow disk being backpressure, not
    /// loss; over TCP, as a drop's connection is, and over a unix socket, its peer alive on both.
    @Test(arguments: [true, false]) func aPacedConnectionsWritesWaitAsLongAsTheHostTakesNothing(tcp: Bool) async throws {
        let host = tcp ? try FakeHost(tcp: ()) : try FakeHost()
        let client = try Connection.connect(to: host.address, timeout: Patience.answer)
        let peer = try await host.accept()
        #expect(client.sendTimeout == Socket.sendTimeout)
        try client.paced()
        #expect(client.sendTimeout == 0)
        client.close()
        peer.close()
    }

    /// Pacing a unix socket whose peer has closed it fails loudly, as macOS refuses any option on
    /// it: never a write timeout silently left in place. It is also what shows the fake host's
    /// close is a close: macOS refuses the option only once the peer's socket is closed, never
    /// after a shutdown alone, and a descriptor's number or inode says nothing of it while other
    /// threads open and close descriptors.
    #if canImport(Darwin)
    @Test func pacingAUnixSocketItsPeerClosedFails() async throws {
        let host = try FakeHost()
        let client = try Connection.connect(to: host.address, timeout: Patience.answer)
        let peer = try await host.accept()
        peer.close()
        withExtendedLifetime(peer) {
            #expect(throws: TerminalError.self) { try client.paced() }
        }
        client.close()
    }
    #endif

    /// The fake host takes what a client writes while the test reads none of it: the paste is
    /// written on the test's own thread, which waits for its host to read, and a write that waits
    /// past its limit gives the connection up, so a fake that read only when the test asked would
    /// never see the paste whole.
    @Test func whatAClientWritesIsTakenWhileTheTestReadsNothing() async throws {
        let (host, session, peer, _) = try await attachedLocally()
        let text = String(repeating: "line of text\n", count: 100_000)
        guard case .send = session.paste(text, confirmed: true) else {
            Issue.record("the paste was not sent")
            return
        }
        var received = 0
        while received < text.utf8.count {
            guard case let .input(_, bytes) = try await peer.read() else { continue }
            received += bytes.count
        }
        #expect(received == text.utf8.count)
        session.close()
        _ = host
    }

    /// A runner's door goes on at the 8 s cap until a minute of waits is spent: the open, then 11
    /// reconnects. The session's clock stands still, so no attachment lasts long enough to count and
    /// the attempts add no time to the waits, however long the runner takes over them.
    @Test func aRunnerThatAttachesAndClosesIsAskedTwelveTicketsThenParks() async throws {
        let host = try FakeHost(tcp: ())
        let desk = TicketDesk(address: host.address)
        let hands = Hands()
        let session = TerminalSession(
            open: create, door: .runner(desk), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep, now: { hands.now }
        )
        let watch = Watch(session)
        session.start()
        for _ in 1 ... 12 {
            let peer = try await host.accept()
            try await peer.welcome()
            _ = try await peer.acceptAttach()
            peer.close()
        }
        try await watch.until("parked") {
            if case .parked = session.state.phase { return true }
            return false
        }
        #expect(desk.requests.count == 12)
        session.close()
    }

    /// A connection attached for ``TerminalSession/stableAttachment`` on the session's clock, which
    /// only the test moves, was a success: each drop after one is the first failure again, waited
    /// for with the first wait, however long the runner took over it.
    @Test func aConnectionThatStayedAttachedLongEnoughStartsTheCountAgain() async throws {
        let naps = Naps()
        let hands = Hands()
        let (host, session, first, watch) = try await attachedLocally(
            stableAfter: TerminalSession.stableAttachment, sleep: naps.sleep, now: { hands.now }
        )
        var peer = first
        for drops in 1 ... 3 {
            hands.advance(TerminalSession.stableAttachment)
            peer.close()
            peer = try await host.accept()
            try await peer.welcome()
            _ = try await peer.acceptAttach()
            try await watch.until("took the attach's prologue again") {
                watch.seen.filter { if case .writerChanged("ada", _) = $0 { true } else { false } }.count == drops + 1
            }
        }
        #expect(naps.durations == Array(repeating: TerminalSession.retryWaits[0], count: 3))
        session.close()
    }

    /// Ruling 1: a protocol violation is not a drop; the session ends naming it.
    @Test(arguments: [
        (Frame.sessions(SessionPage(sessions: [], next: "")), "it sent Sessions to an attached client"),
        (Frame.resized(TerminalSize(columns: 5000, rows: 24)), "it resized the session to 5000x24, beyond 1000x500"),
        (Frame.resized(TerminalSize(columns: 80, rows: 501)), "it resized the session to 80x501, beyond 1000x500"),
    ])
    func aFrameAnAttachedClientCannotTakeEndsTheSessionNamingIt(_ frame: Frame, _ reason: String) async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        try peer.send(frame)
        try await watch.phase(.ended(.protocolViolation(reason)))
        #expect(SessionEnd.protocolViolation(reason).description == "the terminal host broke the protocol: \(reason)")
        _ = (host, session)
    }

    /// A size of no columns or no rows, as a host from before I25 took from a CLI with no terminal and announces, is ignored: the
    /// session keeps its size and stays attached, the writer gives the pty its size back, and what comes after it is drawn.
    @Test(arguments: [TerminalSize(columns: 0, rows: 0), TerminalSize(columns: 0, rows: 24), TerminalSize(columns: 80, rows: 0)])
    func aSizeOfNoCellsIsIgnoredAndTheSessionStaysAttached(_ size: TerminalSize) async throws {
        let (host, session, peer, watch) = try await attachedLocally(columns: 90, rows: 20)
        try peer.send([.resized(size), output("still here")])
        #expect(try await peer.read() == .resize(TerminalSize(columns: 90, rows: 20)), "the writer gave the pty its size back")
        try await watch.text("still here")
        #expect(session.state.phase == .attached && !watch.seen.contains(.resized(size)))
        #expect(try session.screen.frame().size == GridSize(columns: 90, rows: 20))
        session.reconnectNow()
        #expect(try await peer.read() == .presence(shown: true), "the probe tells the host no size")
        session.close()
        _ = host
    }

    @Test func aLengthBeyondTheFrameLimitEndsTheSession() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        try peer.send(raw: [0x7F, 0xFF, 0xFF, 0xFF])
        try await watch.until("ended") {
            if case .ended(.protocolViolation) = session.state.phase { return true }
            return false
        }
        _ = host
    }

    /// Ruling 3: on wake the attached connection is made to prove itself with its presence, as it last told the host: never a size,
    /// which the host answers with `SIGWINCH` even at the pty's own (WIRE.md 4n, I27), so a program kept would redraw on every wake.
    @Test func reconnectNowWhileAttachedSendsItsPresenceAsAProbe() async throws {
        let (host, session, peer, _) = try await attachedLocally(columns: 90, rows: 20)
        session.reconnectNow()
        #expect(try await peer.read() == .presence(shown: true))
        session.setShown(false)
        #expect(try await peer.read() == .presence(shown: false))
        session.reconnectNow()
        #expect(try await peer.read() == .presence(shown: false))
        session.close()
        _ = host
    }

    @Test func aTCPConnectionIsGivenUpWhenItsDataStaysUnacknowledged() async throws {
        let host = try FakeHost(tcp: ())
        let socket = try Socket.connect(to: host.address, timeout: Patience.answer)
        #if os(Linux)
        #expect(socket.retransmitDrop == Int32(Socket.deadAfter * 1000))
        #else
        #expect(socket.retransmitDrop == Int32(Socket.deadAfter))
        #endif
        #expect(Socket.quietDeadAfter == 45)
    }

    /// Ruling 3: keys written into a connection that died before the host applied them are counted,
    /// as an estimate apart from the exact dropped count, by the next attach's replay; keys it
    /// applied are not.
    @Test(arguments: [(Int64(0), 2), (Int64(1), 1), (Int64(2), 0)])
    func keysTheHostNeverAppliedAreCountedDroppedAtTheNextAttach(_ applied: Int64, _ dropped: Int) async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        session.send(KeyInput(key: .a, text: "a"))
        session.send(KeyInput(key: .b, text: "b"))
        #expect(try await peer.read() == .input(sequence: 1, bytes: Array("a".utf8)))
        #expect(try await peer.read() == .input(sequence: 2, bytes: Array("b".utf8)))
        peer.close()
        let again = try await host.accept()
        try await again.welcome()
        #expect(try await again.read().unnamed == .attach(session: "work", write: true, takes: false, resumeFrom: 0, reads: SessionFolder.reads), "a reconnect never takes the keyboard from another live client")
        try again.send([.accepted, .replayBegin(safe: true), output("history", applied: applied), .replayEnd])
        try await watch.text("history")
        #expect(session.state.possiblyLostInputs == dropped)
        #expect(session.state.droppedInputs == 0)
        session.close()
    }

    /// The reader can take the host's word that an input was applied before the writer has noted
    /// the input sent: that input is confirmed, and a later replay with no output counts it kept.
    @Test func anInputNamedAppliedBeforeItIsNotedSentIsNeverCountedLost() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        try peer.send([output("ready", applied: 0), output("ahead", applied: 1)])
        try await watch.text("ahead")
        session.send(KeyInput(key: .a, text: "a"))
        #expect(try await peer.read() == .input(sequence: 1, bytes: Array("a".utf8)))
        peer.close()
        let again = try await host.accept()
        try await again.welcome()
        #expect(try await again.read().unnamed == .attach(session: "work", write: true, takes: false, resumeFrom: 10, reads: SessionFolder.reads), "a reconnect never takes the keyboard from another live client")
        let replays = session.replays
        try again.send([.accepted, .replayBegin(safe: true), .replayEnd])
        try await watch.until("finished the replay") { session.replays > replays }
        #expect(session.state.possiblyLostInputs == 0)
        session.close()
    }

    /// Ruling 5 (the reviewer's s10): an attempt still being admitted when the person detaches is
    /// shut, and never sends an attach after the next one has.
    @Test func anAttemptOvertakenByADetachAndAnAttachSendsNothing() async throws {
        let host = try FakeHost()
        let session = TerminalSession(open: create, door: .local(host.address), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let stale = try await host.accept()
        _ = try await stale.hello()
        session.detach()
        try await watch.phase(.detached)
        session.attach()
        let live = try await host.accept()
        try await live.welcome()
        #expect(try await live.read() == .create(create))
        try live.send(.accepted)
        #expect(try await live.read().unnamed == .attach(session: "work", write: true, reads: SessionFolder.reads))
        try live.send([.accepted, .writerChanged(fde: "ada", yours: true)])
        try await watch.attached()
        try? stale.send(.welcome(hostBootID: "boot-1"))
        await #expect(throws: (any Error).self) { try await stale.read() }
        #expect(session.state.phase == .attached)
        session.close()
    }

    /// MINOR 3: a close during the handshake (here, waiting for the host's welcome) shuts the
    /// connection, not leaving it to the handshake's timeout: that is `Patience.answer`, past the
    /// suite's minute, and the fake reads until the connection ends, so the read ends by the
    /// client's close or the test fails at its limit.
    @Test func aCloseDuringTheHandshakeShutsTheConnection() async throws {
        let host = try FakeHost()
        let session = TerminalSession(open: create, door: .local(host.address), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        session.start()
        let peer = try await host.accept()
        _ = try await peer.hello()
        session.close()
        do {
            let frame = try await peer.read()
            Issue.record("the client sent \(frame) instead of closing")
        } catch let error as HostError {
            #expect(error.reason == "the client closed the connection", "the read ended by \(error.reason), not by the close")
        }
    }

    /// MINOR 4: a detach whose connection dies before the host's answer is still a detach.
    @Test func aDetachWhoseConnectionDiesBeforeTheAnswerIsStillADetach() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        session.detach()
        #expect(try await peer.read() == .detach)
        peer.close()
        try await watch.phase(.detached)
        #expect(!watch.seen.contains { if case .phase(.reconnecting) = $0 { true } else { false } })
        _ = host
    }

    /// MINOR 6: a read-only attach answers no query, and a writer refused the token stops
    /// answering until the host names a writer again.
    @Test func aConnectionWithoutTheWriteTokenAnswersNoQuery() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        try peer.send(.refused(HostRefusal(message: TerminalSession.notWriter, remedy: [.words(TerminalSession.notWriter)])))
        try await watch.until("told the refusal") { watch.seen.contains { if case .refused = $0 { true } else { false } } }
        try peer.send(output("\u{1b}[6nquiet"))
        try await watch.text("quiet")
        session.send(KeyInput(key: .k, text: "k"))
        #expect(try await peer.read() == .input(sequence: 1, bytes: Array("k".utf8)))
        try peer.send([.writerChanged(fde: "ada", yours: true), output("\u{1b}[6n")])
        guard case let .input(_, bytes) = try await peer.read() else { return }
        #expect(bytes.starts(with: Array("\u{1b}[".utf8)) && bytes.last == UInt8(ascii: "R"))
        session.close()
        _ = host
    }

    /// A program's clipboard write reaches the app only from a session this client writes to: a
    /// reader is watching someone else's program.
    @Test func aClipboardWriteIsToldOnlyWhileThisClientHoldsTheWriteToken() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        try peer.send(output("\u{1b}]52;c;aGVsbG8=\u{07}mine"))
        try await watch.until("told the write") { watch.seen.contains(.screen(.clipboardWrite("hello"))) }
        try peer.send(.refused(HostRefusal(message: TerminalSession.notWriter, remedy: [.words(TerminalSession.notWriter)])))
        try await watch.until("told the refusal") { watch.seen.contains { if case .refused = $0 { true } else { false } } }
        try peer.send(output("\u{1b}]52;c;dGhlaXJz\u{07}theirs\u{07}"))
        try await watch.until("told the bell after it") { watch.seen.contains(.screen(.bell)) }
        #expect(!watch.seen.contains(.screen(.clipboardWrite("theirs"))), "a reader's session told the clipboard write")
        session.close()
        _ = host
    }

    @Test func aReadOnlyAttachAnswersNoQuery() async throws {
        let host = try FakeHost()
        let session = TerminalSession(attach: "theirs", write: false, door: .local(host.address), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        try await peer.welcome()
        #expect(try await peer.read().unnamed == .attach(session: "theirs", write: false, reads: SessionFolder.reads))
        try peer.send([.accepted, .writerChanged(fde: "eng", yours: false), output("\u{1b}[6nwatching")])
        try await watch.text("watching")
        session.send(KeyInput(key: .q, text: "q"))
        #expect(try await peer.read() == .input(sequence: 1, bytes: Array("q".utf8)))
        session.close()
    }

    /// MINOR 7: a client's input numbers start above the session's, so its marks are its own.
    @Test func inputIsNumberedAboveWhatTheSessionHadApplied() async throws {
        let host = try FakeHost()
        let session = TerminalSession(attach: "old", write: true, door: .local(host.address), screen: try screen(), timeout: Patience.answer, sleep: Naps().sleep)
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        try await peer.welcome()
        _ = try await peer.read()
        try peer.send([.accepted, .replayBegin(safe: true), output("before", applied: 100), .replayEnd, .writerChanged(fde: "ada", yours: true)])
        try await watch.text("before")
        #expect(session.latencyReport.echoed.count == 0)
        session.send(KeyInput(key: .x, text: "x"))
        #expect(try await peer.read() == .input(sequence: 101, bytes: Array("x".utf8)))
        session.close()
    }

    /// An attached session on this Mac is ended as any other: a Kill on a connection of its own,
    /// the host's answer awaited, never a Kill written to the attached connection and forgotten.
    @Test func anAttachedSessionsEndIsAKillWhoseAnswerIsAwaited() async throws {
        let hands = Hands()
        let (host, session, attached, _) = try await attachedLocally(now: { hands.now })
        let deadline = Timeline()
        defer { deadline.passAll() }
        let ended = Task { await session.end(within: .seconds(Patience.answer), sleep: deadline.sleep) }
        let killer = try await host.accept()
        try await killer.welcome()
        #expect(try await killer.read() == .kill(session: "work"))
        try killer.send(.accepted)
        #expect(await ended.value == .ended)
        #expect(try await attached.control() == .detach, "the attached connection only detaches")
    }

    /// A Kill that cannot reach the host is no end: unconfirmed, saying why.
    @Test func anAttachedSessionWhoseKillCannotBeSentIsNotEnded() async throws {
        let hands = Hands()
        let (host, session, attached, _) = try await attachedLocally(now: { hands.now })
        defer { withExtendedLifetime(attached) {} }
        let deadline = Timeline()
        defer { deadline.passAll() }
        host.stop()
        let outcome = await session.end(within: .seconds(Patience.answer), sleep: deadline.sleep)
        guard case let .unconfirmed(why) = outcome, why.count == 1 else {
            Issue.record("the end was \(outcome)")
            return
        }
        #expect(why[0].hasPrefix("This Mac's terminal service could not be reached ("), "said as what is true: \(why[0])")
        #expect(why[0].hasSuffix("); if it has stopped, this terminal ended with it."))
    }

    /// A Kill the host refuses, the session still in its list, is no end: unconfirmed in the
    /// host's words.
    @Test func anAttachedSessionWhoseKillIsRefusedIsNotEnded() async throws {
        let hands = Hands()
        let (host, session, attached, _) = try await attachedLocally(now: { hands.now })
        defer { withExtendedLifetime(attached) {} }
        let deadline = Timeline()
        defer { deadline.passAll() }
        let ended = Task { await session.end(within: .seconds(Patience.answer), sleep: deadline.sleep) }
        let words = "Session 'work' is not yours."
        try await Self.refuseTheKill(at: host, saying: words, listing: [SessionListingTests.info("work")])
        #expect(await ended.value == .unconfirmed([words]))
    }

    /// A Kill refused because the host no longer holds the session is the session gone already, by
    /// the host's own list, not by its words.
    @Test func anAttachedSessionTheHostNoLongerListsIsGone() async throws {
        let hands = Hands()
        let (host, session, attached, _) = try await attachedLocally(now: { hands.now })
        defer { withExtendedLifetime(attached) {} }
        let deadline = Timeline()
        defer { deadline.passAll() }
        let ended = Task { await session.end(within: .seconds(Patience.answer), sleep: deadline.sleep) }
        try await Self.refuseTheKill(at: host, saying: "No session 'work'.", listing: [SessionListingTests.info("other")])
        #expect(await ended.value == .gone)
    }

    /// A Kill answered after the end's limit is no end: unconfirmed at the limit, in this Mac's
    /// words. The limit passes once the host has read the Kill, and the Kill is never answered: an
    /// end that waited for its answer would wait out its reads' `Patience.answer`, past the test's
    /// minute. The session's clock is held still, so the end's limit is held whole.
    @Test func anAttachedSessionWhoseKillIsAnsweredLateIsNotEnded() async throws {
        let hands = Hands()
        let (host, session, attached, _) = try await attachedLocally(now: { hands.now })
        defer { withExtendedLifetime(attached) {} }
        let deadline = Timeline()
        let ended = Task { await session.end(within: .seconds(Patience.answer), sleep: deadline.sleep) }
        let killer = try await host.accept()
        defer { withExtendedLifetime(killer) {} }
        try await killer.welcome()
        #expect(try await killer.read() == .kill(session: "work"))
        try await deadline.until(held: [.seconds(Patience.answer)])
        deadline.passAll()
        #expect(await ended.value == .unconfirmed(["This Mac's terminal service did not answer within \(Patience.answer) s."]))
    }

    /// The end's own reads time out with the limit too, and may do so first, on a busy machine:
    /// the host not answering is said the same either way. A limit of 1.5 s reads for 1 s; the limit
    /// is held and the host never answers at all, so only that read's timing out ends it.
    @Test func aKillWhoseReadTimesOutIsSaidAsTheHostNotAnswering() async throws {
        let host = try FakeHost()
        let deadline = Timeline()
        defer { deadline.passAll() }
        let ended = await Door.local(host.address).end("work", within: .milliseconds(1500), sleep: deadline.sleep)
        #expect(ended == .unconfirmed(["This Mac's terminal service did not answer within 1 s."]))
    }

    static func refuseTheKill(at host: FakeHost, saying words: String, listing: [SessionInfo]) async throws {
        let killer = try await host.accept()
        try await killer.welcome()
        #expect(try await killer.read() == .kill(session: "work"))
        try killer.send(.refused(HostRefusal(message: words, remedy: [])))
        let lister = try await host.accept()
        try await lister.welcome()
        #expect(try await lister.read() == .listSessions(after: "", limit: SessionListing.pageSize))
        try lister.send(.sessions(SessionPage(sessions: listing, next: "")))
    }

    /// Fix 2 BLOCKER (the reviewer's n1): an applied number no client could have sent ends the
    /// session; the next key no longer overflows.
    @Test(arguments: [Int64.max, TerminalSession.largestApplied + 1, -2, Int64.min])
    func anAppliedNumberNoClientCouldSendEndsTheSession(_ applied: Int64) async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        try peer.send(output("x", applied: applied))
        try await watch.until("ended") {
            if case .ended(.protocolViolation) = session.state.phase { return true }
            return false
        }
        session.send(KeyInput(key: .a, text: "a"))
        #expect(session.state.droppedInputs == 1)
        _ = host
    }

    @Test func theLargestAppliedNumberStillLeavesRoomToNumberInput() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        try peer.send(output("edge", applied: TerminalSession.largestApplied))
        try await watch.text("edge")
        session.send(KeyInput(key: .a, text: "a"))
        #expect(try await peer.read() == .input(sequence: TerminalSession.largestApplied + 1, bytes: Array("a".utf8)))
        session.close()
        _ = host
    }

    /// Fix 2 MAJOR (the reviewer's n5): the wake probe sends no size, whatever this client sent or the host announced since.
    @Test func theWakeProbeSendsNoSizeWhateverWasSentOrAnnounced() async throws {
        let timeline = Timeline()
        let (host, session, peer, watch) = try await attachedLocally(columns: 80, rows: 24, sleep: timeline.sleep)
        try session.resize(GridSize(columns: 100, rows: 30))
        try await timeline.until(held: [TerminalSession.resizeHold])
        timeline.passAll()
        #expect(try await peer.read() == .resize(TerminalSize(columns: 100, rows: 30)))
        session.reconnectNow()
        #expect(try await peer.read() == .presence(shown: true))
        try peer.send(.resized(TerminalSize(columns: 120, rows: 40)))
        try await watch.until("took the host's size") { try session.screen.frame().size == GridSize(columns: 120, rows: 40) }
        session.reconnectNow()
        #expect(try await peer.read() == .presence(shown: true))
        session.close()
        _ = host
    }

    /// Fix 3 (the reviewer's n6): a reader's resize is the view's alone, since the host ignores it, so its wake probe sends no size.
    @Test func aReadersWakeProbeSendsNoSize() async throws {
        let timeline = Timeline()
        let (host, session, peer) = try await attachedToRead(sleep: timeline.sleep)
        try session.resize(GridSize(columns: 100, rows: 30))
        try await timeline.until(held: [TerminalSession.resizeHold])
        timeline.passAll()
        #expect(try await peer.read() == .resize(TerminalSize(columns: 100, rows: 30)))
        session.reconnectNow()
        #expect(try await peer.read() == .presence(shown: true))
        session.close()
        _ = host
    }

    /// Fix 3: once the host grants this client's `TakeWrite`, the view's size goes to it once, so the
    /// new writer's pty takes its size, and the wake probe then sends that size.
    @Test func takingTheWriteTokenSendsTheViewsSizeOnce() async throws {
        let timeline = Timeline()
        let (host, session, peer) = try await attachedToRead(sleep: timeline.sleep)
        try session.resize(GridSize(columns: 100, rows: 30))
        try await timeline.until(held: [TerminalSession.resizeHold])
        timeline.passAll()
        #expect(try await peer.read() == .resize(TerminalSize(columns: 100, rows: 30)))
        session.takeWrite()
        #expect(try await peer.read() == .takeWrite)
        try peer.send(.writerChanged(fde: "ada", yours: true))
        #expect(try await peer.read() == .resize(TerminalSize(columns: 100, rows: 30)))
        try peer.send(.writerChanged(fde: "eng", yours: false))
        session.send(KeyInput(key: .q, text: "q"))
        guard case .input = try await peer.read() else { throw HostError("a second size went to the host") }
        session.reconnectNow()
        #expect(try await peer.read() == .presence(shown: true))
        session.close()
        _ = host
    }

    /// The owner's garbled Cloud terminal (16 Dec): attached to a pty another client sized at 56 columns, its view 110 wide, it
    /// replayed at 56; granted the keyboard, it gave the pty 110 but its screen stayed at 56, so the program's redraw at 110 wrapped
    /// at 56 until a resize of the view. The screen is the pty's size as this client knows it: the host's until the host says this
    /// client writes, then its view's, at once.
    @Test func grantedTheKeyboardAfterTheReplayTheScreenTakesTheSizeItGivesThePty() async throws {
        let (host, session, peer, watch) = try await Self.attaching(view: GridSize(columns: 110, rows: 30), pty: TerminalSize(columns: 56, rows: 24))
        #expect(try session.screen.frame().size == GridSize(columns: 56, rows: 24), "the replay was not laid at the pty's size")
        try peer.send(.writerChanged(fde: "ada", yours: true))
        #expect(try await Self.nextResize(peer) == TerminalSize(columns: 110, rows: 30))
        try await watch.until("took the keyboard") { watch.seen.contains(.writerChanged("ada", yours: true)) }
        #expect(try session.screen.frame().size == GridSize(columns: 110, rows: 30), "the screen stayed at the size the host announced before")
        session.close()
        _ = host
    }

    /// Read-only, the screen keeps the size the host gives the pty, whatever the view's: the program draws at the writer's size.
    @Test func aReadersScreenKeepsThePtysSizeWhateverItsView() async throws {
        let (host, session, peer, watch) = try await Self.attaching(view: GridSize(columns: 110, rows: 30), pty: TerminalSize(columns: 56, rows: 24))
        try peer.send(.writerChanged(fde: "eng", yours: false))
        try await watch.until("read-only") { watch.seen.contains(.writerChanged("eng", yours: false)) }
        try session.resize(GridSize(columns: 120, rows: 30))
        #expect(try session.screen.frame().size == GridSize(columns: 56, rows: 24), "a reader's screen took its view's size")
        try peer.send(.resized(TerminalSize(columns: 70, rows: 20)))
        try await watch.until("resized") { watch.seen.contains(.resized(TerminalSize(columns: 70, rows: 20))) }
        #expect(try session.screen.frame().size == GridSize(columns: 70, rows: 20))
        try peer.send(.writerChanged(fde: "ada", yours: true))
        #expect(try await Self.nextResize(peer) == TerminalSize(columns: 120, rows: 30))
        try await watch.until("took the keyboard") { watch.seen.contains(.writerChanged("ada", yours: true)) }
        #expect(try session.screen.frame().size == GridSize(columns: 120, rows: 30))
        session.close()
        _ = host
    }

    /// A writer whose view changed, its new size not yet given the pty, that the host then says does not write (another client took
    /// the keyboard, or its input was refused as a reader's): its screen goes back to the pty's size, which its view never gave.
    @Test(arguments: [false, true])
    func aWriterMadeAReaderBeforeItsSizeReachedThePtyKeepsThePtysSize(_ refused: Bool) async throws {
        let timeline = Timeline()
        let (host, session, peer, watch) = try await Self.attaching(view: GridSize(columns: 110, rows: 30), pty: TerminalSize(columns: 56, rows: 24), sleep: timeline.sleep)
        try peer.send(.writerChanged(fde: "ada", yours: true))
        #expect(try await Self.nextResize(peer) == TerminalSize(columns: 110, rows: 30))
        try session.resize(GridSize(columns: 120, rows: 30))
        #expect(try session.screen.frame().size == GridSize(columns: 120, rows: 30), "a writer's screen waited for the host")
        try peer.send(refused ? .refused(HostRefusal(message: TerminalSession.notWriter, remedy: [])) : .writerChanged(fde: "eng", yours: false))
        try await watch.until("no longer writing") { (try? session.screen.frame().size) == GridSize(columns: 110, rows: 30) }
        session.close()
        _ = host
    }

    /// The screen is the pty's size as this client knows it, the view's applying only while this client writes, however the
    /// view's size, the host's announced size and who writes change at once from different threads: settled, it is the size the
    /// last change asks for.
    @Test func theScreenIsThePtysSizeAsThisClientKnowsItHoweverItsChangesInterleave() async throws {
        let (host, session, peer, watch) = try await Self.attaching(view: GridSize(columns: 110, rows: 30), pty: TerminalSize(columns: 56, rows: 24))
        try peer.send(.writerChanged(fde: "ada", yours: true))
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for round in 0 ..< 200 {
                    try? peer.send(round.isMultiple(of: 2) ? .resized(TerminalSize(columns: Int32(40 + round % 30), rows: 24)) : .writerChanged(fde: "ada", yours: round.isMultiple(of: 3)))
                }
            }
            for round in 0 ..< 200 {
                group.addTask { try? session.resize(GridSize(columns: 60 + round % 50, rows: 20 + round % 10)) }
            }
        }
        try peer.send(output("settled"))
        try await watch.text("settled")
        try session.resize(GridSize(columns: 100, rows: 30))
        try peer.send([.writerChanged(fde: "eng", yours: false), .resized(TerminalSize(columns: 70, rows: 20))])
        try await watch.until("settled at the host's size") { (try? session.screen.frame().size) == GridSize(columns: 70, rows: 20) }
        try peer.send(.writerChanged(fde: "ada", yours: true))
        try await watch.until("settled at its view's size") { (try? session.screen.frame().size) == GridSize(columns: 100, rows: 30) }
        session.close()
        _ = host
    }

    /// The host's own recordings (WIRE.md 4n, I26, `session-size/`): a client at 56x20 attaches as an observer of a 110x32 pty,
    /// its view's size ignored by the host, then takes the keyboard. Each frame in, the screen is the pty's size as this client
    /// knows it: 110x32 through the attach and while it observes, whatever its view; 56x20 once the host says it writes, as it
    /// gives the pty that size and the host echoes nothing back.
    @Test func anObserverThatTakesTheKeyboardFollowsTheHostsRecordedFrames() async throws {
        let host = try FakeHost()
        let session = TerminalSession(
            attach: "work", write: false, door: .local(host.address), screen: try screen(columns: 56, rows: 20), timeout: Patience.answer,
            stableAfter: .zero, sleep: Naps().sleep
        )
        try session.resize(GridSize(columns: 56, rows: 20))
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        try await peer.welcome()
        _ = try await peer.read()
        try peer.send(.accepted)
        let observed = GridSize(columns: 110, rows: 32)
        for (name, wire) in try Goldens.frames("session-size/observer-attach.json") {
            try peer.send(raw: wire)
            try await watch.until("\(name) at the pty's size") { (try? session.screen.frame().size) == observed }
        }
        try await watch.text("READY")
        try session.resize(GridSize(columns: 56, rows: 20))
        #expect(try session.screen.frame().size == observed, "an observer's screen took its view's size")
        for (_, wire) in try Goldens.frames("session-size/client-b-after-takeover.json") { try peer.send(raw: wire) }
        #expect(try await Self.nextResize(peer) == TerminalSize(columns: 56, rows: 20))
        try await watch.until("its own size once it writes") { (try? session.screen.frame().size) == GridSize(columns: 56, rows: 20) }
        session.close()
        _ = host
    }

    /// The writer whose keyboard another client took (`writer-a-after-takeover.json`): told it no longer writes, its screen keeps
    /// the pty's size, its own; told the new writer's size, it takes it, whatever its view.
    @Test func aWriterWhoseKeyboardWasTakenFollowsTheNewWritersSize() async throws {
        let (host, session, peer, watch) = try await Self.attaching(view: GridSize(columns: 110, rows: 32), pty: TerminalSize(columns: 110, rows: 32))
        try peer.send(.writerChanged(fde: "uday", yours: true))
        try await watch.until("writing") { watch.seen.contains(.writerChanged("uday", yours: true)) }
        let frames = try Goldens.frames("session-size/writer-a-after-takeover.json")
        #expect(frames.map(\.name) == ["WriterChanged", "Resized"])
        try peer.send(raw: frames[0].wire)
        try await watch.until("observing") { watch.seen.contains(.writerChanged("uday", yours: false)) }
        #expect(try session.screen.frame().size == GridSize(columns: 110, rows: 32))
        try peer.send(raw: frames[1].wire)
        try await watch.until("the new writer's size") { (try? session.screen.frame().size) == GridSize(columns: 56, rows: 20) }
        session.close()
        _ = host
    }

    /// Before the host says who writes (its attach's replay ends first) and while a dropped connection is being made again, the
    /// view's size is not the pty's: the screen keeps the size the host announced.
    @Test func aViewResizedBeforeTheHostSaysWhoWritesKeepsThePtysSize() async throws {
        let timeline = Timeline()
        let (host, session, peer, _) = try await Self.attaching(view: GridSize(columns: 110, rows: 30), pty: TerminalSize(columns: 56, rows: 24), sleep: timeline.sleep)
        try session.resize(GridSize(columns: 120, rows: 30))
        #expect(try session.screen.frame().size == GridSize(columns: 56, rows: 24), "the view's size was taken before the host said this client writes")
        try peer.send(.writerChanged(fde: "ada", yours: true))
        #expect(try await Self.nextResize(peer) == TerminalSize(columns: 120, rows: 30))
        peer.close()
        for _ in 0 ..< 500 where !timeline.held.contains(TerminalSession.retryWaits[0]) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(timeline.held.contains(TerminalSession.retryWaits[0]), "no reconnect waited: \(timeline.held)")
        try session.resize(GridSize(columns: 130, rows: 30))
        #expect(try session.screen.frame().size == GridSize(columns: 120, rows: 30), "the view's size was taken with no connection to give it over")
        session.close()
        _ = host
    }

    /// WIRE.md 4n, I27: a client that takes the keyboard with its view already the pty's size still gives the pty that size, once,
    /// so the host raises `SIGWINCH` and a full-screen program redraws over what the replay laid out. From the host's recordings
    /// (`session-size/`): attached as an observer of a 110x32 pty at a 110x32 view it sends no size, takes the keyboard and sends
    /// 110x32; a resync's `WriterChanged` to it, already the writer, and its own keys send no second one.
    @Test func takingTheKeyboardAtThePtysOwnSizeAsksTheProgramToRedraw() async throws {
        let host = try FakeHost()
        let size = GridSize(columns: 110, rows: 32)
        let session = TerminalSession(
            attach: "work", write: false, door: .local(host.address), screen: try screen(columns: size.columns, rows: size.rows),
            timeout: Patience.answer, stableAfter: .zero, sleep: Timeline().sleep
        )
        // The view's own size goes to the host only once it has held, a wait held here: what goes is what becoming the writer sends.
        try session.resize(size)
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        try await peer.welcome()
        _ = try await peer.read()
        try peer.send(.accepted)
        for (_, wire) in try Goldens.frames("session-size/observer-attach.json") { try peer.send(raw: wire) }
        try await watch.until("observing") { watch.seen.contains(.writerChanged("uday", yours: false)) }
        for (_, wire) in try Goldens.frames("session-size/client-b-after-takeover.json") { try peer.send(raw: wire) }
        #expect(try await Self.nextResize(peer) == TerminalSize(columns: 110, rows: 32))
        try peer.send([.paused, .continued, .resized(TerminalSize(columns: 110, rows: 32)), .replayBegin(safe: true), .replayEnd, .writerChanged(fde: "uday", yours: true)])
        try await watch.until("resynced") { watch.seen.filter { $0 == .writerChanged("uday", yours: true) }.count == 2 }
        session.send(KeyInput(key: .q, text: "q"))
        var sent: [Frame] = []
        while true {
            let frame = try await peer.read()
            sent.append(frame)
            if case let .input(_, bytes) = frame, bytes == Array("q".utf8) { break }
        }
        #expect(!sent.contains { if case .resize = $0 { true } else { false } }, "a second size went to the host: \(sent)")
        #expect(try session.screen.frame().size == size)
        session.close()
        _ = host
    }

    /// A session at `view`, attaching to write, its attach answered as the host answers it before it says who writes: the pty at
    /// `pty`, a replay, its end.
    private static func attaching(
        view: GridSize, pty: TerminalSize, sleep: @escaping @Sendable (Duration) async throws -> Void = Naps().sleep
    ) async throws -> (FakeHost, TerminalSession, FakeHost.Peer, Watch) {
        let host = try FakeHost()
        let session = TerminalSession(
            attach: "theirs", write: true, door: .local(host.address), screen: try screen(columns: view.columns, rows: view.rows), timeout: Patience.answer,
            stableAfter: .zero, sleep: sleep
        )
        try session.resize(view)
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        try await peer.welcome()
        _ = try await peer.read()
        try peer.send([.accepted, .resized(pty), .replayBegin(safe: true), output("kept"), .replayEnd])
        try await watch.text("kept")
        return (host, session, peer, watch)
    }

    /// The next size this client sends the host, past its keys and answers.
    private static func nextResize(_ peer: FakeHost.Peer) async throws -> TerminalSize? {
        for _ in 0 ..< 8 {
            if case let .resize(size) = try await peer.read() { return size }
        }
        return nil
    }

    /// A session attached read-only at 80x24 to a session another FDE writes.
    private func attachedToRead(
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async throws -> (FakeHost, TerminalSession, FakeHost.Peer) {
        let host = try FakeHost()
        let session = TerminalSession(
            attach: "theirs", write: false, door: .local(host.address), screen: try screen(columns: 80, rows: 24), timeout: Patience.answer,
            stableAfter: .zero, sleep: sleep
        )
        let watch = Watch(session)
        session.start()
        let peer = try await host.accept()
        try await peer.welcome()
        #expect(try await peer.read().unnamed == .attach(session: "theirs", write: false, reads: SessionFolder.reads))
        try peer.send([.accepted, .resized(TerminalSize(columns: 80, rows: 24)), .replayBegin(safe: true), .replayEnd, .writerChanged(fde: "eng", yours: false)])
        try await watch.until("took the prologue") { watch.seen.contains(.writerChanged("eng", yours: false)) }
        return (host, session, peer)
    }

    /// Fix 2: a render hold left open when the output stops ticks the screen at its limit, so a
    /// renderer that draws only on a tick shows what the program left.
    @Test func aHoldLeftOpenTicksTheScreenAtItsLimit() async throws {
        let hands = Hands()
        let timers = ManualTimers()
        let host = try FakeHost()
        let create = SessionCreate(session: "work", command: [], workingDirectory: "/tmp", project: "", room: "", size: TerminalSize(columns: 20, rows: 3))
        let screen = try Screen(size: GridSize(columns: 20, rows: 3), scrollbackBytes: 0, palette: .dark, now: { hands.now })
        let session = TerminalSession(
            open: create, door: .local(host.address), screen: screen, timeout: Patience.answer, stableAfter: .zero, sleep: Naps().sleep,
            after: timers.after
        )
        let ticks = Mutex(0)
        let (changes, sink) = AsyncStream.makeStream(of: ContinuousClock.Instant.self)
        session.onScreenChange { time in
            ticks.withLock { $0 += 1 }
            sink.yield(time)
        }
        var told = changes.makeAsyncIterator()
        session.start()
        let peer = try await host.accept()
        try await peer.welcome()
        _ = try await peer.acceptAttach(columns: 20, rows: 3)
        try peer.send(output("old\u{1b}[?2026h\r\u{1b}[2Kstuck"))
        while try screen.text() != "old" {
            _ = await told.next()
        }
        try await timers.awaitSet()
        #expect(timers.live == [Screen.holdLimit])
        let before = ticks.withLock { $0 }
        hands.advance(Screen.holdLimit)
        timers.fireAll()
        #expect(ticks.withLock { $0 } == before + 1, "the hold's timer told no change")
        #expect(try Screen.text(of: [screen.frame().rows[0]]) == "stuck")
        session.close()
    }

    /// The thread that reads the host's frames and feeds the screen is named, so a sampler can find
    /// it, and the session says what quality of service it runs at. (Foundation on Linux answers a
    /// thread's name with the process's, so the name is checked where it is told: on macOS.)
    @Test func theReaderThreadIsNamedAndItsQualityKnown() async throws {
        let (_, session, peer, _) = try await attachedLocally()
        let names = Mutex<[String]>([])
        let (told, sink) = AsyncStream.makeStream(of: Void.self)
        session.onScreenChange { _ in
            names.withLock { $0.append(Thread.current.name ?? "") }
            sink.yield()
        }
        var tells = told.makeAsyncIterator()
        try peer.send(output("named"))
        _ = await tells.next()
        #if canImport(Darwin)
        #expect(names.withLock { $0 }.allSatisfy { $0 == TerminalSession.readerName }, "the change was told on \(names.withLock { $0 })")
        #endif
        #expect(!names.withLock { $0 }.isEmpty)
        #expect(session.readerQuality != nil, "the session does not know its reader's quality of service")
        session.close()
    }

    /// MINOR 2: a resize's in-band size report goes out at once.
    @Test func aResizeAnswersAnInBandSizeReportAtOnce() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        try peer.send(output("\u{1b}[?2048hready"))
        try await watch.text("ready")
        #expect(try await peer.read() == .input(sequence: 1, bytes: Array("\u{1b}[48;24;80;0;0t".utf8)))
        try session.resize(GridSize(columns: 100, rows: 30))
        #expect(try await peer.read() == .input(sequence: 2, bytes: Array("\u{1b}[48;30;100;0;0t".utf8)))
        #expect(throws: ScreenError.self) { try session.resize(GridSize(columns: 1001, rows: 30)) }
        session.close()
        _ = host
    }

    /// A new cell size (the font changed) answers a program's in-band size report at once.
    @Test func aCellSizeChangeAnswersAnInBandSizeReportAtOnce() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        try peer.send(output("\u{1b}[?2048hready"))
        try await watch.text("ready")
        #expect(try await peer.read() == .input(sequence: 1, bytes: Array("\u{1b}[48;24;80;0;0t".utf8)))
        try session.setCellPixels(width: 18, height: 40)
        #expect(try await peer.read() == .input(sequence: 2, bytes: Array("\u{1b}[48;24;80;960;1440t".utf8)))
        session.close()
        _ = host
    }

    /// MINOR 9: whether a replay starts on a clean boundary is told.
    @Test func aReplaysSafetyIsTold() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        try peer.send([.replayBegin(safe: false), output("x"), .replayEnd])
        try await watch.until("told the replay") { watch.seen.contains(.replay(safe: false)) }
        session.close()
        _ = host
    }
}

/// The local host's listing, page by page.
@Suite(.timeLimit(.minutes(1))) struct SessionListingTests {
    static func info(_ name: String) -> SessionInfo {
        SessionInfo(name: name, instanceID: "i-\(name)", live: true, attached: 0, writerFDE: "", room: "", command: [])
    }

    /// Closing a pane that holds no connection ends its session at the host on one of its own.
    @Test func aSessionIsEndedWithoutAttaching() async throws {
        let host = try FakeHost()
        async let ended: Void = SessionListing.end("mac-a", at: host.address, timeout: Patience.answer)
        let peer = try await host.accept()
        #expect(try await peer.welcome() == "")
        #expect(try await peer.read() == .kill(session: "mac-a"))
        try peer.send(.accepted)
        try await ended
        let refused = Task { try await SessionListing.end("mac-b", at: host.address, timeout: Patience.answer) }
        let second = try await host.accept()
        try await second.welcome()
        _ = try await second.read()
        let refusal = HostRefusal(message: "No session mac-b.", remedy: [.words("No session mac-b.")])
        try second.send(.refused(refusal))
        await #expect(throws: TerminalError.refused(refusal)) { try await refused.value }
    }

    /// A runner's door admits Kill only from a connection that attached to the session and holds
    /// its write token, so a runner's session is ended through an attach ticket of its own,
    /// presented once: attached as the writer, past what the attachment streams, then Kill.
    @Test func aRunnersSessionIsEndedThroughItsDoorAsItsWriter() async throws {
        let host = try FakeHost(tcp: ())
        let desk = TicketDesk(address: host.address)
        async let ended = Door.runner(desk).end("app-a", within: .seconds(Patience.answer))
        let peer = try await host.accept()
        #expect(try await peer.welcome() == "ticket-1")
        #expect(try await peer.read().unnamed == .attach(session: "app-a", write: true))
        try peer.send([.accepted, .replayBegin(safe: true), output("$ "), .replayEnd, .writerChanged(fde: "uday", yours: true)])
        #expect(try await peer.read() == .kill(session: "app-a"))
        try peer.send([.sessionEnded(reason: "ended"), .accepted])
        #expect(await ended == .ended)
        #expect(desk.requests == [.attach(session: "app-a")])
    }

    /// When someone else holds the write token the attachment only observes, and the door refuses
    /// the Kill in its own words: the end is unconfirmed, saying so.
    @Test func aRunnersSessionAnotherHoldsIsNotEndedAndTheDoorsWordsAreSaid() async throws {
        let host = try FakeHost(tcp: ())
        let desk = TicketDesk(address: host.address)
        let ended = Task { await Door.runner(desk).end("app-a", within: .seconds(Patience.answer)) }
        let peer = try await host.accept()
        try await peer.welcome()
        #expect(try await peer.read().unnamed == .attach(session: "app-a", write: true))
        try peer.send([.accepted, .writerChanged(fde: "ana", yours: false)])
        #expect(try await peer.read() == .kill(session: "app-a"))
        let words = FakeRunnerDoor.notTheWriter
        try peer.send(.refused(HostRefusal(message: words, remedy: [])))
        #expect(await ended.value == .unconfirmed([words]), "said in the door's words, decided by the door")
    }

    /// M5: a session the API has no ticket to attach to, refused as not found by its code, ended
    /// already: it is gone, never "could not be ended"; nothing is connected to. The end's limit is
    /// held, so only the refusal decides.
    @Test func aRunnersSessionTheAPIFindsNoneOfIsGoneAlready() async throws {
        let desk = TicketDesk(address: .tcp(host: "127.0.0.1", port: 9))
        let deadline = Timeline()
        defer { deadline.passAll() }
        desk.refuse(Refusal(code: .known(.notFound), message: "There is no session 'app-a' on this box that you may attach."))
        #expect(await Door.runner(desk).end("app-a", sleep: deadline.sleep) == .gone)
        desk.refuse(Refusal(code: .known(.forbidden), message: "Session 'app-a' is not yours."))
        #expect(await Door.runner(desk).end("app-a", sleep: deadline.sleep) == .unconfirmed(["Session 'app-a' is not yours."]), "any other refusal is said")
    }

    /// M3: a tab closes only once its session ended, or had; an end not confirmed keeps the tab.
    @Test func aTabClosesOnlyOnceItsSessionEnded() {
        #expect(EndOutcome.ended.closesTab && EndOutcome.gone.closesTab)
        #expect(!EndOutcome.unconfirmed(["The runner did not answer within 10 s."]).closesTab)
    }

    /// A host that streams the session forever and never answers the Kill is given up on at the
    /// end's deadline, not read for ever: the deadline passes once the host streams, and an end
    /// that read on would read for its `Patience.answer`, past the test's minute.
    @Test(.timeLimit(.minutes(1))) func aRunnerThatNeverAnswersTheKillIsGivenUpOn() async throws {
        let host = try FakeHost(tcp: ())
        let desk = TicketDesk(address: host.address)
        let deadline = Timeline()
        let ended = Task { await Door.runner(desk).end("app-a", within: .seconds(Patience.answer), sleep: deadline.sleep) }
        let peer = try await host.accept()
        defer { withExtendedLifetime(peer) {} }
        try await peer.welcome()
        _ = try await peer.read()
        try peer.send(.accepted)
        #expect(try await peer.read() == .kill(session: "app-a"))
        let streaming = Task.detached {
            while !Task.isCancelled { try peer.send(output("x")) }
        }
        try await deadline.until(held: [.seconds(Patience.answer)])
        deadline.passAll()
        let outcome = await ended.value
        streaming.cancel()
        #expect(outcome == .unconfirmed(["The runner did not answer within \(Patience.answer) s."]))
    }

    /// M4: the ticket is inside the end's deadline: a control plane that never answers it leaves the
    /// end unconfirmed at the deadline, saying so, not at the transport's own 60 s. A source silent
    /// for an hour proves it with no clock: an end that waited on the ticket would hold the test past
    /// its one-minute limit. (A wall-clock bound of 5 s here read 5.27 s on a loaded macOS runner,
    /// where this test began 11 s after it was started: the bound measured the runner, not the end.)
    @Test(.timeLimit(.minutes(1))) func aTicketThatNeverComesIsInsideTheEndsDeadline() async {
        struct Silent: TicketSource {
            func ticket(for _: TicketRequest) async throws(SailError) -> TerminalTicket {
                try? await Task.sleep(for: .seconds(3600))
                throw .unreachable("no answer")
            }
        }
        #expect(await Door.runner(Silent()).end("app-a", within: .seconds(1)) == .unconfirmed(["The runner did not answer within 1 s."]))
    }

    @Test func everyPageIsReadInOrder() async throws {
        let host = try FakeHost()
        async let listed = SessionListing.sessions(at: host.address, timeout: Patience.answer)
        let peer = try await host.accept()
        #expect(try await peer.welcome() == "")
        #expect(try await peer.read() == .listSessions(after: "", limit: SessionListing.pageSize))
        try peer.send(.sessions(SessionPage(sessions: [Self.info("a"), Self.info("b")], next: "b")))
        #expect(try await peer.read() == .listSessions(after: "b", limit: SessionListing.pageSize))
        try peer.send(.sessions(SessionPage(sessions: [Self.info("c")], next: "")))
        #expect(try await listed.map(\.name) == ["a", "b", "c"])
    }

    @Test func aCursorThatDoesNotMoveForwardIsAProtocolViolation() async throws {
        let host = try FakeHost()
        let listed = Task { try await SessionListing.sessions(at: host.address, timeout: Patience.answer) }
        let peer = try await host.accept()
        try await peer.welcome()
        _ = try await peer.read()
        try peer.send(.sessions(SessionPage(sessions: [Self.info("a")], next: "a")))
        _ = try await peer.read()
        try peer.send(.sessions(SessionPage(sessions: [Self.info("a")], next: "a")))
        await #expect(throws: TerminalError.protocolViolation("its listing went back to 'a' after 'a'")) { try await listed.value }
    }

    @Test func aTimeoutOfLessThanOneSecondIsRefusedBeforeConnecting() async throws {
        let host = try FakeHost()
        for timeout in [0, -1, Int.min] {
            await #expect(throws: TerminalError.unsupported("a listing waits 1 s or more for each answer, not \(timeout) s")) {
                try await SessionListing.sessions(at: host.address, timeout: timeout)
            }
        }
    }

    @Test func aRefusalIsThrownInTheHostsWords() async throws {
        let host = try FakeHost()
        let listed = Task { try await SessionListing.sessions(at: host.address, timeout: Patience.answer) }
        let peer = try await host.accept()
        try await peer.welcome()
        _ = try await peer.read()
        let refusal = HostRefusal(message: "Listing is not allowed here.", remedy: [.words("Listing is not allowed here.")])
        try peer.send(.refused(refusal))
        await #expect(throws: TerminalError.refused(refusal)) { try await listed.value }
    }

    @Test func anAnswerThatIsNotAPageIsAProtocolViolation() async throws {
        let host = try FakeHost()
        let listed = Task { try await SessionListing.sessions(at: host.address, timeout: Patience.answer) }
        let peer = try await host.accept()
        try await peer.welcome()
        _ = try await peer.read()
        try peer.send(.accepted)
        await #expect(throws: TerminalError.protocolViolation("it answered ListSessions with Accepted")) { try await listed.value }
    }

    @Test func aListingPastTheLargestIsAProtocolViolation() async throws {
        let host = try FakeHost()
        let listed = Task { try await SessionListing.sessions(at: host.address, timeout: Patience.answer) }
        let peer = try await host.accept()
        try await peer.welcome()
        let pages = SessionListing.largest / Int(SessionListing.pageSize) + 1
        for page in 0 ..< pages {
            _ = try await peer.read()
            let names = (0 ..< Int(SessionListing.pageSize)).map { String(format: "s%03d-%03d", page, $0) }
            try peer.send(.sessions(SessionPage(sessions: names.map(Self.info), next: names.last ?? "")))
        }
        await #expect(throws: TerminalError.protocolViolation("it listed more than \(SessionListing.largest) sessions")) { try await listed.value }
    }
}
