import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// An artifact as the server writes one (`ArtifactStore.Artifact.toWire()`): no golden of it is recorded yet.
private func artifact(_ id: String, title: String? = nil, minutes: Int = 0, thread: String = threadID, owner: String = recordedBob, size: Int = 2400) -> [String: Any] {
    [
        "id": id, "title": title ?? id, "kind": "pdf", "mime_type": "application/pdf", "filename": "\(id).pdf", "content_hash": "hash-\(id)",
        "size_bytes": size, "scope": "thread", "channel_id": channelID, "thread_id": thread, "owner_id": owner, "created_by": owner,
        "content_url": "/v1/artifacts/\(id)/content", "created_at": "2026-11-11T09:00:00.000Z",
        "updated_at": "2026-11-11T09:\(String(format: "%02d", minutes)):00.000Z",
    ]
}

private func page(_ artifacts: [[String: Any]], next: String? = nil, seq: Int = 0) throws -> HTTPResponse {
    var body: [String: Any] = ["artifacts": artifacts, "schema_version": 1]
    body["next_cursor"] = next
    return HTTPResponse(status: 200, headers: ["seq": String(seq)], body: try JSONSerialization.data(withJSONObject: body))
}

private func refusal(_ code: String, _ words: String, status: Int) throws -> HTTPResponse {
    HTTPResponse(status: status, body: try JSONSerialization.data(withJSONObject: ["error": ["code": code, "message": words], "schema_version": 1]))
}

private func published(_ object: [String: Any], id: Int) -> [UInt8] {
    Wire.sse("change", id: id, ["type": "artifact.published", "channel_id": channelID, "thread_id": object["thread_id"] ?? "", "object": object, "schema_version": 1])
}

