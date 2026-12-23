import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// What a thread's activity line and sheet read off the wire (WIRE.md section 4zf, N1 and N5), from the server's recorded examples
/// (`wire-next/`): the step an open turn is on, the newest file a sub-thread made, and how many files its computer changed. Each
/// is read and written back as recorded, and absent where the server leaves it out.
@Suite struct ThreadActivityWireTests {
    @Test func anOpenTurnSaysTheStepItIsOnAndWritesItBackAsRecorded() throws {
        let data = try #require(try Goldens.object("wire-next/stream-thread-changed-turn-doing.json")["data"] as? [String: Any])
        let recorded = try #require(data["object"] as? [String: Any])
        let thread = try SailJSON.decode(ChannelThread.self, from: JSONSerialization.data(withJSONObject: recorded), route: "thread.changed")
        #expect(thread.turn?.doing == "Print probe-ok" && thread.turn?.agent == "claude-code")
        let written = try JSONSerialization.jsonObject(with: SailJSON.encode(thread)) as? NSDictionary
        #expect(written == recorded as NSDictionary, "the changed thread holds a key this client drops")
    }

    @Test func aSubThreadNamesTheNewestFileItMadeAndWritesItBackAsRecorded() async throws {
        let exchange = try Exchange("thread-children-latest-artifact", in: "wire-next")
        let server = RecordedServer([exchange])
        let page = try await SailClient(transport: server, token: "tok").send(.children(thread: "00000000-0000-7000-8000-000000000108", limit: 50))
        let request = try #require(await server.requests.first)
        #expect(request.method.rawValue == exchange.method && request.path == exchange.path)
        #expect(page.threads.map(\.latestArtifact) == ["spec.md"])
        let written = try JSONSerialization.jsonObject(with: SailJSON.encode(page)) as? NSDictionary
        let recorded = try JSONSerialization.jsonObject(with: exchange.altered(at: ["schema_version"], to: nil).body) as? NSDictionary
        #expect(written == recorded, "the page holds a key this client drops")
    }

    @Test func aSubThreadThatMadeNoFileNamesNone() async throws {
        let exchange = try Exchange("thread-children-latest-artifact", in: "wire-next").altered(at: ["threads", 0, "latest_artifact"], to: nil)
        let page = try await SailClient(transport: RecordedServer([exchange]), token: "tok").send(.children(thread: "00000000-0000-7000-8000-000000000108", limit: 50))
        let read = try #require(page.threads.first)
        #expect(read.latestArtifact == nil)
        let written = try #require(try JSONSerialization.jsonObject(with: SailJSON.encode(read)) as? [String: Any])
        #expect(written["latest_artifact"] == nil)
    }

    @Test func aComputerSaysHowManyFilesChangedAndWritesItBackAsRecorded() async throws {
        let exchange = try Exchange("thread-computer-changed-files", in: "wire-next")
        let server = RecordedServer([exchange])
        let thread = try await SailClient(transport: server, token: "tok").send(.thread("00000000-0000-7000-8000-000000000108"))
        let request = try #require(await server.requests.first)
        #expect(request.method.rawValue == exchange.method && request.path == exchange.path)
        #expect(thread.computer.changedFiles == 3 && thread.computer.state == .known(.running))
        let written = try JSONSerialization.jsonObject(with: SailJSON.encode(thread)) as? NSDictionary
        let recorded = try JSONSerialization.jsonObject(with: exchange.altered(at: ["schema_version"], to: nil).body) as? NSDictionary
        #expect(written == recorded, "the thread holds a key this client drops")
    }

    @Test func aComputerWithNoChangedFilesSaysNone() async throws {
        let exchange = try Exchange("thread-computer-changed-files", in: "wire-next").altered(at: ["computer", "changed_files"], to: nil)
        let thread = try await SailClient(transport: RecordedServer([exchange]), token: "tok").send(.thread("00000000-0000-7000-8000-000000000108"))
        #expect(thread.computer.changedFiles == nil)
        let written = try #require(try JSONSerialization.jsonObject(with: SailJSON.encode(thread.computer)) as? [String: Any])
        #expect(written["changed_files"] == nil)
    }
}
