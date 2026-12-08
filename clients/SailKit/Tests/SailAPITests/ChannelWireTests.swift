import Foundation
import SailAPI
import SailKitTestSupport
import Testing

private let channel = "00000000-0000-7000-8000-000000000001"
private let thread = "00000000-0000-7000-8000-000000000002"
private let (ada, bob) = ("fde_00000000000000000000000000000001", "fde_00000000000000000000000000000002")
private let instant = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-11T09:00:00.656Z")) ?? .distantPast

private func recorded(_ name: String) throws -> Exchange {
    try Exchange(name, in: "wire")
}

private func served(_ exchange: Exchange) -> (RecordedServer, SailClient) {
    let server = RecordedServer([exchange])
    return (server, SailClient(transport: server, token: "tok"))
}

private func wrote(_ value: some Encodable) throws -> Data {
    try SailJSON.encode(value)
}

/// The call this client makes for each recorded exchange of the wire, by the golden's name, and
/// the answer it read written back as JSON: a key the answer holds and the model does not is a key
/// this does not write back.
private let wireCalls: [String: @Sendable (SailClient) async throws -> Data] = [
    "me": { try wrote(try await $0.send(.me)) },
    "channel-created": { try wrote(try await $0.send(.createChannel("app", clientID: ClientID(rawValue: "ch-app")))) },
    "channel-read": { try wrote(try await $0.send(.readChannel(channel))) },
    "channel-members": { try wrote(try await $0.send(.members(channel: channel))) },
    "channel-member-added": { try wrote(try await $0.send(.addMember(bob, channel: channel))) },
    "channel-member-removed": { _ = try await $0.send(.removeMember(bob, channel: channel)); return Data() },
    "channel-threads": { try wrote(try await $0.send(.threads(channel: channel, limit: 50))) },
    "thread-created": {
        try wrote(try await $0.send(.startThread(
            channel: channel, clientID: ClientID(rawValue: "th-1"), title: "Launch checklist", text: "Ready to ship.", visibility: .channel
        )))
    },
    "thread-participant-added": { try wrote(try await $0.send(.addParticipant(bob, thread: thread))) },
    "thread-participant-removed": { try wrote(try await $0.send(.removeParticipant(bob, thread: thread))) },
    "thread-read": { try wrote(try await $0.send(.readThread(thread, through: 1))) },
    "thread-messages": { try wrote(try await $0.send(.messages(thread: thread, limit: 50))) },
    "message-posted": { try wrote(try await $0.send(.postMessage("Tests are green.", thread: thread, clientID: ClientID(rawValue: "msg-2"), when: .now))) },
    "message-posted-again": { try wrote(try await $0.send(.postMessage("Tests are green.", thread: thread, clientID: ClientID(rawValue: "msg-2"), when: .now))) },
]

private let refusals: [String: (code: ErrorCode, call: @Sendable (SailClient) async throws -> Void)] = [
    "refusal-client-id-reused": (.conflict, { _ = try await $0.send(.postMessage("Different body.", thread: thread, clientID: ClientID(rawValue: "msg-2"), when: .now)) }),
    "refusal-not-found": (.notFound, { _ = try await $0.send(.members(channel: channel)) }),
]

private func the(_ thread: ChannelThread.Last, read: Int, participants: [String]) -> ChannelThread {
    ChannelThread(
        id: "00000000-0000-7000-8000-000000000002", clientID: ClientID(rawValue: "th-1"), channelID: channel, title: "Launch checklist",
        visibility: .known(.channel), owner: ada, participants: participants, last: thread, lastReadSeq: read,
        computer: .init(kind: .known(.none), state: .known(.none)), createdAt: instant
    )
}

private let ready = ChannelThread.Last(seq: 1, author: ada, text: "Ready to ship.", at: instant)
private let green = ChannelThread.Last(seq: 2, author: ada, text: "Tests are green.", at: instant)
private let app = Channel(id: channel, name: "app", agentsPaused: false, unread: false)

