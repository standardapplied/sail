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
    /// The attach after the host closed `peer`, read from the connection that brings it.
    static func reattach(_ host: FakeHost, after peer: FakeHost.Peer) async throws -> (FakeHost.Peer, Frame) {
        peer.close()
        let again = try await host.accept()
        try await again.welcome()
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
        try second.send(raw: [0, 0, 0, 2, 21, 1] + FrameCodec.encode(output("whole")) + FrameCodec.encode(.replayEnd))
        try second.send(output(" live"))
        try await watch.text("whole live")
        #expect(try !session.screen.text().contains("abc"), "a replay with no resuming was drawn over the screen")
        let (third, again) = try await Self.reattach(host, after: second)
        #expect(again == .attach(session: "work", write: true, takes: false, shown: true, resumeFrom: Frame.noResume, reads: SessionFolder.reads))
        third.close()
        session.close()
    }
}
