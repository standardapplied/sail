import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import SailTerminal

extension SailJSON {
    /// `object` read as the client reads the wire.
    static func decodeForTests(_ object: [String: Any]) throws -> Artifact {
        try decode(Artifact.self, from: JSONSerialization.data(withJSONObject: object), route: "artifact")
    }
}
import Testing

/// An artifact as the server writes one (`ArtifactStore.Artifact.toWire()`): no golden of it is recorded yet.
/// The SHA-256 of `text`'s bytes, as the server writes an artifact's `content_hash`.
private func hash(_ text: String) -> String {
    var digest = SHA256()
    digest.update(Array(text.utf8))
    return digest.finalize().map { String(format: "%02x", $0) }.joined()
}

private func artifact(
    _ id: String, title: String? = nil, minutes: Int = 0, thread: String = threadID, owner: String = recordedBob, size: Int = 2400, bytes: String? = nil,
    kind: String = "pdf", filename: String? = nil
) -> [String: Any] {
    [
        "id": id, "title": title ?? id, "kind": kind, "mime_type": "application/pdf", "filename": filename ?? "\(id).pdf",
        "content_hash": bytes.map(hash) ?? "hash-\(id)", "size_bytes": bytes?.utf8.count ?? size, "scope": "thread", "channel_id": channelID, "thread_id": thread, "owner_id": owner, "created_by": owner,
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

    /// A pull reads the first page whatever is held and returns as it lands in place of it; as it fails, what is held kept and
    /// nothing said; and as the store stops with its read unanswered.
    @Test func aPullOfTheArtifactsEndsAsItsReadLandsFailsOrTheStoreStops() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await listed(bench, [artifact("a", minutes: 1)], next: "1:a", at: 2)
        let landing = Task { await bench.store.refreshArtifacts(of: threadID) }
        try await bench.asked(Self.listed).answer(try page([artifact("b", minutes: 5), artifact("a", minutes: 1)], seq: 7))
        await landing.value
        #expect(bench.store.artifacts[threadID]?.map(\.id) == ["b", "a"] && bench.store.artifactsAt[threadID] == Cursor(7))
        #expect(bench.store.artifactsNext[threadID] == nil, "the first page stands in place of what was held")
        let failing = Task { await bench.store.refreshArtifacts(of: threadID) }
        try await bench.asked(Self.listed).reply(.failure(.unreachable("gone")))
        await failing.value
        #expect(bench.store.artifacts[threadID]?.map(\.id) == ["b", "a"] && bench.store.failed[.artifacts(threadID)] == nil, "a list held stays, its pull's failure unsaid")
        let dropped = Task { await bench.store.refreshArtifacts(of: threadID) }
        let unanswered = try await bench.asked(Self.listed)
        bench.store.stop()
        await dropped.value
        unanswered.answer(try page([], seq: 9))
        #expect(bench.store.pulls.isEmpty, "no pull is left waiting")
        await bench.store.refreshArtifacts(of: threadID)
        #expect(bench.desk.asked.count == 0, "a store that does not ask reads nothing and waits for nothing")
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

    /// Every artifact the person may see is one more list, read with no query and kept true by the same events: one published in any
    /// thread joins it, and one deleted by anyone leaves it and every other list, and a screen showing it says it is gone.
    @Test func everyArtifactIsAListOfItsOwnAndADeletionByAnyoneTakesItOut() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await listed(bench, [artifact("a", minutes: 1)], at: 3)
        bench.store.list(artifactsOf: SessionStore.everyArtifact)
        try await bench.asked("GET /v1/artifacts?limit=50").answer(try page([artifact("a", minutes: 1), artifact("x", minutes: 2, thread: elsewhere)], seq: 3))
        await bench.until { bench.store.artifactsAt[SessionStore.everyArtifact] == Cursor(3) }
        #expect(bench.store.artifacts[SessionStore.everyArtifact]?.map(\.id) == ["x", "a"])
        stream.write(published(artifact("c", minutes: 9), id: 30))
        await bench.until { bench.store.cursor == Cursor(30) }
        #expect(bench.store.artifacts[SessionStore.everyArtifact]?.map(\.id) == ["c", "x", "a"] && bench.store.artifacts[threadID]?.map(\.id) == ["c", "a"])
        stream.write(Wire.sse("change", id: 31, ["type": "artifact.deleted", "object": ["id": "a", "scope": "thread"], "schema_version": 1]))
        await bench.until { bench.store.cursor == Cursor(31) }
        #expect(bench.store.artifacts[SessionStore.everyArtifact]?.map(\.id) == ["c", "x"] && bench.store.artifacts[threadID]?.map(\.id) == ["c"])
        #expect(bench.store.artifactGone("a") && bench.store.artifact("a") == nil)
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
        bench.store.keep(artifact: "a")
        try await bench.asked("GET /v1/artifacts/a").answer(HTTPResponse(
            status: 200, headers: ["seq": "2"], body: try JSONSerialization.data(withJSONObject: ["artifact": artifact("a"), "schema_version": 1])
        ))
        await bench.until { bench.store.artifact("a") != nil }
        let asked = bench.gets
        bench.store.keep(artifact: "a")
        #expect(bench.gets == asked, "one held is not read again")
        bench.store.keep(artifact: "gone")
        try await bench.asked("GET /v1/artifacts/gone").answer(try refusal("not_found", "Artifact not found.", status: 404))
        await bench.until { bench.store.failed[.artifact("gone")] != nil }
        #expect(bench.store.artifactPreview("gone").gone && !bench.store.artifactPreview("a").gone)
    }

    @Test func itsBytesAreWrittenToAFileOfTheStoresOwnWhichGoesWithTheLastScreen() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await listed(bench, [artifact("a", bytes: "%PDF-1")])
        let held = try #require(bench.store.artifact("a"))
        bench.store.open(bytesOf: held)
        bench.store.open(bytesOf: held)
        let download = try #require(await bench.desk.opened.next())
        #expect(download.request.path == "/v1/artifacts/a/content" && download.request.headers["Authorization"] == "Bearer tok")
        download.write(Array("%PD".utf8))
        await bench.until { bench.store.downloads["a"]?.state == .arriving(received: 3, whole: 6) }
        download.write(Array("F-1".utf8))
        download.writer.finish()
        let file = try await written(bench, "a")
        #expect(try String(contentsOf: file, encoding: .utf8) == "%PDF-1")
        #expect(file.path.hasPrefix(bench.store.artifactFolder.path) && file.lastPathComponent == "a.pdf")
        #expect(bench.store.downloads["a"]?.state == .written(file, .quickLook))
        bench.store.close(bytesOf: "a")
        #expect(FileManager.default.fileExists(atPath: file.path), "another screen still holds it")
        bench.store.close(bytesOf: "a")
        #expect(!FileManager.default.fileExists(atPath: file.path) && bench.store.downloads["a"] == nil)
    }

    @Test func aFailedFetchIsTheServersWordsAndIsAskedAgainOnlyWhenAsked() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await listed(bench, [artifact("a", bytes: "abcdef")])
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
        try await listed(bench, [artifact("a", bytes: "abc")])
        bench.store.open(bytesOf: try #require(bench.store.artifact("a")))
        let download = try #require(await bench.desk.opened.next())
        download.write(Array("abc".utf8))
        download.writer.finish()
        let file = try await written(bench, "a")
        bench.store.stop()
        #expect(!FileManager.default.fileExists(atPath: file.path) && bench.store.downloads.isEmpty)
    }

    @Test func aFilesNameKeepsToItsFolder() {
        #expect(SessionStore.safeName("../../etc/passwd") == "_.._etc_passwd")
        #expect(SessionStore.safeName("..") == "artifact" && SessionStore.safeName("plan.md") == "plan.md")
        let long = SessionStore.safeName(String(repeating: "é", count: 300))
        #expect(long.utf8.count <= 255 && long.utf8.count >= 254, "bounded in bytes, on a character's edge")
        #expect(SessionStore.safeName("a\u{202E}fdp.exe") == "afdp.exe")
    }

    /// The file written of `id`, once its bytes are written and checked.
    private func written(_ bench: Bench, _ id: String) async throws -> URL {
        await bench.until { if case .arriving? = bench.store.downloads[id]?.state { false } else { true } }
        guard case let .written(file, _)? = bench.store.downloads[id]?.state else { throw GoldenError(reason: "\(String(describing: bench.store.downloads[id]?.state))") }
        return file
    }

    /// The failure a download of `id` ended in.
    private func failure(_ bench: Bench, _ id: String) async -> SailError? {
        await bench.until { if case .arriving? = bench.store.downloads[id]?.state { false } else { true } }
        if case let .failed(error)? = bench.store.downloads[id]?.state { return error }
        return nil
    }

    @Test func bytesOfAnotherLengthOrHashThanTheArtifactsAreRefusedAndRemoved() async throws {
        for (sent, said) in [("abcde", "it is 5 bytes, not the 6 the artifact says"), ("abcdeX", "its bytes are not the artifact's (the hash differs)")] {
            let bench = Bench()
            _ = try await bench.launch()
            try await listed(bench, [artifact("a", bytes: "abcdef")])
            bench.store.open(bytesOf: try #require(bench.store.artifact("a")))
            let download = try #require(await bench.desk.opened.next())
            download.write(Array(sent.utf8))
            download.writer.finish()
            let error = await failure(bench, "a")
            #expect(error == .undecodable(Undecodable(route: "GET /v1/artifacts/a/content", field: "(body)", reason: said)))
            let left = (try? FileManager.default.contentsOfDirectory(atPath: bench.store.artifactFolder.path)) ?? []
            #expect(left.isEmpty, "nothing of a refused download is left: \(left)")
        }
    }

    @Test(arguments: [(100, 100), (30_000_000, SessionStore.artifactFetchLimit)])
    func aFetchStopsAtTheSizeItSaysAndAnUnaskedOneAtTheLimit(said: Int, stop: Int) async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await listed(bench, [artifact("a", size: said)])
        bench.store.open(bytesOf: try #require(bench.store.artifact("a")))
        let download = try #require(await bench.desk.opened.next())
        download.write([UInt8](repeating: 0x61, count: stop + 1))
        download.writer.finish()
        let error = await failure(bench, "a")
        #expect(error == .undecodable(Undecodable(route: "GET /v1/artifacts/a/content", field: "(body)", reason: "it ran past \(stop) bytes")))
    }

    @Test func aPageCalledAPDFIsNamedAndShownAsTheMarkupItIs() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let markup = "<!doctype html><p>hi</p>"
        try await listed(bench, [artifact("a", bytes: markup, kind: "pdf", filename: "report.pdf")])
        bench.store.open(bytesOf: try #require(bench.store.artifact("a")))
        let download = try #require(await bench.desk.opened.next())
        download.write(Array(markup.utf8))
        download.writer.finish()
        let file = try await written(bench, "a")
        #expect(file.lastPathComponent == "report.html" && bench.store.downloads["a"]?.state == .written(file, .page))
    }

    @Test func aPreviewKeepsItsArtifactAndItsFileThroughABreak() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await listed(bench, [artifact("a", bytes: "%PDF-1")], at: 3)
        bench.store.keep(artifact: "a")
        bench.store.open(bytesOf: try #require(bench.store.artifact("a")))
        let download = try #require(await bench.desk.opened.next())
        download.write(Array("%PDF-1".utf8))
        download.writer.finish()
        let file = try await written(bench, "a")
        bench.store.unlist(artifactsOf: threadID)
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 9) { me in
            me["channels"] = [["id": channelID, "name": "app", "agents_paused": false, "unread": true]]
        })
        let again = try await bench.asked("GET /v1/artifacts/a")
        #expect(bench.store.artifacts[threadID] == nil, "the list no screen shows is let go")
        #expect(bench.store.artifactPreview("a").artifact?.id == "a", "the kept artifact stays shown while it is read again")
        again.answer(HTTPResponse(
            status: 200, headers: ["seq": "9"], body: try JSONSerialization.data(withJSONObject: ["artifact": artifact("a", bytes: "%PDF-1"), "schema_version": 1])
        ))
        await bench.until { bench.store.reading == 0 }
        #expect(bench.store.artifactPreview("a").bytes == .written(file, .quickLook) && FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aGoneArtifactStaysGoneThroughABreak() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.keep(artifact: "gone")
        try await bench.asked("GET /v1/artifacts/gone").answer(try refusal("not_found", "Artifact not found.", status: 404))
        await bench.until { bench.store.artifactPreview("gone").gone }
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 9) { me in
            me["channels"] = [["id": channelID, "name": "app", "agents_paused": false, "unread": true]]
        })
        _ = try await bench.asked("GET /v1/artifacts/gone")
        #expect(bench.store.artifactPreview("gone").gone, "said gone while it is asked again")
    }

    /// The viewer and the file's name come from one snapshot of the artifact: a rename heard while its bytes arrive (a page called
    /// `x.html` holding an Office container, renamed `x.docx`) changes neither, so Quick Look is never handed a file named as a page.
    @Test func theViewerAndTheNameComeFromTheSnapshotTheBytesWereFetchedFor() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let office = String(decoding: [0x50, 0x4B, 0x03, 0x04] + [UInt8](repeating: 0x20, count: 22) + [19, 0, 0x20, 0x20] + Array("[Content_Types].xml".utf8), as: UTF8.self)
        try await listed(bench, [artifact("a", bytes: office, kind: "doc", filename: "x.html")], at: 3)
        bench.store.open(bytesOf: try #require(bench.store.artifact("a")))
        let download = try #require(await bench.desk.opened.next())
        stream.write(published(artifact("a", minutes: 1, bytes: office, kind: "doc", filename: "x.docx"), id: 30))
        await bench.until { bench.store.artifact("a")?.filename == "x.docx" }
        download.write(Array(office.utf8))
        download.writer.finish()
        let file = try await written(bench, "a")
        #expect(file.lastPathComponent == "x.html" && bench.store.downloads["a"]?.state == .written(file, .page))
    }

    @Test func aDownloadWhoseArtifactWentAwayStillEnds() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await listed(bench, [artifact("a", bytes: "abc")])
        bench.store.open(bytesOf: try #require(bench.store.artifact("a")))
        let download = try #require(await bench.desk.opened.next())
        bench.store.delete(artifact: "a")
        try await bench.asked("DELETE /v1/artifacts/a").answer(HTTPResponse(status: 204, body: Data()))
        await bench.until { bench.store.artifact("a") == nil }
        download.write(Array("abc".utf8))
        download.writer.finish()
        _ = try await written(bench, "a")
        #expect(bench.store.downloadTasks["a"] == nil, "no download is left on its way")
    }

    @Test func aGoneArtifactAListStillShowsIsReadAgainAndTheListClearsIt() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.keep(artifact: "a")
        try await bench.asked("GET /v1/artifacts/a").answer(try refusal("forbidden", "No.", status: 403))
        await bench.until { bench.store.artifactGone("a") }
        bench.store.release(artifact: "a")
        try await listed(bench, [artifact("a")])
        #expect(!bench.store.artifactGone("a"), "a list that holds it says it is there")
        bench.store.artifactsGone.insert("a")
        bench.store.keep(artifact: "a")
        _ = try await bench.asked("GET /v1/artifacts/a")
    }

    @Test func aHashThatIsNotTheBytesLowercaseHexIsRefused() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("bytes")
        try Data("abc".utf8).write(to: file)
        let digest = hash("abc")
        for said in ["", "sha256:" + digest, digest + " "] {
            let held = try SailJSON.decodeForTests(artifact("a", bytes: "abc").merging(["content_hash": said]) { $1 })
            #expect(throws: SailError.self) { _ = try SessionStore.settle(file, of: held, written: 3, digest: digest) }
        }
        let upper = try SailJSON.decodeForTests(artifact("a", bytes: "abc").merging(["content_hash": digest.uppercased()]) { $1 })
        #expect(throws: Never.self) { _ = try SessionStore.settle(file, of: upper, written: 3, digest: digest) }
    }

    @Test func aDownloadThePersonAskedForGoesPastTheUnaskedLimit() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let size = SessionStore.artifactFetchLimit + 1
        try await listed(bench, [artifact("a", size: size)])
        bench.store.open(bytesOf: try #require(bench.store.artifact("a")), asked: true)
        let download = try #require(await bench.desk.opened.next())
        download.write([UInt8](repeating: 0x61, count: size))
        download.writer.finish()
        let error = await failure(bench, "a")
        #expect(error == .undecodable(Undecodable(route: "GET /v1/artifacts/a/content", field: "(body)", reason: "its bytes are not the artifact's (the hash differs)")),
                "read to its end, its hash then checked")
    }

    @Test func aDeleteIsNotUndoneByAnEventKeptForAReadOnItsWay() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.list(artifactsOf: threadID)
        let first = try await bench.asked(Self.listed)
        bench.store.delete(artifact: "c")
        try await bench.asked("DELETE /v1/artifacts/c").answer(HTTPResponse(status: 204, body: Data()))
        await bench.until { bench.store.artifactDeleted("c") }
        stream.write(published(artifact("c", minutes: 9), id: 30))
        await bench.until { bench.store.cursor == Cursor(30) }
        first.answer(try page([artifact("a", minutes: 1)], seq: 3))
        await bench.until { bench.store.artifactsAt[threadID] != nil }
        #expect(bench.store.artifacts[threadID]?.map(\.id) == ["a"])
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
        #expect(refs.map(\.words.text) == ["Q1 model", "App.java", elsewhere])
        #expect(refs.map(\.opens) == [.artifact("art_q1"), .nothing, .thread(elsewhere)])
        #expect(refs.first?.artifactKind == .pdf)
        #expect(ThreadRef(MessageRef(kind: .known(.artifact), id: "x", label: "evil.pdf")).artifactKind == nil, "no kind guessed from a label")
        #expect(ThreadRef(MessageRef(kind: .known(.thread), id: "t", label: "a\u{202E}gpj.exe\u{0007}")).words.text == "agpj.exe")
    }
}
