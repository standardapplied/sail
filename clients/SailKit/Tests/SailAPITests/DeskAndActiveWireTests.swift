import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// A routine's desk thread (WIRE.md section 4v, "Desk Thread Binding") and a channel's active threads (section 4x, "Active Thread
/// Filter"), read from the server's recorded examples (`wire-next/`).
@Suite struct DeskAndActiveWireTests {
    @Test func aDeskThreadNamesItsRoutineAndWritesItBackAsRecorded() async throws {
        let exchange = try Exchange("routine-desk-thread", in: "wire-next")
        let server = RecordedServer([exchange])
        let thread = try await SailClient(transport: server, token: "tok").send(.thread("00000000-0000-7000-8000-000000000070"))
        let request = try #require(await server.requests.first)
        #expect(request.method.rawValue == exchange.method && request.path == exchange.path)
        let routine = try #require(thread.routine)
        #expect(routine.id == "00000000-0000-7000-8000-000000000072" && routine.slug == "deal-chief" && routine.name == "Chief of Staff")
        #expect(routine.lastRun == nil && routine.nextRunAt == Date(timeIntervalSince1970: 1_796_027_400))
        let written = try JSONSerialization.jsonObject(with: SailJSON.encode(thread)) as? NSDictionary
        let recorded = try JSONSerialization.jsonObject(with: exchange.altered(at: ["schema_version"], to: nil).body) as? NSDictionary
        #expect(written == recorded, "the desk thread holds a key this client drops")
    }

    @Test func aThreadBoundToNoRoutineNamesNone() async throws {
        let exchange = try Exchange("routine-desk-thread", in: "wire-next").altered(at: ["routine"], to: nil)
        let thread = try await SailClient(transport: RecordedServer([exchange]), token: "tok").send(.thread("00000000-0000-7000-8000-000000000070"))
        #expect(thread.routine == nil)
        let written = try #require(try JSONSerialization.jsonObject(with: SailJSON.encode(thread)) as? [String: Any])
        #expect(written["routine"] == nil)
    }

    @Test func aChannelsActiveThreadsAreAskedAsRecordedAndReadWhole() async throws {
        let exchange = try Exchange("channel-threads-active", in: "wire-next")
        let server = RecordedServer([exchange])
        let page = try await SailClient(transport: server, token: "tok").send(.activeThreads(channel: "00000000-0000-7000-8000-000000000091"))
        let request = try #require(await server.requests.first)
        #expect(request.method.rawValue == exchange.method && request.path == exchange.path)
        #expect(page.threads.map(\.id) == ["00000000-0000-7000-8000-000000000092"] && page.next == nil)
        let written = try JSONSerialization.jsonObject(with: SailJSON.encode(page)) as? NSDictionary
        let recorded = try JSONSerialization.jsonObject(with: exchange.altered(at: ["schema_version"], to: nil).body) as? NSDictionary
        #expect(written == recorded, "the page holds a key this client drops")
    }

    @Test func theNextPageOfActiveThreadsIsAskedAfterThePageBeforeIt() {
        let next = Endpoint.activeThreads(channel: "c", before: "MjU", limit: 50).request
        #expect(next.method == .get && next.path == "/v1/channels/c/threads?filter=active&before=MjU&limit=50")
    }
}
