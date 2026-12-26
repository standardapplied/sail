import Foundation
import SailAPI
import SailKitTestSupport
import Testing

private let channel = "00000000-0000-7000-8000-000000000022"
private let (shipping, testing) = ("00000000-0000-7000-8000-000000000021", "00000000-0000-7000-8000-000000000020")
private let (ada, bob) = ("fde_00000000000000000000000000000001", "fde_00000000000000000000000000000002")
private let instant = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-11T09:00:00.656Z")) ?? .distantPast
private let limit = ChannelThread.BoardTask.Limit(usd: 5, seconds: 3600)

private func served(_ name: String) throws -> SailClient {
    SailClient(transport: RecordedServer([try Exchange(name, in: "wire")]), token: "tok")
}

/// The tasks and the board as the server records them (its `TaskWireGoldens`), each read to the value it holds.
@Suite struct BoardWireTests {
    @Test func aThreadPutOnTheBoardIsReadyFromNowWithTheCallerAccountableAndItsLimit() async throws {
        let (put, at) = try await served("task-put").read(try .changeTask(shipping, TaskChange(limit: limit)))
        #expect(put.id == shipping && put.title == "Ship board" && at == Cursor(11))
        #expect(put.task == .init(stage: .known(.ready), stageAt: instant, accountable: ada, limit: limit))
    }

    /// A claim answers the thread claimed; its token, which a person's writes do without, is not kept, and a person's claim names no
    /// time it lapses.
    @Test func aClaimAnswersTheThreadClaimedAgainUnderTheSameClientID() async throws {
        for name in ["task-claimed", "task-claim-retried"] {
            let (claimed, at) = try await served(name).read(try .claimTask(shipping, clientID: ClientID(rawValue: "claim-1")))
            #expect(at == Cursor(15), "\(name)")
            #expect(claimed.task == .init(stage: .known(.inProgress), stageAt: instant, accountable: ada, claimant: bob, claimedAt: instant, limit: limit), "\(name)")
        }
    }

    @Test func aReleaseSendsNoTokenAndAnswersTheThreadReadyAgain() async throws {
        let request = try Endpoint.releaseClaim(shipping).request
        #expect(request.path == "/v1/threads/\(shipping)/task:release" && request.body == Data("{}".utf8))
        let released = try await served("task-released").send(try .releaseClaim(shipping))
        #expect(released.task == .init(stage: .known(.ready), stageAt: instant.addingTimeInterval(3600), accountable: ada, limit: limit))
    }

    @Test func aTaskTakenOffTheBoardAnswersItsThreadWithNoTaskAndSailsNoteLast() async throws {
        let (removed, at) = try await served("task-removed").read(.removeTask(testing))
        #expect(removed.id == testing && removed.task == nil && removed.activity == 35 && at == Cursor(40))
        #expect(removed.last.author == "sail")
    }

    @Test func aPageOfTheBoardListsEachCardWithWhatItIsStillBlockedByAndNamesThePageAfter() async throws {
        let (page, at) = try await served("board").read(.board(channel: channel, limit: 1))
        #expect(page.cards.map(\.thread.id) == [testing] && page.cards.map(\.blockedBy) == [[shipping]] && at == Cursor(13))
        #expect(page.cards.first?.thread.task == .init(stage: .known(.ready), stageAt: instant, accountable: ada, waitsFor: [shipping]))
        let next = try #require(page.next)
        let after = try await served("board-next-page").send(.board(channel: channel, before: next, limit: 1))
        #expect(after.cards.map(\.thread.id) == [shipping] && after.cards.map(\.blockedBy) == [[]] && after.next == nil)
    }

    /// The tasks of every channel come in the board's order whatever their channel, each page naming everyone its cards name, and
    /// the page after names its own (WIRE.md 4n).
    @Test func thePagesOfEveryChannelsTasksNameEveryoneTheirCardsName() async throws {
        let (page, at) = try await served("tasks").read(.tasks(limit: 2))
        #expect(page.cards.map(\.thread.channelID) == ["00000000-0000-7000-8000-000000000048", "00000000-0000-7000-8000-000000000050"] && at == Cursor(26))
        #expect(page.people == [.init(id: ada, name: "Ada Lovelace"), .init(id: bob, name: "Bob"), .init(id: "fde_00000000000000000000000000000003", name: "Carol")])
        let named = Set(page.people?.map(\.id) ?? [])
        #expect(page.cards.compactMap(\.thread.task).allSatisfy { named.contains($0.accountable) && $0.claimant.map(named.contains) != false })
        let next = try #require(page.next)
        let after = try await served("tasks-next-page").send(.tasks(before: next, limit: 2))
        #expect(after.cards.first?.thread.task?.claimant == bob && after.people?.map(\.name) == ["Ada Lovelace", "Bob"] && after.next == nil)
    }

    /// The claimant moves their task with no token: their claim is theirs by who they are.
    @Test func theClaimantMovesTheirTaskWithNoTokenAndItsStageSaysWhen() async throws {
        let (moved, at) = try await served("task-changed").read(try .changeTask(shipping, TaskChange(stage: .inReview)))
        #expect(moved.task == .init(stage: .known(.inReview), stageAt: instant.addingTimeInterval(3600), accountable: ada, limit: limit) && at == Cursor(22))
    }

    @Test func aChangeToATaskSendsOnlyWhatItAsks() throws {
        let asked = TaskChange(stage: .inReview, accountable: bob, needs: ChannelThread.BoardTask.nobody, waitsFor: [testing], limit: limit)
        let request = try Endpoint.changeTask(shipping, asked).request
        #expect(request.method == .put && request.path == "/v1/threads/\(shipping)/task")
        let body = try #require(try JSONSerialization.jsonObject(with: request.body ?? Data()) as? NSDictionary)
        #expect(body == ["stage": "in_review", "accountable": bob, "needs": "nobody", "waits_for": [testing], "limit": ["usd": 5, "seconds": 3600]] as NSDictionary)
        #expect(try Endpoint.changeTask(shipping, TaskChange()).request.body == Data("{}".utf8))
    }

    @Test func aTakeOverIsAClaimThatSaysSo() throws {
        let request = try Endpoint.claimTask(shipping, clientID: ClientID(rawValue: "take-1"), takeOver: true).request
        #expect(request.path == "/v1/threads/\(shipping)/task:claim")
        #expect(try JSONSerialization.jsonObject(with: request.body ?? Data()) as? NSDictionary == ["client_id": "take-1", "take_over": true] as NSDictionary)
    }

    @Test func aRefusalOfATaskIsTheServersOwnWords() async throws {
        let refusals: [(String, String, @Sendable (SailClient) async throws -> Void)] = [
            ("refusal-task-claimed", "Bob holds this task.", { _ = try await $0.send(try .claimTask(shipping, clientID: ClientID(rawValue: "claim-2"))) }),
            ("refusal-task-move", "A task that is ready cannot be moved to in_review.", { _ = try await $0.send(try .changeTask(shipping, TaskChange(stage: .inReview))) }),
        ]
        for (name, words, call) in refusals {
            await #expect(throws: SailError.refused(Refusal(code: .known(.conflict), message: words)), "\(name)") { try await call(served(name)) }
        }
    }
}
