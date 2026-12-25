import Observation
import SailAPI
import SailSession
import Testing
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo

private final class Counter: @unchecked Sendable {
    var count = 0
}

@MainActor
struct PhoneSessionTests {
    private func session() -> (PhoneSession, DemoServer) {
        let server = DemoServer(goldens: Support.goldens)
        return (PhoneSession(client: SailClient(transport: server, token: "demo")), server)
    }

    @Test func everyNamedKindHasARevisionOfItsOwn() {
        let each: [SessionStore.Changed] = [
            .me, .threads, .thread, .messages, .spoken, .connection, .board, .inbox, .environment, .computers, .terminals, .routines, .skills,
            .integrations, .runners, .people, .agents, .children, .running, .counts, .artifacts, .downloads,
        ]
        let named = each.reduce(into: SessionStore.Changed()) { $0.formUnion($1) }
        let kinds = SessionStore.Changed.kinds.reduce(into: SessionStore.Changed()) { $0.formUnion($1) }
        #expect(kinds.isSuperset(of: named))
        #expect(SessionStore.Changed.kinds.allSatisfy { $0.rawValue.nonzeroBitCount == 1 })
        #expect(each.allSatisfy { $0.rawValue.nonzeroBitCount == 1 }, "each kind is one bit")
        #expect(named.rawValue.nonzeroBitCount == each.count, "no two kinds share a bit, so no screen is told of another's change")
    }

    @Test func aViewWatchingTheInboxIsNotToldOfATerminalOrOfSpeech() {
        let (session, _) = session()
        let redraws = Counter()
        func observe() {
            withObservationTracking { session.watch(.inbox) } onChange: { redraws.count += 1 }
        }
        observe()
        session.store.onChange(.terminals)
        session.store.onChange([.spoken, .messages])
        #expect(redraws.count == 0)
        session.store.onChange(.inbox)
        #expect(redraws.count == 1)
    }

    @Test func aWatchOfSeveralKindsChangesWithAnyOfThem() {
        let (session, _) = session()
        let before = session.watch([.me, .inbox])
        session.store.onChange(.me)
        let afterMe = session.watch([.me, .inbox])
        session.store.onChange(.inbox)
        #expect(before != afterMe)
        #expect(afterMe != session.watch([.me, .inbox]))
        #expect(session.watch(.terminals) == 0)
    }

    @Test func aSubscriberHearsOnlyItsKindsAndStopsWhenCancelled() {
        let (session, _) = session()
        var heard: [SessionStore.Changed] = []
        let subscription = session.subscribe(to: [.inbox, .me]) { heard.append($0) }
        session.store.onChange(.terminals)
        session.store.onChange([.inbox, .terminals])
        session.store.onChange(.me)
        #expect(heard == [.inbox, .me])
        subscription.cancel()
        session.store.onChange(.me)
        #expect(heard.count == 2)
        #expect(session.listening == 0)
    }

    @Test func nothingIsToldAfterStop() {
        let (session, _) = session()
        var heard = 0
        _ = session.subscribe(to: .me) { _ in heard += 1 }
        session.stop()
        session.store.onChange(.me)
        #expect(heard == 0)
        #expect(session.watch(.me) == 0)
    }

    @Test func theRealStoreReadsTheDemoPersonAndTheDrawerOrdersPinnedFirst() async throws {
        let (session, _) = session()
        session.start()
        #expect(await Support.eventually { session.store.me != nil })
        let drawer = try #require(session.drawer)
        #expect(drawer.server.name == "Harbor Works")
        #expect(drawer.person.name == "Uday")
        #expect(drawer.channels.first?.name == "design")
        #expect(drawer.channels.count == 6)
        #expect(drawer.inboxOpen == 3 && drawer.inboxNeedsYou == 2)
        #expect(await Support.eventually { session.store.connection == .live })
        session.stop()
    }

    @Test func aChannelOfTheDemoIsAnsweredAsTheRecordedOne() async throws {
        let (session, _) = session()
        session.start()
        #expect(await Support.eventually { session.store.me != nil })
        session.store.open(channel: DemoCompany.id(0))
        #expect(await Support.eventually { !(session.store.threads[DemoCompany.id(0)] ?? []).isEmpty })
        session.stop()
    }

    @Test func listenersAreToldInTheOrderTheySubscribedAndACancelledOneIsNotCalled() {
        let (session, _) = session()
        var heard: [Int] = []
        var later: Subscription?
        _ = session.subscribe(to: .inbox) { _ in heard.append(1) }
        _ = session.subscribe(to: .inbox) { _ in heard.append(2); later?.cancel() }
        later = session.subscribe(to: .inbox) { _ in heard.append(3) }
        _ = session.subscribe(to: .inbox) { _ in heard.append(4) }
        session.store.onChange(.inbox)
        #expect(heard == [1, 2, 4])
        heard = []
        session.store.onChange(.inbox)
        #expect(heard == [1, 2, 4])
    }
}
