import Foundation
import SailKitTestSupport
@testable import SailTerminal
import SailTerminalWire
import SailVT
@testable import sail_term_probe
import Testing

/// SAILPT10's parked presence and byte-offset resume (BACKEND-GAPS I17, I18): a session tells its host whether the person sees it,
/// with every attach and at once while attached; an attach after a drop asks for what came after the offset its last replay named
/// and the live bytes since, and a resumed replay is drawn on the screen as it stands, a full one on a screen cleared for it.
@Suite(.timeLimit(.minutes(1))) struct ResumeTests {
    /// What a host of today says it reads in its `Welcome` (WIRE.md 4n, M7).
    static let hostReads = ["presence", "resume", "attach_reads", "resize_mark", "ignore_unknown"]

    /// The attach after the host closed `peer`, read from the connection that brings it, whose host's `Welcome` says it reads
    /// `reads`.
    static func reattach(_ host: FakeHost, after peer: FakeHost.Peer, reads: [String] = []) async throws -> (FakeHost.Peer, Frame) {
        peer.close()
        let again = try await host.accept()
        try await again.welcome(reads: reads)
        return (again, try await again.read().unnamed)
    }

    /// The replay's offset and the live bytes after it are asked from on the next attach; a delta keeps the screen; a full replay
    /// clears it and moves the offset to its own.
    @Test func aReconnectResumesFromTheLastOffsetAndKeepsTheScreen() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        try peer.send(output("abc"))
        try await watch.text("abc")
        let (second, attach) = try await Self.reattach(host, after: peer)
        #expect(attach == .attach(session: "work", write: true, takes: false, shown: true, resumeFrom: 3, reads: SessionFolder.reads))
        try second.send([.accepted, .replayBegin(safe: true, resumed: true, offset: 6), output("def"), .replayEnd, output("g")])
        try await watch.text("abcdefg")
        let (third, again) = try await Self.reattach(host, after: second)
        #expect(again == .attach(session: "work", write: true, takes: false, shown: true, resumeFrom: 7, reads: SessionFolder.reads))
        try third.send([.accepted, .replayBegin(safe: true, resumed: false, offset: 100), output("fresh"), .replayEnd, output("!")])
        try await watch.text("fresh!")
        #expect(try !session.screen.text().contains("abc"), "a full replay was drawn over the old screen")
        let (fourth, last) = try await Self.reattach(host, after: third)
        #expect(last == .attach(session: "work", write: true, takes: false, shown: true, resumeFrom: 101, reads: SessionFolder.reads))
        fourth.close()
        session.close()
    }

    /// A connection lost inside a replay holds only part of what its offset says: the next attach asks for the whole replay.
    @Test func aDropInsideAReplayAsksForTheWholeOneAgain() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        let (second, attach) = try await Self.reattach(host, after: peer)
        #expect(attach == .attach(session: "work", write: true, takes: false, shown: true, resumeFrom: 0, reads: SessionFolder.reads))
        try second.send([.accepted, .replayBegin(safe: true, resumed: false, offset: 100), output("part")])
        try await watch.text("part")
        let (third, again) = try await Self.reattach(host, after: second)
        #expect(again == .attach(session: "work", write: true, takes: false, shown: true, resumeFrom: -1, reads: SessionFolder.reads))
        third.close()
        session.close()
    }

    /// Parked and shown again while attached, each said once at once; a reconnect while parked attaches parked.
    @Test func presenceIsToldAtOnceAndWithEveryAttach() async throws {
        let (host, session, peer, _) = try await attachedLocally()
        session.setShown(false)
        session.setShown(false)
        #expect(try await peer.read() == .presence(shown: false))
        session.setShown(true)
        #expect(try await peer.read() == .presence(shown: true), "a presence said twice was sent twice")
        session.setShown(false)
        #expect(try await peer.read() == .presence(shown: false))
        let (again, attach) = try await Self.reattach(host, after: peer)
        #expect(attach == .attach(session: "work", write: true, takes: false, shown: false, resumeFrom: 0, reads: SessionFolder.reads))
        again.close()
        session.close()
    }

    /// A host from before resuming ignores what an attach asks to resume from and answers in its own layout, a replay naming no
    /// point: the whole replay is drawn on a screen cleared for it, and every later attach asks for the whole replay again, never
    /// a delta from a point that host never named.
    @Test func aHostFromBeforeResumingIsAskedForTheWholeReplayEveryTime() async throws {
        let (host, session, peer, watch) = try await attachedLocally()
        try peer.send(output("abc"))
        try await watch.text("abc")
        let (second, attach) = try await Self.reattach(host, after: peer)
        #expect(attach == .attach(session: "work", write: true, takes: false, shown: true, resumeFrom: 3, reads: SessionFolder.reads))
        try second.send(.accepted)
        try second.send(raw: replayBeginBeforeResuming + FrameCodec.encode(output("whole")) + FrameCodec.encode(.replayEnd))
        try second.send(output(" live"))
        try await watch.text("whole live")
        #expect(try !session.screen.text().contains("abc"), "a replay with no resuming was drawn over the screen")
        let (third, again) = try await Self.reattach(host, after: second)
        #expect(again == .attach(session: "work", write: true, takes: false, shown: true, resumeFrom: Frame.noResume, reads: SessionFolder.reads))
        third.close()
        session.close()
    }

    /// The owner's local terminals blanking at random (22 Dec): a host from before `Presence` ends a connection that sends one, and
    /// the next attach clears the screen and replays it whole. Such a host is never sent one, parked, shown or probed, on any
    /// connection; it says what it is with its replay, so before that nothing that needs knowing it goes; it is probed with the
    /// pty's size as the host gave it, never the view's, which raises no `SIGWINCH` at the size the pty has.
    @Test func aHostFromBeforePresenceIsNeverSentOneAndIsProbedWithThePtysSize() async throws {
        let view = TerminalSize(columns: 90, rows: 20)
        let pty = TerminalSize(columns: 120, rows: 40)
        let (host, session, peer, watch) = try await attachedLocally(columns: 90, rows: 20, hostBeforePresence: true)
        session.setShown(false)
        session.setShown(true)
        session.setShown(false)
        session.reconnectNow()
        #expect(try await peer.read() == .resize(view), "the writer's probe was not the size it gave the pty, or a Presence went first")
        peer.close()
        let again = try await host.accept()
        try await again.welcome()
        let attach = try await again.read().unnamed
        #expect(attach == .attach(session: "work", write: true, takes: false, shown: false, resumeFrom: Frame.noResume, reads: SessionFolder.reads))
        try again.send([.accepted, .resized(pty)])
        try await watch.until("attached again") { session.state.phase == .attached }
        session.setShown(true)
        session.reconnectNow()
        try again.send(raw: replayBeginBeforeResuming)
        try again.send([.replayEnd, .writerChanged(fde: "eng", yours: false)])
        try await watch.until("read again") { watch.seen.contains(.writerChanged("eng", yours: false)) }
        session.setShown(false)
        session.reconnectNow()
        session.close()
        #expect(try await again.readToEnd() == [.resize(pty)], "the host heard other than the probe at the pty's size")
        #expect(try session.screen.frame().size == GridSize(columns: 120, rows: 40))
        _ = host
    }

    /// A presence changed while attached to a host whose `Welcome` did not say it reads `Presence` (it said nothing, as a host
    /// from before M7, or named other things), before the replay says what the host reads, is owed to it: once the replay names
    /// its offset, the host hears it, then the writer's size; the probe before then sends nothing.
    @Test(arguments: [[], ["resume", "ignore_unknown"]])
    func aPresenceChangedBeforeTheReplayGoesOnceTheHostSaysItReadsIt(welcomed: [String]) async throws {
        let size = TerminalSize(columns: 80, rows: 24)
        let (host, session, peer, watch) = try await attachedLocally()
        session.setShown(false)
        #expect(try await peer.read() == .presence(shown: false))
        let (again, attach) = try await Self.reattach(host, after: peer, reads: welcomed)
        #expect(attach == .attach(session: "work", write: true, takes: false, shown: false, resumeFrom: 0, reads: SessionFolder.reads))
        try again.send([.accepted, .resized(size)])
        try await watch.until("attached again") { session.state.phase == .attached }
        session.setShown(true)
        session.reconnectNow()
        try again.send([.replayBegin(safe: true, resumed: true, offset: 0), .replayEnd, .writerChanged(fde: "ada", yours: true)])
        #expect(try await again.read() == .presence(shown: true), "the presence owed did not go first once the replay began")
        #expect(try await again.read() == .resize(size))
        session.reconnectNow()
        #expect(try await again.read() == .presence(shown: true))
        again.close()
        session.close()
    }

    /// A host whose `Welcome` says it reads `Presence` (M7) is known from the attach: it is probed with what it last heard and
    /// told a changed presence at once, before its replay begins, and the replay then owes it nothing more: the next it hears is
    /// the writer's size. A name in the `Welcome` this client does not know changes nothing.
    @Test func aHostThatSaysItReadsPresenceIsProbedAndToldBeforeItsReplay() async throws {
        let size = TerminalSize(columns: 80, rows: 24)
        let (host, session, peer, watch) = try await attachedLocally()
        let (again, attach) = try await Self.reattach(host, after: peer, reads: Self.hostReads + ["a_later_name"])
        #expect(attach == .attach(session: "work", write: true, takes: false, shown: true, resumeFrom: 0, reads: SessionFolder.reads))
        try again.send([.accepted, .resized(size)])
        try await watch.until("attached again") { session.state.phase == .attached }
        session.reconnectNow()
        #expect(try await again.read() == .presence(shown: true), "a host that said it reads Presence was not probed before its replay")
        session.setShown(false)
        #expect(try await again.read() == .presence(shown: false), "a host that said it reads Presence was not told before its replay")
        try again.send([.replayBegin(safe: true, resumed: true, offset: 0), .replayEnd, .writerChanged(fde: "ada", yours: true)])
        #expect(try await again.read() == .resize(size), "the replay sent a presence the host had heard")
        session.reconnectNow()
        #expect(try await again.read() == .presence(shown: false))
        again.close()
        session.close()
    }

    /// What one host said it reads is that connection's alone: after a host that said it reads `Presence`, the next connection
    /// reaches a host that says nothing and whose replay names no offset, one from before `Presence`, and it is sent none, before
    /// its replay or after, and is probed with the pty's size.
    @Test func aLostConnectionForgetsWhatItsHostSaidItReads() async throws {
        let pty = TerminalSize(columns: 120, rows: 40)
        let (host, session, peer, watch) = try await attachedLocally()
        let (saying, _) = try await Self.reattach(host, after: peer, reads: Self.hostReads)
        try saying.send([.accepted, .resized(pty)])
        try await watch.until("attached to the host that says what it reads") { session.state.phase == .attached }
        session.reconnectNow()
        #expect(try await saying.read() == .presence(shown: true))
        let (silent, attach) = try await Self.reattach(host, after: saying)
        #expect(attach == .attach(session: "work", write: true, takes: false, shown: true, resumeFrom: 0, reads: SessionFolder.reads))
        try silent.send([.accepted, .resized(pty)])
        try await watch.until("attached to the host that says nothing") { session.state.phase == .attached }
        session.setShown(false)
        session.reconnectNow()
        try silent.send(raw: replayBeginBeforeResuming)
        try silent.send([.replayEnd, .writerChanged(fde: "eng", yours: false)])
        try await watch.until("read the replay") { watch.seen.contains(.writerChanged("eng", yours: false)) }
        session.setShown(true)
        session.reconnectNow()
        session.close()
        #expect(try await silent.readToEnd() == [.resize(pty)], "the host heard other than the probe at the pty's size")
    }

    /// The value alone: a host known by its `Welcome` to read `Presence` is forgotten with its connection, so nothing is owed or
    /// probed until the next attach, and an attach to a host that says nothing forgets the one before it too.
    @Test func whatAHostSaidItReadsIsForgottenWithItsConnection() {
        var presence = HostPresence()
        presence.attached(saying: true, hostReads: [Frame.hostReadsPresence])
        #expect(presence.probe(ptySize: nil) == .presence(shown: true))
        presence.lost()
        #expect(presence.probe(ptySize: TerminalSize(columns: 80, rows: 24)) == nil)
        #expect(presence.set(false) == nil)
        presence.attached(saying: false, hostReads: [Frame.hostReadsPresence])
        presence.attached(saying: false, hostReads: [])
        #expect(presence.probe(ptySize: TerminalSize(columns: 80, rows: 24)) == nil)
        #expect(presence.replayBegan(offset: Frame.noResume) == nil)
        #expect(presence.probe(ptySize: TerminalSize(columns: 80, rows: 24)) == .resize(TerminalSize(columns: 80, rows: 24)))
    }
}