/// A thread's artifacts as the store holds them (WIRE.md section 4za): read where a screen lists them, a page at a time, newest change
/// first, kept true by `artifact.published`, deleted by the person in the server's words; and the bytes of one a screen shows, written
/// to a file of the store's own that goes when the screen does.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionArtifactsTests {
    private static let listed = "GET /v1/threads/\(threadID)/artifacts?limit=50"

    private func listed(_ bench: Bench, _ artifacts: [[String: Any]], next: String? = nil, at cursor: Int = 0) async throws {
        bench.store.list(artifactsOf: threadID)
        try await bench.asked(Self.listed).answer(try page(artifacts, next: next, seq: cursor))
        await bench.until { bench.store.artifactsAt[threadID] == Cursor(cursor) }
    }

    @Test func listedArtifactsAreReadOnceAndHeldNewestChangedFirst() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await listed(bench, [artifact("a", minutes: 1), artifact("b", minutes: 5)])
        #expect(bench.store.artifacts[threadID]?.map(\.id) == ["b", "a"])
        let asked = bench.gets
        bench.store.list(artifactsOf: threadID)
        #expect(bench.store.reading == 0 && bench.gets == asked, "artifacts held at a cursor are not read again")
        #expect(bench.store.artifactsScreen(thread: threadID).rows?.map(\.detail) == ["PDF · 2.4 KB · Bob", "PDF · 2.4 KB · Bob"])
    }

    @Test func theNextPageJoinsThoseHeldAndTheLastSaysNoMore() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await listed(bench, [artifact("b", minutes: 5)], next: "1:b", at: 4)
        #expect(bench.store.moreArtifacts(leftOf: threadID))
        bench.store.moreArtifacts(of: threadID)
        try await bench.asked(Self.listed + "&cursor=1%3Ab").answer(try page([artifact("a", minutes: 1), artifact("b", minutes: 5)], seq: 2))
        await bench.until { !bench.store.moreArtifacts(leftOf: threadID) }
        #expect(bench.store.artifacts[threadID]?.map(\.id) == ["b", "a"] && bench.store.artifactsAt[threadID] == Cursor(2))
    }

    @Test func aPublishedArtifactJoinsTheHeldListOnceAndNoOtherThreads() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await listed(bench, [artifact("a", minutes: 1)], at: 3)
        let asked = bench.gets
        stream.write(published(artifact("c", minutes: 9), id: 30), published(artifact("x", thread: elsewhere), id: 31))
        await bench.until { bench.store.cursor == Cursor(31) }
        #expect(bench.store.artifacts[threadID]?.map(\.id) == ["c", "a"] && bench.store.artifactsAt[threadID] == Cursor(30))
        #expect(bench.store.artifacts[elsewhere] == nil && bench.gets == asked)
    }

    @Test func aDeleteTakesItOutOfEveryListAndARefusalIsTheServersWords() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await listed(bench, [artifact("a", minutes: 1), artifact("b", minutes: 5)])
        bench.store.delete(artifact: "b")
        #expect(bench.store.artifactsScreen(thread: threadID).rows?.first?.deleting == true)
        try await bench.asked("DELETE /v1/artifacts/b").answer(HTTPResponse(status: 204, body: Data()))
        await bench.until { bench.store.artifacts[threadID]?.count == 1 }
        #expect(bench.store.artifact("b") == nil)
        bench.store.delete(artifact: "a")
        let words = "Only the artifact owner or an admin may modify it."
        try await bench.asked("DELETE /v1/artifacts/a").answer(try refusal("forbidden", words, status: 403))
        await bench.until { bench.store.artifactDeletes["a"] != .deleting }
        #expect(bench.store.artifactsScreen(thread: threadID).refused == ArtifactRefusal(artifact: "a", error: .refused(Refusal(code: .known(.forbidden), message: words))))
        #expect(bench.store.artifacts[threadID]?.map(\.id) == ["a"])
        bench.store.letGoDelete(of: "a")
        #expect(bench.store.artifactsScreen(thread: threadID).refused == nil)
    }

    @Test func onlyItsOwnerIsOfferedADelete() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await listed(bench, [artifact("mine", minutes: 1), artifact("adas", minutes: 5, owner: recordedAda)])
        #expect(bench.store.artifactsScreen(thread: threadID).rows?.map(\.deletes) == [false, true], "the person read is Bob")
    }

    @Test func afterABreakTheListedAreReadAgainAndTheRestLetGo() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await listed(bench, [artifact("a", minutes: 1)], at: 3)
        bench.store.list(artifactsOf: elsewhere)
        try await bench.asked("GET /v1/threads/\(elsewhere)/artifacts?limit=50").answer(try page([artifact("x", thread: elsewhere)], seq: 3))
        await bench.until { bench.store.artifactsAt[elsewhere] != nil }
        bench.store.unlist(artifactsOf: elsewhere)
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 9) { me in
            me["channels"] = [["id": channelID, "name": "app", "agents_paused": false, "unread": true]]
        })
        await bench.until { bench.store.artifacts[elsewhere] == nil }
        #expect(bench.store.artifacts[threadID]?.map(\.id) == ["a"] && bench.store.artifactsAt[threadID] == nil, "one shown stays until its read")
        try await bench.asked(Self.listed).answer(try page([artifact("b", minutes: 5), artifact("a", minutes: 1)], seq: 9))
        await bench.until { bench.store.artifactsAt[threadID] == Cursor(9) }
        #expect(bench.store.artifacts[threadID]?.map(\.id) == ["b", "a"])
    }

    @Test func anArtifactNoListHoldsIsReadAloneOnceAndAGoneOneSaysSo() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.read(artifact: "a")
        try await bench.asked("GET /v1/artifacts/a").answer(HTTPResponse(
            status: 200, headers: ["seq": "2"], body: try JSONSerialization.data(withJSONObject: ["artifact": artifact("a"), "schema_version": 1])
        ))
        await bench.until { bench.store.artifact("a") != nil }
        let asked = bench.gets
        bench.store.read(artifact: "a")
        #expect(bench.gets == asked)
        bench.store.read(artifact: "gone")
        try await bench.asked("GET /v1/artifacts/gone").answer(try refusal("not_found", "Artifact not found.", status: 404))
        await bench.until { bench.store.failed[.artifact("gone")] != nil }
        #expect(bench.store.artifactPreview("gone").gone && !bench.store.artifactPreview("a").gone)
    }

    @Test func itsBytesAreWrittenToAFileOfTheStoresOwnWhichGoesWithTheLastScreen() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await listed(bench, [artifact("a", size: 6)])
        let held = try #require(bench.store.artifact("a"))
        bench.store.open(bytesOf: held)
        bench.store.open(bytesOf: held)
        let download = try #require(await bench.desk.opened.next())
        #expect(download.request.path == "/v1/artifacts/a/content" && download.request.headers["Authorization"] == "Bearer tok")
        download.write(Array("abc".utf8))
        await bench.until { bench.store.downloads["a"]?.state == .arriving(received: 3, whole: 6) }
        download.write(Array("def".utf8))
        download.writer.finish()
        await bench.until { if case .written? = bench.store.downloads["a"]?.state { true } else { false } }
        let file = try #require(bench.store.downloads["a"]?.file)
        #expect(try String(contentsOf: file, encoding: .utf8) == "abcdef")
        #expect(file.path.hasPrefix(bench.store.artifactFolder.path) && file.lastPathComponent == "a.pdf")
        bench.store.close(bytesOf: "a")
        #expect(FileManager.default.fileExists(atPath: file.path), "another screen still holds it")
        bench.store.close(bytesOf: "a")
        #expect(!FileManager.default.fileExists(atPath: file.path) && bench.store.downloads["a"] == nil)
    }

    @Test func aFailedFetchIsTheServersWordsAndIsAskedAgainOnlyWhenAsked() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await listed(bench, [artifact("a", size: 6)])
        let held = try #require(bench.store.artifact("a"))
        bench.store.open(bytesOf: held)
        let first = try #require(await bench.desk.opened.next())
        first.writer.finish(throwing: URLError(.networkConnectionLost))
        await bench.until { if case .failed? = bench.store.downloads["a"]?.state { true } else { false } }
        bench.store.fetchAgain(bytesOf: held)
        let again = try #require(await bench.desk.opened.next())
        #expect(again.request.path == "/v1/artifacts/a/content")
        #expect(bench.store.downloads["a"]?.state == .arriving(received: 0, whole: 6))
    }

    @Test func theStoreStoppedRemovesEveryFile() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await listed(bench, [artifact("a", size: 3)])
        bench.store.open(bytesOf: try #require(bench.store.artifact("a")))
        let download = try #require(await bench.desk.opened.next())
        download.write(Array("abc".utf8))
        download.writer.finish()
        await bench.until { if case .written? = bench.store.downloads["a"]?.state { true } else { false } }
        let file = try #require(bench.store.downloads["a"]?.file)
        bench.store.stop()
        #expect(!FileManager.default.fileExists(atPath: file.path) && bench.store.downloads.isEmpty)
    }

    @Test func aFilesNameKeepsToItsFolder() {
        #expect(SessionStore.safeName("../../etc/passwd") == "_.._etc_passwd")
        #expect(SessionStore.safeName("..") == "artifact" && SessionStore.safeName("plan.md") == "plan.md")
    }

    @Test func aMessagesReferencesStandOnItsLineWithTheArtifactHeld() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await listed(bench, [artifact("art_q1", title: "Q1 model")])
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 0))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 0) { page in
            var messages = page["messages"] as? [[String: Any]] ?? []
            messages[0]["refs"] = [["kind": "artifact", "id": "art_q1", "label": "q1.pdf"], ["kind": "file", "id": "src/App.java"], ["kind": "thread", "id": elsewhere]]
            page["messages"] = messages
        })
        await bench.until { bench.store.thread != nil }
        let screen = try #require(bench.store.threadScreen(now: Date()))
        let refs = try #require(screen.lines.first { !$0.refs.isEmpty }?.refs)
        #expect(refs.map(\.words) == ["Q1 model", "App.java", elsewhere])
        #expect(refs.map(\.opens) == [.artifact("art_q1"), .nothing, .thread(elsewhere)])
        #expect(refs.first?.artifactKind == .pdf)
    }
}
