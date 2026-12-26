import Foundation
import SailAPI
import SailKitTestSupport
import Synchronization
import Testing

/// An artifact as the server writes one (`ArtifactStore.Artifact.toWire()`, WIRE.md section 4za): no golden of the Artifacts Library is
/// recorded yet, so its shape is the server's code's, and every key it writes but `meta` and `content_url` is read.
func artifactJSON(
    id: String = "art_q1", title: String = "Q1 model", kind: String = "sheet", size: Int = 48_213, thread: String? = "00000000-0000-7000-8000-000000000002",
    updated: String = "2026-11-27T09:00:00.000Z", owner: String = "fde_00000000000000000000000000000001", sourceURL: String? = nil
) -> [String: Any] {
    var object: [String: Any] = [
        "id": id, "title": title, "kind": kind, "mime_type": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "filename": "q1-model.xlsx", "content_hash": String(repeating: "a", count: 64), "size_bytes": size, "scope": "thread",
        "channel_id": "00000000-0000-7000-8000-000000000001", "owner_id": owner, "created_by": owner,
        "content_url": "/v1/artifacts/\(id)/content", "created_at": "2026-11-27T09:00:00.000Z", "updated_at": updated,
    ]
    object["thread_id"] = thread
    object["source_url"] = sourceURL
    return object
}

/// A transport that answers one streamed request as it is told, and keeps what it was sent.
private final class OneStream: Transport {
    let sent = Mutex<[HTTPRequest]>([])
    private let status: Int
    private let headers: [String: String]
    private let chunks: [[UInt8]]
    private let breaks: Bool
    private let hangs: Bool

    init(status: Int = 200, headers: [String: String] = [:], chunks: [[UInt8]] = [], breaks: Bool = false, hangs: Bool = false) {
        (self.status, self.headers, self.chunks, self.breaks, self.hangs) = (status, headers, chunks, breaks, hangs)
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        throw .unreachable("only a stream is answered")
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        sent.withLock { $0.append(request) }
        let (chunks, breaks, hangs) = (chunks, breaks, hangs)
        return HTTPStream(status: status, headers: headers, body: AsyncThrowingStream { body in
            for chunk in chunks { body.yield(chunk) }
            if !hangs { body.finish(throwing: breaks ? URLError(.networkConnectionLost) : nil) }
        })
    }
}

/// How many bytes a download has told, read from the test.
private final class Arrived: Sendable {
    let count = Mutex(0)
}

@Suite struct ArtifactsWireTests {
    private let thread = "00000000-0000-7000-8000-000000000002"

    private func page(_ body: [String: Any]) throws -> HTTPResponse {
        HTTPResponse(status: 200, headers: ["seq": "9"], body: try JSONSerialization.data(withJSONObject: body.merging(["schema_version": 1]) { $1 }))
    }

    @Test func aThreadsArtifactsAreAskedAPageAtATimeAndReadWithTheirNextCursor() throws {
        #expect(Endpoint.artifacts(thread: thread, limit: 50).request.route == "GET /v1/threads/\(thread)/artifacts?limit=50")
        #expect(Endpoint.artifacts(thread: thread, cursor: "1764234000000:art_q1", limit: 50).request.route == "GET /v1/threads/\(thread)/artifacts?limit=50&cursor=1764234000000%3Aart_q1")
        let read = try Endpoint.artifacts(thread: thread).decode(try page(["artifacts": [artifactJSON()], "next_cursor": "1764234000000:art_q1"]))
        let artifact = try #require(read.artifacts.first)
        #expect(read.next == "1764234000000:art_q1")
        #expect(artifact.id == "art_q1" && artifact.kind == .known(.sheet) && artifact.scope == .known(.thread) && artifact.sizeBytes == 48_213)
        #expect(artifact.threadID == thread && artifact.ownerID == "fde_00000000000000000000000000000001" && artifact.sourceURL == nil)
        #expect(try Endpoint.artifacts(thread: thread).decode(try page(["artifacts": []])).next == nil, "the last page names no next")
    }

