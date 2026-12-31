import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailPanels
import SailSession
import Testing

/// The Cloud terminals list alone, over a server that answers `GET /v1/terminals` as it was recorded (its sessions asking something,
/// WIRE.md 4t) and a rename as a test says: grouping, the words a row is said by, what it asks of the person, the changes that read
/// again, and the person's own writes over a read.
@MainActor
@Suite struct CloudTerminalsModelTests {
    /// A server answering the terminals' read from `body` (changed by a test) and a rename by `rename`; it counts the reads.
    actor Server: Transport {
        var body: Data
        var reads = 0
        var renamed: [String] = []
        var refuse = false
        var held: CheckedContinuation<Void, Never>?
        var hold = false

        init(_ body: Data) {
            self.body = body
        }

        func set(_ body: Data) {
            self.body = body
        }

        func refusing() {
            refuse = true
        }

        func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
            if request.method == .get, request.path == "/v1/terminals" {
                reads += 1
                return HTTPResponse(status: 200, headers: ["seq": "1"], body: body)
            }
            if request.method == .patch {
                renamed.append(String(decoding: request.body ?? Data(), as: UTF8.self))
                if refuse {
                    let refusal = #"{"error":{"code":"forbidden","message":"Only its owner may title it.","schema_version":1},"schema_version":1}"#
                    return HTTPResponse(status: 403, body: Data(refusal.utf8))
                }
                let title = ((try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any])?["title"] as? String
                let answer = try? JSONSerialization.data(withJSONObject: ["session": "app-shell", "title": title as Any, "schema_version": 1])
                return HTTPResponse(status: 200, body: answer ?? Data())
            }
            throw .unreachable("no answer for \(request.route)")
        }

