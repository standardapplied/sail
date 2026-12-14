import Foundation
import SailAPI
import SailKitTestSupport
import Testing

private let channel = "00000000-0000-7000-8000-000000000038"
private let ada = "fde_00000000000000000000000000000001"
private let withWeb: [ChannelEnvironment.Repository] = [.init(url: "https://github.com/acme/app.git", path: "app"), .init(url: "https://github.com/acme/web.git", path: "web")]

private func instant(_ text: String) -> Date {
    (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? .distantPast
}

private func served(_ exchange: Exchange) -> (RecordedServer, SailClient) {
    let server = RecordedServer([exchange])
    return (server, SailClient(transport: server, token: "tok"))
}

/// A channel's Environment as the server records it: read whole with its tag, read bare for a channel not set up, changed over the
/// tag it was read with, and told by `environment.changed`; a word or a field this app does not know breaks none of it.
@Suite struct EnvironmentWireTests {
    @Test func anEnvironmentIsReadWithItsRepositoriesSizeTemplateAgentsWhoChangedItAndItsTag() async throws {
        let (_, client) = served(try Exchange("environment", in: "wire"))
        let (read, at) = try await client.read(.environment(channel: channel))
        #expect(at == Cursor(11))
        #expect(read == ChannelEnvironment(
            channelID: channel, setUp: true, repositories: [.init(url: "https://github.com/acme/app.git", path: "app")], computer: .init(cpu: 4, memory: "8GB", disk: "50GB"),
            template: .init(state: .known(.ready), version: "v3", savedBy: ada, savedAt: instant("2026-11-11T08:30:00.000Z"), note: "Added the toolchain."),
            agentsFound: ["claude-code", "codex"], changed: .init(by: ada, at: instant("2026-11-11T09:00:00.656Z")), tag: "9774e4831b84",
            may: .init(change: true, setUp: false)
        ))
        #expect(read.computer?.applying == false && read.computer?.kept == [])
    }

    @Test func aChannelNotSetUpIsReadWithNoSizeTemplateOrChange() async throws {
        let (_, client) = served(try Exchange("environment-not-set-up", in: "wire"))
        let read = try await client.send(.environment(channel: "00000000-0000-7000-8000-000000000039"))
        #expect(!read.setUp && read.repositories.isEmpty && read.computer == nil && read.template == nil && read.changed == nil && read.agentsFound.isEmpty)
        #expect(read.may == .init(change: false, setUp: true))
    }

    /// A change is sent over the tag it was read with, as `If-Match`, carrying only what it changes; its answer is the Environment
    /// changed, its template stale for the repository added.
    @Test func aChangeIsSentOverItsTagAndAnswersTheEnvironmentChanged() async throws {
        let (server, client) = served(try Exchange("environment-put", in: "wire"))
        let (changed, at) = try await client.read(try .changeEnvironment(channel: channel, EnvironmentChange(repositories: withWeb), tag: "9774e4831b84"))
        let request = try #require(await server.requests.first)
        #expect(request.method == .put && request.headers["If-Match"] == "9774e4831b84")
        #expect(changed.repositories == withWeb && changed.template?.stale == true && changed.computer?.applying == false && changed.tag == "de3de696850a" && at == Cursor(12))
    }

    @Test func aChangeOfTheSizeAloneSendsNoRepositories() throws {
        let change = EnvironmentChange(computer: .init(cpu: 8, memory: "16GB", disk: "100GB"))
        let body = try #require(try Endpoint.changeEnvironment(channel: channel, change, tag: "t").request.body)
        #expect(String(decoding: body, as: UTF8.self) == #"{"computer":{"cpu":8,"disk":"100GB","memory":"16GB"}}"#)
    }

    /// How many workspaces kept their old size is read, and the reader's own each with the server's reason; a template state this
    /// app does not know is kept as it came, and a field it does not know is not read.
    @Test func aStateOrAFieldThisAppDoesNotKnowBreaksNothing() async throws {
        let grown = try Exchange("environment", in: "wire").altered(at: ["template", "state"], to: "frozen").altered(at: ["template", "frost"], to: true)
            .altered(at: ["computer", "failed"], to: [["workspace": "t-1a2b3c4d", "reason": "The workspace is stopped."]]).altered(at: ["computer", "kept_old_size"], to: 3)
        let (_, client) = served(grown)
        let read = try await client.send(.environment(channel: channel))
        #expect(read.template?.state == .unknown("frozen"))
        #expect(read.computer?.kept == [.init(workspace: "t-1a2b3c4d", reason: "The workspace is stopped.")] && read.computer?.keptCount == 3)
    }

    /// An event says nothing of its reader: which of their own workspaces kept their old size stays as read while the event tells
    /// that some workspace still did, and goes once it tells none did (`kept_old_size` 0 or absent).
    @Test func anEventKeepsTheReadersOwnWorkspacesThatKeptTheirOldSizeOnlyWhileAnyDid() {
        let stopped = [ChannelEnvironment.Computer.Kept(workspace: "t-1a2b3c4d", reason: "The workspace is stopped.")]
        let sized = { (kept: Int?, failed: [ChannelEnvironment.Computer.Kept]?) in
            ChannelEnvironment(channelID: channel, setUp: true, computer: .init(cpu: 8, memory: "16GB", disk: "100GB", keptOldSize: kept, failed: failed), tag: "t")
        }
        let read = sized(2, stopped)
        #expect(sized(1, nil).keeping(read).computer?.kept == stopped)
        #expect(sized(0, nil).keeping(read).computer == .init(cpu: 8, memory: "16GB", disk: "100GB", keptOldSize: 0))
        #expect(sized(nil, nil).keeping(read).computer == .init(cpu: 8, memory: "16GB", disk: "100GB"))
    }

    @Test func aBuildIsReadByItsStepOfItsStepsByName() throws {
        let frame = try Goldens.object("wire/stream-environment-changed-building.json")
        let data = try #require(frame["data"] as? [String: Any])
        let object = try JSONSerialization.data(withJSONObject: try #require(data["object"]))
        let told = try SailJSON.decode(ChannelEnvironment.self, from: object, route: "GET /v1/stream")
        let build = try #require(told.template?.build)
        #expect(told.template?.state == .known(.building) && build.by == ada && build.step == 11 && build.steps == 18 && build.stepNames.count == 18 && build.endedAt == nil)
        #expect(told.template?.version == nil && told.template?.savedBy == nil && told.may == nil, "an event says nothing of its reader")
    }

    @Test func aSizeIsReadInWholeGigabytes() {
        #expect(["8GB", "8 gb", " 16GB "].map(ChannelEnvironment.Computer.gigabytes) == [8, 8, 16])
        #expect(["8192MB", "1TB", "GB", "eight GB"].allSatisfy { ChannelEnvironment.Computer.gigabytes($0) == nil })
    }
}