    /// Every artifact the person may see, newest change first, is the same route with no query (WIRE.md 4za, 4zs): its recorded
    /// first and next pages decode with `next_cursor` and carry company, channel, and thread scopes in `updated_at DESC` order.
    @Test func everyArtifactIsAskedWithNoQueryAPageAtATime() async throws {
        #expect(Endpoint.artifacts(limit: 50).request.route == "GET /v1/artifacts?limit=50")
        #expect(Endpoint.artifacts(cursor: "1764234000000:art_q1", limit: 50).request.route == "GET /v1/artifacts?limit=50&cursor=1764234000000%3Aart_q1")
        let first = try Exchange("artifacts-first-page", in: "wire-next")
        let next = try Exchange("artifacts-next-page", in: "wire-next")
        let (page1, seq1) = try await SailClient(transport: RecordedServer([first]), token: "tok").read(.artifacts(limit: 2))
        #expect(page1.artifacts.map(\.title) == ["Company style guide", "Q1 revenue forecast"])
        #expect(page1.artifacts.map(\.scope) == [.known(.company), .known(.channel)] && seq1 > Cursor(0))
        let cursor = try #require(page1.next)
        let (page2, seq2) = try await SailClient(transport: RecordedServer([next]), token: "tok").read(.artifacts(cursor: cursor, limit: 2))
        #expect(page2.artifacts.map(\.title) == ["Launch checklist"] && page2.artifacts.map(\.scope) == [.known(.thread)])
        #expect(page2.next == nil && seq2 == seq1)
    }

    @Test func everyKeyTheServerWritesButItsMetaAndContentURLIsWrittenBack() throws {
        let object = artifactJSON(sourceURL: "https://drive.example.com/d/1")
        let artifact = try SailJSON.decode(Artifact.self, from: JSONSerialization.data(withJSONObject: object), route: "artifact")
        let written = try JSONSerialization.jsonObject(with: SailJSON.encode(artifact)) as? NSDictionary
        #expect(written == object.filter { $0.key != "content_url" } as NSDictionary)
    }

    @Test func aKindOrScopeANewerServerNamesIsKeptAsItsWord() throws {
        var object = artifactJSON(kind: "widget")
        object["scope"] = "team"
        let artifact = try SailJSON.decode(Artifact.self, from: JSONSerialization.data(withJSONObject: object), route: "artifact")
        #expect(artifact.kind == .unknown("widget") && artifact.scope == .unknown("team"))
    }

    @Test func oneArtifactAndItsDeleteAreItsOwnRoutes() throws {
        #expect(Endpoint.artifact("art_q1").request.route == "GET /v1/artifacts/art_q1")
        #expect(Endpoint.deleteArtifact("art_q1").request.route == "DELETE /v1/artifacts/art_q1")
        let answer = try Endpoint.artifact("art_q1").decode(try page(["artifact": artifactJSON()]))
        #expect(answer.artifact.title == "Q1 model")
        #expect(try Endpoint.deleteArtifact("art_q1").decode(HTTPResponse(status: 204, body: Data())) == NoContent())
    }

    private func file() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    @Test func itsBytesAreAskedWithTheTokenInTheHeaderAlone() async throws {
        let transport = OneStream(headers: ["content-length": "3"], chunks: [Array("abc".utf8)])
        let into = file()
        defer { try? FileManager.default.removeItem(at: into) }
        #expect(try await SailClient(transport: transport, token: "tok").download(artifact: "art_q1", to: into, limit: 10) == 3)
        let sent = try #require(transport.sent.withLock { $0.first })
        #expect(sent.route == "GET /v1/artifacts/art_q1/content" && sent.headers == ["Authorization": "Bearer tok"])
    }