private func message(_ seq: Int, _ text: String, clientID: String) -> ChannelMessage {
    ChannelMessage(
        id: "\(thread).\(seq)", clientID: ClientID(rawValue: clientID), threadID: thread, seq: seq, author: ada, at: instant,
        kind: .known(.text), text: text
    )
}

@Suite struct ChannelWireTests {
    @Test func everyRecordedExampleOfTheWireIsOneThisClientMakes() throws {
        #expect(Set(wireCalls.keys).union(refusals.keys) == Set(try Goldens.names(in: "wire")))
    }

    @Test(arguments: wireCalls.keys.sorted())
    func theClientSendsTheRecordedRequestAndReadsEveryKeyOfItsAnswer(name: String) async throws {
        let exchange = try recorded(name)
        let (server, client) = served(exchange)
        let call = try #require(wireCalls[name])
        let answer = try await call(client)
        let request = try #require(await server.requests.first)
        #expect(request.method.rawValue == exchange.method)
        #expect(request.path == exchange.path)
        #expect(request.headers["Authorization"] == "Bearer tok")
        #expect(try json(request.body) == json(exchange.requestBody))
        #expect((200 ..< 300).contains(exchange.status))
        guard !exchange.body.isEmpty else { #expect(answer.isEmpty); return }
        let envelope = try #require(try json(exchange.body))
        #expect(envelope["schema_version"] as? Int == 1)
        #expect(try json(answer) == json(try exchange.altered(at: ["schema_version"], to: nil).body), "\(name) holds a key this client drops")
    }

    @Test func aKeyTheModelDoesNotHoldIsSeenAsADifference() async throws {
        let grown = try recorded("thread-created").altered(at: ["pinned"], to: true)
        let (_, client) = served(grown)
        let read = try await wrote(client.send(.startThread(channel: channel, clientID: ClientID(rawValue: "th-1"), title: "t", text: "t")))
        #expect(try json(read) != json(try grown.altered(at: ["schema_version"], to: nil).body))
    }

    @Test(arguments: refusals.keys.sorted())
    func aRefusalIsTheServersOwnWords(name: String) async throws {
        let exchange = try recorded(name)
        let (_, client) = served(exchange)
        let expected = try #require(refusals[name])
        do {
            try await expected.call(client)
            Issue.record("\(name) was not refused")
        } catch let SailError.refused(refusal) {
            let said = try #require(try json(exchange.body)?["error"] as? [String: Any])
            #expect(refusal.code == .known(expected.code))
            #expect(refusal.message == said["message"] as? String)
            #expect(refusal.fieldErrors.isEmpty)
        }
    }

    @Test func theCallersChannelsAndTheServerAreRead() async throws {
        let (_, client) = served(try recorded("me"))
        let (me, cursor) = try await client.read(.me)
        #expect(me == Me(
            person: .init(id: bob, name: "Bob"), server: .init(id: "00000000000000000000000000000001"),
            channels: [Channel(id: channel, name: "app", agentsPaused: false, unread: true)], inboxOpen: 0
        ))
        #expect(cursor == Cursor(7))
    }

    @Test func aMadeOrReadChannelIsTheChannel() async throws {
        for name in ["channel-created", "channel-read"] {
            let (_, client) = served(try recorded(name))
            let made = try await name == "channel-created"
                ? client.send(.createChannel("app", clientID: ClientID(rawValue: "ch-app")))
                : client.send(.readChannel(channel))
            #expect(made == app, "\(name)")
        }
    }

    @Test func theMembersAreReadWithTheCursorTheyAreTrueAt() async throws {
        let (_, client) = served(try recorded("channel-members"))
        let (members, cursor) = try await client.read(.members(channel: channel))
        #expect(members == MemberList(members: [
            Member(channelID: channel, kind: .known(.person), id: ada, name: "Ada Lovelace", left: false),
            Member(channelID: channel, kind: .known(.person), id: bob, name: "Bob", left: false),
        ]))
        #expect(cursor == Cursor(3))
    }

    @Test func anAddedMemberIsTheMember() async throws {
        let (_, client) = served(try recorded("channel-member-added"))
        let member = try await client.send(.addMember(bob, channel: channel))
        #expect(member == Member(channelID: channel, kind: .known(.person), id: bob, name: "Bob", left: false))
    }

    @Test func aRemovedMemberAnswersNothing() async throws {
        let (_, client) = served(try recorded("channel-member-removed"))
        #expect(try await client.send(.removeMember(bob, channel: channel)) == NoContent())
    }

    @Test func aPageOfThreadsIsReadWithItsLastAndWhatTheCallerHasRead() async throws {
        let (_, client) = served(try recorded("channel-threads"))
        let (page, cursor) = try await client.read(.threads(channel: channel, limit: 50))
        #expect(page == ThreadPage(threads: [the(green, read: 0, participants: [ada, bob])]))
        #expect(try #require(page.threads.first).isUnread)
        #expect(cursor == Cursor(7))
    }

    @Test func aPageOfThreadsNamesThePageAfterItWhenThereIsOneAndTheNextIsAskedByIt() async throws {
        let (_, client) = served(try recorded("channel-threads").altered(at: ["next"], to: "t.9"))
        #expect(try await client.send(.threads(channel: channel, limit: 50)).next == "t.9")
        #expect(Endpoint.threads(channel: channel, before: "t.9", limit: 50).request.path == "/v1/channels/\(channel)/threads?before=t.9&limit=50")
        #expect(Endpoint.messages(thread: thread, beforeSeq: 2, limit: 50).request.path == "/v1/threads/\(thread)/messages?before_seq=2&limit=50")
    }

    @Test func aStartedThreadIsReadBeginningWithItsFirstMessageRead() async throws {
        let (_, client) = served(try recorded("thread-created"))
        let started = try await client.send(.startThread(
            channel: channel, clientID: ClientID(rawValue: "th-1"), title: "Launch checklist", text: "Ready to ship.", visibility: .channel
        ))
        #expect(started == the(ready, read: 1, participants: [ada]))
        #expect(!started.isUnread)
    }

    @Test func theParticipantsOfAThreadAreWhatTheAnswerSays() async throws {
        let (_, adding) = served(try recorded("thread-participant-added"))
        #expect(try await adding.send(.addParticipant(bob, thread: thread)) == the(ready, read: 1, participants: [ada, bob]))
        let (_, removing) = served(try recorded("thread-participant-removed"))
        #expect(try await removing.send(.removeParticipant(bob, thread: thread)) == the(green, read: 2, participants: [ada]))
    }

    @Test func aThreadReadThroughAMessageAnswersWhatIsLeftUnread() async throws {
        let (_, client) = served(try recorded("thread-read"))
        let read = try await client.send(.readThread(thread, through: 1))
        #expect(read == the(green, read: 1, participants: [ada, bob]))
        #expect(read.isUnread)
    }

    @Test func aPageOfMessagesIsReadInTheOrderSentWithNoHoleInItsSeq() async throws {
        let (_, client) = served(try recorded("thread-messages"))
        let (page, cursor) = try await client.read(.messages(thread: thread, limit: 50))
        #expect(page == MessagePage(messages: [message(2, "Tests are green.", clientID: "msg-2"), message(1, "Ready to ship.", clientID: "th-1")]))
        let seqs = page.messages.map(\.seq)
        #expect(zip(seqs, seqs.dropFirst()).allSatisfy { $0 - $1 == 1 } && seqs.last == 1)
        #expect(cursor == Cursor(7))
    }

    @Test func aPostedMessageIsTheSameMessageWhenItIsSentAgain() async throws {
        let sent = message(2, "Tests are green.", clientID: "msg-2")
        for name in ["message-posted", "message-posted-again"] {
            let (_, client) = served(try recorded(name))
            #expect(try await client.send(.postMessage("Tests are green.", thread: thread, clientID: ClientID(rawValue: "msg-2"), when: .now)) == sent)
        }
    }

    @Test func aMessageSentAgainIsTheSameRequestAndWhenItWaitsForTheStepItSaysSo() throws {
        let id = ClientID()
        let first = try Endpoint.postMessage("hi", thread: thread, clientID: id, when: .afterThisStep).request
        #expect(first == (try Endpoint.postMessage("hi", thread: thread, clientID: id, when: .afterThisStep).request))
        #expect(try json(first.body) == ["client_id": id.rawValue, "text": "hi", "when": "after_this_step"])
    }

    @Test func aNewClientIDIsOneTheServerTakesAndNeverTheSameTwice() {
        let (first, second) = (ClientID(), ClientID())
        #expect(first != second)
        #expect(first.rawValue.count <= 64 && first.rawValue.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) })
    }

    @Test func anAnswerWithNoCursorIsRefusedAsUnreadable() async throws {
        let (_, client) = served(try recorded("channel-members").withoutCursor)
        await #expect(throws: SailError.undecodable(Undecodable(route: "GET /v1/channels/\(channel)/members", field: "Seq", reason: "the header is missing or not a number"))) {
            _ = try await client.read(.members(channel: channel))
        }
    }

    @Test func aVisibilityThisClientDoesNotKnowIsKept() async throws {
        let (_, client) = served(try recorded("thread-created").altered(at: ["visibility"], to: "secret"))
        let started = try await client.send(.startThread(channel: channel, clientID: ClientID(rawValue: "th-1"), title: "t", text: "t"))
        #expect(started.visibility == .unknown("secret"))
    }

    @Test func aMemberKindAndAHarnessThisClientDoesNotKnowAreKept() async throws {
        let members = try recorded("channel-members")
        let known = try await send(members.altered(at: ["members", 0, "harness"], to: "codex").altered(at: ["members", 0, "for_person"], to: bob))
        #expect(known.members[0].harness == .known(.codex) && known.members[0].forPerson == bob && known.members[1].harness == nil)
        let newer = try await send(members.altered(at: ["members", 1, "kind"], to: "bot").altered(at: ["members", 1, "harness"], to: "gemini"))
        #expect(newer.members[1].kind == .unknown("bot") && newer.members[1].harness == .unknown("gemini"))
    }

    @Test func everyHarnessIsKnown() async throws {
        for harness in ["claude-code", "codex", "antigravity"] {
            let listed = try await send(try recorded("channel-members").altered(at: ["members", 0, "harness"], to: harness))
            #expect(listed.members[0].harness == .known(try #require(Member.Harness(rawValue: harness))), "\(harness)")
        }
    }

    @Test func aMessageKindThisClientDoesNotKnowIsKept() async throws {
        let (_, client) = served(try recorded("thread-messages").altered(at: ["messages", 0, "kind"], to: "poll"))
        #expect(try await client.send(.messages(thread: thread, limit: 50)).messages[0].kind == .unknown("poll"))
        for kind in ChannelMessage.Kind.allCases {
            let (_, client) = served(try recorded("thread-messages").altered(at: ["messages", 0, "kind"], to: kind.rawValue))
            #expect(try await client.send(.messages(thread: thread, limit: 50)).messages[0].kind == .known(kind))
        }
    }

    @Test func aComputerKindAndStateThisClientDoesNotKnowAreKept() async throws {
        let (_, client) = served(try recorded("thread-created").altered(at: ["computer"], to: ["kind": "vm", "state": "paused", "template_version": "3"]))
        let computer = try await client.send(.startThread(channel: channel, clientID: ClientID(rawValue: "th-1"), title: "t", text: "t")).computer
        #expect(computer == .init(kind: .unknown("vm"), state: .unknown("paused"), templateVersion: "3"))
    }

    private func send(_ exchange: Exchange) async throws -> MemberList {
        try await served(exchange).1.send(.members(channel: channel))
    }
}

private extension Exchange {
    var withoutCursor: Exchange {
        Exchange(method: method, path: path, status: status, body: body)
    }
}
