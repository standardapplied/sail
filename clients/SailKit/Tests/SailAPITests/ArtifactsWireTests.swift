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

    init(status: Int = 200, headers: [String: String] = [:], chunks: [[UInt8]] = [], breaks: Bool = false) {
        (self.status, self.headers, self.chunks, self.breaks) = (status, headers, chunks, breaks)
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        throw .unreachable("only a stream is answered")
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        sent.withLock { $0.append(request) }
        let (chunks, breaks) = (chunks, breaks)
        return HTTPStream(status: status, headers: headers, body: AsyncThrowingStream { body in
            for chunk in chunks { body.yield(chunk) }
            body.finish(throwing: breaks ? URLError(.networkConnectionLost) : nil)
        })
    }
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

    @Test func itsBytesAreAskedWithTheTokenInTheHeaderAloneAndTheHashHeld() async throws {
        let transport = OneStream(status: 304)
        let client = SailClient(transport: transport, token: "tok")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(try await client.download(artifact: "art_q1", to: file, holding: "abc") == .unchanged)
        let sent = try #require(transport.sent.withLock { $0.first })
        #expect(sent.route == "GET /v1/artifacts/art_q1/content")
        #expect(sent.headers == ["Authorization": "Bearer tok", "If-None-Match": "\"abc\""])
        #expect(!FileManager.default.fileExists(atPath: file.path), "an unchanged answer writes nothing")
    }

    @Test func itsBytesAreWrittenToTheFileAsTheyArriveAndTheirProgressTold() async throws {
        let transport = OneStream(headers: ["content-length": "6"], chunks: [Array("abc".utf8), Array("def".utf8)])
        let told = Mutex<[Int]>([])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let fetched = try await SailClient(transport: transport, token: "tok").download(artifact: "art_q1", to: file) { received, whole in
            told.withLock { $0.append(received) }
            #expect(whole == 6)
        }
        #expect(fetched == .written(bytes: 6))
        #expect(try String(contentsOf: file, encoding: .utf8) == "abcdef")
        #expect(told.withLock { $0 } == [3, 6])
        #expect(transport.sent.withLock { $0.first?.headers["If-None-Match"] } == nil, "no hash held, none sent")
    }

    @Test func aRefusalIsTheServersWordsAndWritesNoFile() async throws {
        let body = Array(#"{"error":{"code":"not_found","message":"Artifact not found."},"schema_version":1}"#.utf8)
        let transport = OneStream(status: 404, chunks: [body])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        await #expect(throws: SailError.refused(Refusal(code: .known(.notFound), message: "Artifact not found."))) {
            _ = try await SailClient(transport: transport, token: "tok").download(artifact: "art_q1", to: file)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aSessionEndedIsSaidAsTheSignInEnded() async throws {
        let body = Array(#"{"error":{"code":"invalid_bearer_token","message":"Bad token."},"schema_version":1}"#.utf8)
        let ended = Mutex(false)
        let client = SailClient(transport: OneStream(status: 401, chunks: [body]), token: "tok") { ended.withLock { $0 = true } }
        await #expect(throws: SailError.signIn(.ended)) {
            _ = try await client.download(artifact: "art_q1", to: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        }
        #expect(ended.withLock { $0 })
    }

    @Test func aBrokenDownloadRemovesWhatItWrote() async throws {
        let transport = OneStream(chunks: [Array("abc".utf8)], breaks: true)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        await #expect(throws: SailError.self) {
            _ = try await SailClient(transport: transport, token: "tok").download(artifact: "art_q1", to: file)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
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