    @Test(arguments: [206, 304, 203]) func onlyAWholeAnswerIsTaken(status: Int) async throws {
        let into = file()
        await #expect(throws: SailError.unexpected(route: "GET /v1/artifacts/art_q1/content", status: status)) {
            _ = try await SailClient(transport: OneStream(status: status, chunks: [Array("abc".utf8)]), token: "tok").download(artifact: "art_q1", to: into, limit: 10)
        }
        #expect(!FileManager.default.fileExists(atPath: into.path))
    }

    @Test func itsBytesAreWrittenToTheFileAsTheyArriveAndTheirProgressTold() async throws {
        let transport = OneStream(headers: ["content-length": "6"], chunks: [Array("abc".utf8), Array("def".utf8)])
        let told = Mutex<[Int]>([]), digested = Mutex<[UInt8]>([])
        let into = file()
        defer { try? FileManager.default.removeItem(at: into) }
        let written = try await SailClient(transport: transport, token: "tok").download(
            artifact: "art_q1", to: into, limit: 10, chunk: { bytes in digested.withLock { $0 += bytes } }
        ) { received, whole in
            told.withLock { $0.append(received) }
            #expect(whole == 6)
        }
        let read = try String(contentsOf: into, encoding: .utf8)
        #expect(written == 6 && read == "abcdef")
        #expect(told.withLock { $0 } == [3, 6] && digested.withLock { $0 } == Array("abcdef".utf8))
    }

    @Test func aLengthPastTheLimitIsRefusedBeforeAByteIsWritten() async throws {
        let into = file()
        await #expect(throws: SailError.self) {
            _ = try await SailClient(transport: OneStream(headers: ["content-length": "11"], chunks: [Array("abc".utf8)]), token: "tok").download(artifact: "a", to: into, limit: 10)
        }
        #expect(!FileManager.default.fileExists(atPath: into.path))
    }

    @Test func aBodyRunningPastItsLimitOrItsLengthIsCutAndRemoved() async throws {
        for (headers, limit) in [([String: String](), 4), (["content-length": "4"], 10)] {
            let into = file()
            await #expect(throws: SailError.self) {
                _ = try await SailClient(transport: OneStream(headers: headers, chunks: [Array("abc".utf8), Array("def".utf8)]), token: "tok").download(artifact: "a", to: into, limit: limit)
            }
            #expect(!FileManager.default.fileExists(atPath: into.path), "\(headers), limit \(limit)")
        }
    }

    @Test func aBodyWithNoLengthStopsAtTheSizeTheArtifactSays() async throws {
        let into = file()
        await #expect(throws: SailError.undecodable(Undecodable(route: "GET /v1/artifacts/a/content", field: "(body)", reason: "it ran past 4 bytes"))) {
            _ = try await SailClient(transport: OneStream(chunks: [Array("abc".utf8), Array("def".utf8)]), token: "tok").download(artifact: "a", to: into, limit: 100, expected: 4)
        }
        #expect(!FileManager.default.fileExists(atPath: into.path))
    }

    @Test(arguments: ["-5", "abc", ""]) func aLengthThatIsNoLengthIsRefused(told: String) async throws {
        let into = file()
        await #expect(throws: SailError.self) {
            _ = try await SailClient(transport: OneStream(headers: ["content-length": told], chunks: [Array("abc".utf8)]), token: "tok").download(artifact: "a", to: into, limit: 100)
        }
        #expect(!FileManager.default.fileExists(atPath: into.path))
    }

    @Test func aBodyEndingShortOfItsLengthIsRemoved() async throws {
        let into = file()
        await #expect(throws: SailError.undecodable(Undecodable(route: "GET /v1/artifacts/a/content", field: "(body)", reason: "it ended at 3 of 6 bytes"))) {
            _ = try await SailClient(transport: OneStream(headers: ["content-length": "6"], chunks: [Array("abc".utf8)]), token: "tok").download(artifact: "a", to: into, limit: 10)
        }
        #expect(!FileManager.default.fileExists(atPath: into.path))
    }

    @Test func aCancelWhileWaitingForAChunkRemovesThePartAndSaysSo() async throws {
        let into = file()
        let arrived = Arrived()
        let downloading = Task { () async throws -> Int in
            try await SailClient(transport: OneStream(chunks: [Array("abc".utf8)], hangs: true), token: "tok").download(artifact: "a", to: into, limit: 10, progress: { received, _ in
                arrived.count.withLock { $0 = received }
            })
        }
        while arrived.count.withLock({ $0 }) < 3 { await Task.yield() }
        downloading.cancel()
        await #expect(throws: SailError.unreachable("cancelled")) { _ = try await downloading.value as Int }
        #expect(!FileManager.default.fileExists(atPath: into.path))
    }

    @Test func aRefusalIsTheServersWordsAndWritesNoFile() async throws {
        let body = Array(#"{"error":{"code":"not_found","message":"Artifact not found."},"schema_version":1}"#.utf8)
        let transport = OneStream(status: 404, chunks: [body])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        await #expect(throws: SailError.refused(Refusal(code: .known(.notFound), message: "Artifact not found."))) {
            _ = try await SailClient(transport: transport, token: "tok").download(artifact: "art_q1", to: file, limit: 10)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aSessionEndedIsSaidAsTheSignInEnded() async throws {
        let body = Array(#"{"error":{"code":"invalid_bearer_token","message":"Bad token."},"schema_version":1}"#.utf8)
        let ended = Mutex(false)
        let client = SailClient(transport: OneStream(status: 401, chunks: [body]), token: "tok") { ended.withLock { $0 = true } }
        await #expect(throws: SailError.signIn(.ended)) {
            _ = try await client.download(artifact: "art_q1", to: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), limit: 10)
        }
        #expect(ended.withLock { $0 })
    }

    @Test func aBrokenDownloadRemovesWhatItWrote() async throws {
        let transport = OneStream(chunks: [Array("abc".utf8)], breaks: true)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        await #expect(throws: SailError.self) {
            _ = try await SailClient(transport: transport, token: "tok").download(artifact: "art_q1", to: file, limit: 10)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func recordedArtifactEndpointsAndEventsDecodeCleanly() async throws {
        let first = try Exchange("thread-artifacts-first-page", in: "wire-next")
        let next = try Exchange("thread-artifacts-next-page", in: "wire-next")
        let got = try Exchange("artifact-get", in: "wire-next")
        let deleted = try Exchange("artifact-deleted", in: "wire-next")

        let tid = "00000000-0000-7000-8000-000000000141"
        let aid = "00000000-0000-7000-8000-000000000144"
        let (page1, seq1) = try await SailClient(transport: RecordedServer([first]), token: "tok").read(.artifacts(thread: tid, limit: 1))
        #expect(page1.artifacts.count == 1)
        let firstArtifact = try #require(page1.artifacts.first)
        #expect(firstArtifact.id == aid && firstArtifact.kind == .known(.sheet))
        let cursor = try #require(page1.next)
        #expect(seq1 > Cursor(0))

        let (page2, _) = try await SailClient(transport: RecordedServer([next]), token: "tok").read(.artifacts(thread: tid, cursor: cursor, limit: 1))
        #expect(page2.artifacts.map(\.kind) == [.known(.doc)] && page2.next == nil)

        let (single, _) = try await SailClient(transport: RecordedServer([got]), token: "tok").read(.artifact(aid))
        #expect(single.artifact == firstArtifact)

        let gone = try await SailClient(transport: RecordedServer([deleted]), token: "tok").send(.deleteArtifact(aid))
        #expect(gone == NoContent())
        #expect(deleted.headers["seq"] != nil)
    }

    @Test func deletingAnotherPersonsArtifactIsRefusedAsRecorded() async throws {
        let forbidden = try Exchange("refusal-artifact-delete-forbidden", in: "wire-next")
        let client = SailClient(transport: RecordedServer([forbidden]), token: "tok")
        do {
            _ = try await client.send(.deleteArtifact("00000000-0000-7000-8000-000000000144"))
            Issue.record("a delete by someone who is not the owner was not refused")
        } catch let SailError.refused(refusal) {
            #expect(refusal.code == .known(.forbidden))
        }
    }

    @Test func recordedArtifactNotesAndEventsDecodeCleanly() throws {
        let tid = "00000000-0000-7000-8000-000000000141"
        let aid = "00000000-0000-7000-8000-000000000144"
        let noteFrame = try Goldens.object("wire-next/stream-message-added-artifact-published.json")
        let noteObject = try #require((noteFrame["data"] as? [String: Any])?["object"])
        let note = try SailJSON.decode(ChannelMessage.self, from: JSONSerialization.data(withJSONObject: noteObject), route: "stream")
        let published = try #require(note.artifactPublished)
        #expect(note.kind == .known(.note) && published.title == "Q1 executive summary" && published.kind == .known(.doc) && published.sizeBytes == 31)
        #expect(note.spawned == nil && note.woke == nil && note.signedOut == nil)

        let pubFrame = try Goldens.object("wire-next/stream-artifact-published.json")
        let pubObject = try #require((pubFrame["data"] as? [String: Any])?["object"])
        let pubArtifact = try SailJSON.decode(Artifact.self, from: JSONSerialization.data(withJSONObject: pubObject), route: "stream")
        #expect(pubArtifact.id == published.id && pubArtifact.title == published.title)

        let delFrame = try Goldens.object("wire-next/stream-artifact-deleted.json")
        let delObject = try #require((delFrame["data"] as? [String: Any])?["object"])
        let delArtifact = try SailJSON.decode(ArtifactDeleted.self, from: JSONSerialization.data(withJSONObject: delObject), route: "stream")
        #expect(delArtifact == ArtifactDeleted(
            id: aid, scope: .known(.thread), channelID: "00000000-0000-7000-8000-000000000140", threadID: tid
        ))
    }

    @Test func recordedWidgetEndpointsAndEventsDecodeCleanly() async throws {
        let got = try Exchange("widget-state-get", in: "wire-next")
        let put = try Exchange("widget-state-put", in: "wire-next")
        let conflict = try Exchange("widget-state-conflict", in: "wire-next")
        let acted = try Exchange("widget-action", in: "wire-next")
        let wid = "00000000-0000-7000-8000-000000000160"

        let (initial, seq0) = try await SailClient(transport: RecordedServer([got]), token: "tok").read(.widgetState(wid))
        #expect(initial.artifactID == wid && initial.version == 0 && initial.state.isEmpty && seq0 > Cursor(0))

        let savedState: [String: JSONValue] = ["seats": .integer(25), "tier": .string("enterprise")]
        let updateOutcome = try await SailClient(transport: RecordedServer([put]), token: "tok").updateWidgetState(
            .replaceWidgetState(wid, state: savedState, expectedVersion: 0)
        )
        guard case let .updated(updated, seq1) = updateOutcome else {
            Issue.record("expected .updated from replaceWidgetState")
            return
        }
        #expect(updated.version == 1 && updated.state == savedState && seq1 > seq0)

        let conflictOutcome = try await SailClient(transport: RecordedServer([conflict]), token: "tok").updateWidgetState(
            .patchWidgetState(wid, patch: ["seats": .integer(50)], expectedVersion: 0)
        )
        guard case let .conflict(conflictBody) = conflictOutcome else {
            Issue.record("expected .conflict from stale expected_version")
            return
        }
        #expect(conflictBody.error.code == .known(.conflict) && conflictBody.version == 1 && conflictBody.state == savedState)

        let answer = try await SailClient(transport: RecordedServer([acted]), token: "tok").send(
            .widgetAction(
                wid, clientID: ClientID(rawValue: "r1-widget-act-1"), action: "submit_quote",
                text: "Submitted Q1 quote for 25 seats", payload: savedState
            )
        )
        let action = try #require(answer.message.widgetAction)
        #expect(action == ChannelMessage.WidgetAction(artifactID: wid, action: "submit_quote", payload: savedState))
        #expect(answer.message.artifactPublished == nil && answer.message.spawned == nil)

        let stateFrame = try Goldens.object("wire-next/stream-widget-state-changed.json")
        let stateObject = try #require((stateFrame["data"] as? [String: Any])?["object"])
        let stateChanged = try SailJSON.decode(WidgetStateChanged.self, from: JSONSerialization.data(withJSONObject: stateObject), route: "stream")
        #expect(stateChanged.artifactID == wid && stateChanged.version == 1 && stateChanged.state == savedState)
        #expect(stateChanged.channelID == "00000000-0000-7000-8000-000000000159" && stateChanged.threadID == "00000000-0000-7000-8000-000000000161")

        let msgFrame = try Goldens.object("wire-next/stream-message-added-widget-action.json")
        let msgObject = try #require((msgFrame["data"] as? [String: Any])?["object"])
        let msg = try SailJSON.decode(ChannelMessage.self, from: JSONSerialization.data(withJSONObject: msgObject), route: "stream")
        #expect(msg.widgetAction == action)
    }
}