        func open(_ request: HTTPRequest) throws(SailError) -> HTTPStream {
            throw .unreachable("no stream \(request.route)")
        }
    }

    static func attention() throws -> Data {
        try Exchange("terminals-attention", in: "wire-next").body
    }

    static func plain() throws -> Data {
        try Exchange("terminals", in: "wire").body
    }

    /// The model reading `server`, its first read taken.
    static func model(_ server: Server, channels: [String: String] = ["00000000-0000-7000-8000-000000000047": "app"]) async -> CloudTerminalsModel {
        let model = CloudTerminalsModel()
        model.reach = { SailClient(transport: server, token: "t") }
        model.channelName = { channels[$0] }
        await model.refresh()?.value
        return model
    }

    @Test func noOneSignedInListsNothing() async {
        let model = CloudTerminalsModel()
        #expect(model.state == .signedOut && model.refresh() == nil && model.rows.isEmpty && model.wanting == 0)
    }

    @Test func theFirstReadSaysItLoadsAndTheRowsAreGroupedByComputer() async throws {
        let server = Server(try Self.plain())
        let model = CloudTerminalsModel()
        model.reach = { SailClient(transport: server, token: "t") }
        model.channelName = { _ in "app" }
        let read = model.refresh()
        #expect(model.state == .loading)
        await read?.value
        let group = try #require(model.groups.first)
        #expect(model.groups.count == 1 && group.title == "Fix the flaky upload test" && group.channelSaid == "# app")
        #expect(group.said == "# app › Fix the flaky upload test")
        #expect(group.rows.map(\.session) == ["app-claude", "app-shell", "app-held"])
    }

    @Test func aRowIsNamedByItsTitleElseWhatItRuns() async throws {
        let model = await Self.model(Server(try Self.plain()))
        let rows = Dictionary(uniqueKeysWithValues: model.rows.map { ($0.session, $0) })
        #expect(rows["app-claude"]?.title == "API server" && rows["app-claude"]?.runs == "Claude Code")
        #expect(rows["app-shell"]?.title == "Shell 2" && rows["app-shell"]?.given == nil, "the older unnamed shell is the first")
        #expect(rows["app-held"]?.title == "Shell")
        #expect(rows["app-claude"]?.program.family == .claudeCode, "what it was launched as")
        #expect(rows["app-held"]?.program.family == .codex, "the program the host reports in front")
        #expect(rows["app-held"]?.elsewhere == true && rows["app-held"]?.detail == "Open elsewhere")
        #expect(rows["app-shell"]?.elsewhere == false && rows["app-shell"]?.detail == nil)
        #expect(rows["app-claude"]?.detail == "Claude Code", "a titled row says what it runs")
    }

    @Test func aSessionHeldOnlyHereDoesNotSayOpenElsewhere() async throws {
        let model = await Self.model(Server(try Self.plain()))
        model.heldHere = { _, session in session == "app-held" }
        model.heldChanged()
        #expect(model.rows.first { $0.session == "app-held" }?.elsewhere == false)
    }

    @Test func whatASessionAsksOfThePersonIsReadFromTheHost() async throws {
        let model = await Self.model(Server(try Self.attention()))
        let wants = Dictionary(uniqueKeysWithValues: model.rows.map { ($0.session, $0.wants) })
        #expect(wants["app-claude"]??.reason == .blocked(.permission, "trust this folder"))
        #expect(wants["app-claude"]??.mark == .needsYou && wants["app-claude"]??.said == "Needs permission")
        #expect(wants["app-shell"]??.reason == .notification(title: "Codex", body: "Approval requested"))
        #expect(wants["app-held"]??.mark == .bell && wants["app-held"]??.said == "Wants you")
        #expect(model.wanting == 3)
    }

    @Test func aSessionThatOnlyFinishedDoesNotWantThePerson() {
        #expect(CloudTerminalsModel.Wants(reason: .done("Built"), at: .now).wantsYou == false)
        #expect(CloudTerminalsModel.Wants(reason: .failed("Build failed"), at: .now).mark == .failed)
        #expect(CloudTerminalsModel.Wants(reason: .bell, at: .now).wantsYou)
    }

    @Test func aKindThisAppDoesNotKnowAsksNothing() {
        let wire = SessionAttention(kind: .unknown("shout"), at: .now)
        #expect(CloudTerminalsModel.Wants(wire) == nil)
    }

    @Test func aSessionShownToThePersonAsksNoMoreUntilItAsksAgain() async throws {
        let server = Server(try Self.attention())
        let model = await Self.model(server)
        let id = CloudTerminalsModel.id(thread: "00000000-0000-7000-8000-000000000046", session: "app-claude")
        model.markSeen(id)
        #expect(model.row(id)?.wants == nil && model.wanting == 2)
        await model.refresh()?.value
        #expect(model.row(id)?.wants == nil, "the read that still carries it, taken before the host cleared it")
        let again = try String(decoding: Self.attention(), as: UTF8.self).replacingOccurrences(of: "2026-11-27T09:00:00.000Z", with: "2026-11-27T09:30:00.000Z")
        await server.set(Data(again.utf8))
        await model.refresh()?.value
        #expect(model.row(id)?.wants?.said == "Needs permission", "a later ask is heard")
    }

    @Test func whatWasSeenIsComparedByTheHostsTimeNotThisDevicesClock() async throws {
        let id = CloudTerminalsModel.id(thread: "00000000-0000-7000-8000-000000000046", session: "app-claude")
        // An ask the host dates far ahead of this device's clock (a slow clock here) is still the one seen.
        let ahead = try String(decoding: Self.attention(), as: UTF8.self).replacingOccurrences(of: "2026-11-27T09:00:00.000Z", with: "2099-01-01T00:00:00.000Z")
        let server = Server(Data(ahead.utf8))
        let model = await Self.model(server)
        model.markSeen(id)
        #expect(model.row(id)?.wants == nil)
        await model.refresh()?.value
        #expect(model.row(id)?.wants == nil, "the same ask, read again")
        // A newer ask than the one seen is heard though this device's clock is past both (a fast clock here).
        let newer = ahead.replacingOccurrences(of: "2099-01-01T00:00:00.000Z", with: "2099-01-01T00:05:00.000Z")
        await server.set(Data(newer.utf8))
        await model.refresh()?.value
        #expect(model.row(id)?.wants?.said == "Needs permission")
    }

    @Test func aChangeOfComputersOrTerminalSessionsOrTheConnectionReadsAgainAndNothingElseDoes() async throws {
        let server = Server(try Self.plain())
        let model = await Self.model(server)
        #expect(await server.reads == 1)
        for kind: SessionStore.Changed in [.terminals, .computers, .connection] {
            await model.told(kind)?.value
        }
        #expect(await server.reads == 4)
        #expect(model.told([.spoken, .me, .inbox]) == nil)
        #expect(await server.reads == 4)
    }

    @Test func aReadThatFailsSaysWhy() async throws {
        let model = CloudTerminalsModel()
        model.reach = { SailClient(transport: Server(Data()), token: "t") }
        await model.refresh()?.value
        guard case .failed = model.state else { Issue.record("expected a failed read, got \(model.state)"); return }
    }

    @Test func theNewestReadStandsOverAnOlderOne() async throws {
        let server = Server(try Self.plain())
        let model = await Self.model(server)
        let older = model.refresh()
        await server.set(Data(#"{"terminals":[],"schema_version":1}"#.utf8))
        let newer = model.refresh()
        await newer?.value
        await older?.value
        #expect(model.rows.isEmpty && model.state == .listed([]))
    }

    @Test func aComputerThatRunsWithNoSessionIsWhereANewOneStartsAndIsNotListed() async throws {
        let empty = #"{"terminals":[{"channel_id":"c1","computer":{"state":"running"},"sessions":[],"thread_id":"t1","thread_state":"quiet","title":"Empty"}],"schema_version":1}"#
        let model = await Self.model(Server(Data(empty.utf8)))
        #expect(model.groups.isEmpty && model.computers.map(\.id) == ["t1"])
    }

    @Test func aRenameShowsAtOnceAndIsKeptWhereTheServerTakesIt() async throws {
        let server = Server(try Self.plain())
        let model = await Self.model(server)
        let id = CloudTerminalsModel.id(thread: "00000000-0000-7000-8000-000000000046", session: "app-shell")
        let sending = model.rename(id, to: "  Deploys  ")
        #expect(model.row(id)?.title == "Deploys")
        await sending?.value
        #expect(model.row(id)?.title == "Deploys" && model.refused == nil)
        #expect(await server.renamed.count == 1)
    }

    @Test func aRenameTheServerRefusesIsTakenBackAndSaid() async throws {
        let server = Server(try Self.plain())
        await server.refusing()
        let model = await Self.model(server)
        let id = CloudTerminalsModel.id(thread: "00000000-0000-7000-8000-000000000046", session: "app-shell")
        await model.rename(id, to: "Deploys")?.value
        #expect(model.row(id)?.title == "Shell 2")
        #expect(model.refused?.row == id && model.refused?.why.contains("Only its owner may title it.") == true)
        model.dismissRefusal()
        #expect(model.refused == nil)
    }

    @Test func aTitleItAlreadyShowsSendsNothing() async throws {
        let server = Server(try Self.plain())
        let model = await Self.model(server)
        let id = CloudTerminalsModel.id(thread: "00000000-0000-7000-8000-000000000046", session: "app-shell")
        #expect(model.rename(id, to: "Shell 2") == nil && model.rename(id, to: "   ") == nil)
        #expect(await server.renamed.isEmpty)
    }

    @Test func aTitleIsComparedWithTheWordsTheListShowedItBy() async throws {
        let answer = Server(try Self.plain())
        let model = await Self.model(answer)
        let id = CloudTerminalsModel.id(thread: "00000000-0000-7000-8000-000000000046", session: "app-shell")
        #expect(model.row(id)?.title == "Shell 2" && model.rename(id, to: "Shell", shown: "Shell") == nil)
        await model.rename(id, to: "Shell 2", shown: "Shell")?.value
        #expect(model.row(id)?.given == "Shell 2" && model.refused == nil)
        #expect(await answer.renamed == [#"{"title":"Shell 2"}"#])
    }

    @Test func aSessionTheClientEndedLeavesTheListAtOnce() async throws {
        let server = Server(try Self.plain())
        let model = await Self.model(server)
        let id = CloudTerminalsModel.id(thread: "00000000-0000-7000-8000-000000000046", session: "app-shell")
        model.ended(id)
        #expect(model.row(id) == nil && model.rows.count == 2)
    }

    @Test func aProgramAndAFolderAnAttachedSessionReportsShowAtOnce() async throws {
        let model = await Self.model(Server(try Self.plain()))
        let thread = "00000000-0000-7000-8000-000000000046"
        model.ran("claude", "", thread: thread, session: "app-shell")
        model.cwd("/home/sam/work/app", thread: thread, session: "app-shell")
        let row = try #require(model.row(CloudTerminalsModel.id(thread: thread, session: "app-shell")))
        #expect(row.program.family == .claudeCode && row.folder == "app" && row.title == "app" && row.detail == "Shell", "named by its folder, saying what runs")
    }

    @Test func unnamedSessionsOfOneComputerAreNumberedOldestFirstAndNamedByTheirFolder() async throws {
        let sessions = (1 ... 3).map { n in
            #"{"name":"s\#(n)","opener":"sam","attached":0,"command":["bash"],"created_at":"2026-11-27T09:0\#(n):00.000Z"}"#
        }.joined(separator: ",")
        let body = #"{"terminals":[{"channel_id":"c","computer":{"state":"running"},"sessions":[\#(sessions)],"thread_id":"t","title":"T"}],"schema_version":1}"#
        let model = await Self.model(Server(Data(body.utf8)))
        #expect(model.rows.map(\.title) == ["Shell", "Shell 2", "Shell 3"], "the list keeps the server's order; the numbers follow age")
        model.cwd("/home/sam/app", thread: "t", session: "s3")
        model.cwd("/srv/app", thread: "t", session: "s2")
        #expect(model.rows.map(\.title) == ["Shell", "app", "app 2"], "two in one folder name are numbered, oldest first")
        let again = CloudTerminalsModel.id(thread: "t", session: "s1")
        model.cwd("/home/sam/app", thread: "t", session: "s1")
        #expect(model.row(again)?.title == "app" && model.row(CloudTerminalsModel.id(thread: "t", session: "s2"))?.title == "app 2")
        #expect(model.row(CloudTerminalsModel.id(thread: "t", session: "s3"))?.title == "app 3")
    }

    @Test func aThreadsStateIsItsHeadsGlyph() {
        #expect(CloudTerminalsModel.status(.known(.quiet)) == nil && CloudTerminalsModel.status(nil) == nil)
        #expect(CloudTerminalsModel.status(.unknown("novel")) == nil)
        #expect(CloudTerminalsModel.status(.known(.needsYou)) != nil)
    }
}
