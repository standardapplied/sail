import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import SailSession
import Testing

/// The one reading both apps draw the agents' pages from, built from a store over the recorded wire: its routines indexed by id and
/// its channels' names by id, as set; and what a change asks read again.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct AgentsFactsStoreTests {
    private let chief = "00000000-0000-7000-8000-000000000084", acme = "00000000-0000-7000-8000-000000000085"

    @Test func factsBuiltFromAStoreIndexTheirRoutinesAndChannels() async throws {
        let desk = StreamDesk(), clock = HeldClock(), changes = WaitQueue<Int>()
        let store = SessionStore(client: SailClient(transport: desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
        store.onChange = { _ in changes.put(0) }
        var waiting: [StreamDesk.Asked] = []
        func asked(_ line: String) async throws -> StreamDesk.Asked {
            if let at = waiting.firstIndex(where: { $0.line == line }) { return waiting.remove(at: at) }
            while true {
                let next = try #require(await desk.asked.next())
                if next.line == line { return next }
                waiting.append(next)
            }
        }
        func until(_ condition: () -> Bool) async throws {
            while !condition() { try #require(await changes.next() != nil) }
        }
        store.start()
        try await asked("GET /v1/me").answer(try Wire.answer("me-server-paused-and-spend", seq: 1))
        try await until { store.me != nil }
        let token = store.showAgents()
        try await asked("GET /v1/company/agents").answer(try Wire.answer("company-agents-harness-auth", seq: 2))
        try await asked("GET /v1/routines").answer(try Wire.answer("routines-with-triggers-and-spend", seq: 3))
        try await until { store.routines?.value != nil && store.companyAgents?.list != nil }
        var book = ScheduleBook()
        let facts = AgentsFacts(store: store, standing: AgentsStanding(admin: true, writes: true), page: nil, schedules: &book, now: Date())
        #expect(facts.routine(chief)?.name == "Chief of Staff", "the routines are indexed as they are set")
        #expect(facts.channelName(acme) == "acme", "the channels' names are indexed as they are set")
        #expect(facts.schedules[chief] != nil && facts.admin && facts.writes && facts.agents != nil)
        store.hideAgents(token)
    }

    /// The stream back after a break asks everything and the standing read again; the people changed, the standing alone; the stream
    /// still live, nothing; a stream that goes and comes back asks once.
    @Test func whatAChangeAsksReadAgain() {
        var rereads = AgentsRereads()
        #expect(rereads.heard(.connection, live: true) == .init(everything: false, standing: false), "live from the start: no break")
        #expect(rereads.heard(.people, live: true) == .init(everything: false, standing: true))
        #expect(rereads.heard(.connection, live: false) == .init(everything: false, standing: false))
        #expect(rereads.heard([.connection, .agents], live: true) == .init(everything: true, standing: true))
        #expect(rereads.heard(.connection, live: true) == .init(everything: false, standing: false), "asked once")
        #expect(rereads.heard(.threads, live: false) == .init(everything: false, standing: false), "no connection told: nothing")
    }
}