/// A message's references to things (WIRE.md section 4zg), from the server's recorded examples: read as sent, and sent as recorded.
@Suite struct MessageRefsWireTests {
    @Test func aMessageReadsItsReferencesInTheOrderSent() async throws {
        let exchange = try Exchange("message-refs-list", in: "wire")
        let page = try await SailClient(transport: RecordedServer([exchange]), token: "tok").send(.messages(thread: "00000000-0000-7000-8000-000000000112"))
        #expect(page.messages.map { $0.refs?.map(\.kind) } == [[.known(.thread), .known(.artifact)], [.known(.file), .known(.skill)]])
        #expect(page.messages.first?.refs?.last == MessageRef(kind: .known(.artifact), id: "art_q1_model", label: "q1-model.xlsx"))
    }

    @Test func aMessageWithNoReferencesWritesNoKey() throws {
        let message = ChannelMessage(id: "t.1", threadID: "t", seq: 1, author: "a", at: Date(timeIntervalSince1970: 0), kind: .known(.text), text: "hi")
        let written = try #require(try JSONSerialization.jsonObject(with: SailJSON.encode(message)) as? [String: Any])
        #expect(written["refs"] == nil)
        let post = try Endpoint.postMessage("hi", thread: "t", clientID: ClientID(rawValue: "c"), when: .now).request
        let body = try #require(post.body)
        let sent = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(sent["refs"] == nil)
    }
}
