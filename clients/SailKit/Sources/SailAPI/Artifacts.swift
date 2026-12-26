import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A durable deliverable an agent or a person published (WIRE.md sections 4za, 4zn): a document, sheet, deck, PDF, page, code, image,
/// data or any other file, held by the server as bytes under its hash, visible by its `scope`. Its bytes are read apart, by
/// ``SailClient/download(artifact:to:limit:chunk:progress:)``.
public struct Artifact: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    /// What it is called: the title it was published under, else its file's name; at most 240 characters.
    public let title: String
    public let kind: Open<Kind>
    public let mimeType: String
    public let filename: String
    /// The SHA-256 of its bytes, which its content's `ETag` is (immutable for standard artifacts; widget artifacts may be updated in place with `Cache-Control: private, no-cache`).
    public let contentHash: String
    public let sizeBytes: Int
    public let scope: Open<Scope>
    public let channelID: String?
    public let threadID: String?
    /// Who may delete it, with an admin of the company where it is not a person's own.
    public let ownerID: String
    /// Who published it: the owner, or the agent that did for them.
    public let createdBy: String
    /// Where in the thread's workspace it was published from, where it was.
    public let workspacePath: String?
    /// Where it was exported to (a Drive or OneDrive page), where it was.
    public let sourceURL: String?
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: String, title: String, kind: Open<Kind>, mimeType: String, filename: String, contentHash: String, sizeBytes: Int, scope: Open<Scope>,
        channelID: String? = nil, threadID: String? = nil, ownerID: String, createdBy: String, workspacePath: String? = nil, sourceURL: String? = nil,
        createdAt: Date, updatedAt: Date
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.mimeType = mimeType
        self.filename = filename
        self.contentHash = contentHash
        self.sizeBytes = sizeBytes
        self.scope = scope
        self.channelID = channelID
        self.threadID = threadID
        self.ownerID = ownerID
        self.createdBy = createdBy
        self.workspacePath = workspacePath
        self.sourceURL = sourceURL
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// The kinds the server files an artifact under (`artifacts.kind`). Newer kinds such as `"widget"` decode as `.unknown("widget")` until the UI adopts them.
    public enum Kind: String, CaseIterable, Sendable {
        case doc, sheet, slides, pdf, html, code, image, data, file
    }

    /// Who may see it: the thread's people, the channel's, the whole company, or its owner alone.
    public enum Scope: String, CaseIterable, Sendable {
        case thread, channel, company, person
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, kind, filename, scope
        case mimeType = "mime_type"
        case contentHash = "content_hash"
        case sizeBytes = "size_bytes"
        case channelID = "channel_id"
        case threadID = "thread_id"
        case ownerID = "owner_id"
        case createdBy = "created_by"
        case workspacePath = "workspace_path"
        case sourceURL = "source_url"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

/// A page of artifacts, newest change first; `next` is the cursor of the page after it, absent on the last.
public struct ArtifactPage: Codable, Equatable, Sendable {
    public let artifacts: [Artifact]
    public let next: String?

    public init(artifacts: [Artifact], next: String? = nil) {
        self.artifacts = artifacts
        self.next = next
    }

    private enum CodingKeys: String, CodingKey {
        case artifacts
        case next = "next_cursor"
    }
}

/// One artifact as `GET /v1/artifacts/{id}` answers it.
public struct ArtifactAnswer: Codable, Equatable, Sendable {
    public let artifact: Artifact

    public init(artifact: Artifact) {
        self.artifact = artifact
    }
}

/// What `artifact.deleted` tells an artifact's audience (WIRE.md section 4zn, R3): the deleted artifact's id, scope and optional
/// channel/thread ids.
public struct ArtifactDeleted: Codable, Equatable, Sendable {
    public let id: String
    public let scope: Open<Artifact.Scope>
    public let channelID: String?
    public let threadID: String?

    public init(id: String, scope: Open<Artifact.Scope>, channelID: String? = nil, threadID: String? = nil) {
        self.id = id
        self.scope = scope
        self.channelID = channelID
        self.threadID = threadID
    }

    private enum CodingKeys: String, CodingKey {
        case id, scope
        case channelID = "channel_id"
        case threadID = "thread_id"
    }
}

/// Persisted JSON state of a sandboxed interactive HTML widget (WIRE.md section 4zq, R1), as `GET` and `PUT /v1/artifacts/{id}/state` answer it.
public struct WidgetState: Codable, Equatable, Sendable {
    public let artifactID: String
    public let version: Int64
    public let state: [String: JSONValue]
    public let updatedBy: String
    public let updatedAt: Date

    public init(artifactID: String, version: Int64, state: [String: JSONValue], updatedBy: String, updatedAt: Date) {
        self.artifactID = artifactID
        self.version = version
        self.state = state
        self.updatedBy = updatedBy
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case version, state
        case artifactID = "artifact_id"
        case updatedBy = "updated_by"
        case updatedAt = "updated_at"
    }
}

/// What `widget.state.changed` tells an artifact's audience (WIRE.md section 4zq, R1).
public struct WidgetStateChanged: Codable, Equatable, Sendable {
    public let artifactID: String
    public let channelID: String?
    public let threadID: String?
    public let version: Int64
    public let state: [String: JSONValue]
    public let updatedBy: String
    public let updatedAt: Date

    public init(
        artifactID: String, channelID: String? = nil, threadID: String? = nil, version: Int64,
        state: [String: JSONValue], updatedBy: String, updatedAt: Date
    ) {
        self.artifactID = artifactID
        self.channelID = channelID
        self.threadID = threadID
        self.version = version
        self.state = state
        self.updatedBy = updatedBy
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case version, state
        case artifactID = "artifact_id"
        case channelID = "channel_id"
        case threadID = "thread_id"
        case updatedBy = "updated_by"
        case updatedAt = "updated_at"
    }
}

/// What a `409 Conflict` from `PUT /v1/artifacts/{id}/state` carries alongside the refusal: the server's current `version` and `state`.
public struct WidgetStateConflict: Decodable, Equatable, Sendable {
    public let error: Refusal
    public let version: Int64
    public let state: [String: JSONValue]

    public init(error: Refusal, version: Int64, state: [String: JSONValue]) {
        self.error = error
        self.version = version
        self.state = state
    }
}

/// The outcome of `PUT /v1/artifacts/{id}/state`: the saved state at its cursor, or a `409 Conflict` with the server's current version and state.
public enum WidgetStateUpdateResult: Equatable, Sendable {
    case updated(WidgetState, cursor: Cursor)
    case conflict(WidgetStateConflict)
}

private struct WidgetStateReplaceBody: Encodable {
    let expectedVersion: Int64?
    let state: [String: JSONValue]

    private enum CodingKeys: String, CodingKey {
        case state
        case expectedVersion = "expected_version"
    }
}

private struct WidgetStatePatchBody: Encodable {
    let expectedVersion: Int64?
    let patch: [String: JSONValue]

    private enum CodingKeys: String, CodingKey {
        case patch
        case expectedVersion = "expected_version"
    }
}

private struct WidgetActionBody: Encodable {
    let clientID: ClientID
    let action: String
    let text: String?
    let payload: [String: JSONValue]?
    let when: Delivery?
    let mentions: [String]?

    private enum CodingKeys: String, CodingKey {
        case action, text, payload, when, mentions
        case clientID = "client_id"
    }
}

extension Route {
    package static let artifacts = ["v1", "artifacts"]

    package static func artifact(_ id: String) -> [String] {
        artifacts + [id]
    }

    package static func widgetState(_ id: String) -> [String] {
        artifact(id) + ["state"]
    }

    package static func artifacts(thread id: String) -> [String] {
        thread(id) + ["artifacts"]
    }
}

extension Endpoint where Response == WidgetState {
    /// Reads the persisted JSON state of widget `id`.
    public static func widgetState(_ id: String) -> Self {
        Self(.get, Route.widgetState(id))
    }

    /// Replaces the persisted JSON state of widget `id`, optionally guarded by `expectedVersion`.
    public static func replaceWidgetState(
        _ id: String, state: [String: JSONValue], expectedVersion: Int64? = nil
    ) throws(SailError) -> Self {
        let body = WidgetStateReplaceBody(expectedVersion: expectedVersion, state: state)
        return Self(.put, Route.widgetState(id), body: try SailJSON.encode(body))
    }

    /// Applies an RFC 7396 JSON Merge Patch to the persisted state of widget `id`, optionally guarded by `expectedVersion`.
    public static func patchWidgetState(
        _ id: String, patch: [String: JSONValue], expectedVersion: Int64? = nil
    ) throws(SailError) -> Self {
        let body = WidgetStatePatchBody(expectedVersion: expectedVersion, patch: patch)
        return Self(.put, Route.widgetState(id), body: try SailJSON.encode(body))
    }
}

extension Endpoint where Response == PostAnswer {
    /// Posts a structured `widget_action` message from widget `id` into its thread, waking the thread's agent when permitted.
    public static func widgetAction(
        _ id: String, clientID: ClientID, action: String, text: String? = nil,
        payload: [String: JSONValue]? = nil, when: Delivery? = nil, mentions: [String] = []
    ) throws(SailError) -> Self {
        let body = WidgetActionBody(
            clientID: clientID, action: action, text: text, payload: payload, when: when,
            mentions: mentions.isEmpty ? nil : mentions
        )
        return Self(.post, Route.artifact(id), action: "action", body: try SailJSON.encode(body))
    }
}

extension Endpoint where Response == ArtifactPage {
    /// A page of the artifacts of thread `id` the caller may see, newest change first: the first, or the one after `cursor`.
    public static func artifacts(thread id: String, cursor: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.artifacts(thread: id), query: [("limit", limit.map(String.init)), ("cursor", cursor)])
    }

    /// A page of every artifact the caller may see across the company (WIRE.md 4za, `GET /v1/artifacts` with no query), newest change
    /// first: the first, or the one after `cursor`.
    public static func artifacts(cursor: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.artifacts, query: [("limit", limit.map(String.init)), ("cursor", cursor)])
    }
}

extension Endpoint where Response == ArtifactAnswer {
    /// Artifact `id`, as the caller may see it; `404` when it is gone or not theirs to see.
    public static func artifact(_ id: String) -> Self {
        Self(.get, Route.artifact(id))
    }
}

extension Endpoint where Response == NoContent {
    /// Deletes artifact `id`: its owner may, and an admin where it is not a person's own; anyone else is refused in the server's words.
    public static func deleteArtifact(_ id: String) -> Self {
        Self(.delete, Route.artifact(id))
    }
}

extension SailClient {
    /// Replaces or patches widget `id`'s state via `endpoint`, returning `.conflict` on `409` with the server's current `version` and `state`.
    public func updateWidgetState(_ endpoint: Endpoint<WidgetState>) async throws(SailError) -> WidgetStateUpdateResult {
        let answer = try await transport.send(authorized(endpoint.request))
        if answer.status == 409 {
            return .conflict(try SailJSON.decode(WidgetStateConflict.self, from: answer.body, route: endpoint.request.route))
        }
        do throws(SailError) {
            let saved = try endpoint.decode(answer)
            guard let cursor = answer.position.flatMap(Cursor.init(header:)) else {
                throw .undecodable(Undecodable(route: endpoint.request.route, field: "Seq", reason: "the header is missing or not a number"))
            }
            return .updated(saved, cursor: cursor)
        } catch {
            try sessionEnded(by: error)
            throw error
        }
    }

    /// The most bytes of one artifact the server holds (`ArtifactStore.MAX_ARTIFACT_BYTES`), past which no download goes on.
    public static let artifactCeiling = 50 * 1024 * 1024

    /// The request for artifact `id`'s bytes, as this caller sends it: its token in the header alone, never in the path.
    package func contentRequest(artifact id: String) -> HTTPRequest {
        authorized(HTTPRequest(.get, Route.artifact(id) + ["content"]))
    }

    /// Artifact `id`'s bytes streamed to `file` as they arrive, never held whole: a chunk at a time, each handed to `chunk` (a digest
    /// of them) and `progress` told the bytes written and the whole. Only a `200` is read. The download fails, and what it wrote is
    /// removed, past the least of `limit`, ``artifactCeiling``, the `expected` size the artifact says and the `Content-Length` the
    /// answer names, on a length that is no length, when it ends short of its `Content-Length`, on a cancel, or as the connection
    /// breaks; so a file left is whole as the answer said it. A refusal is the server's words, a session ended ``SignIn/ended``.
    /// Answers the bytes written.
    public func download(
        artifact id: String, to file: URL, limit: Int, expected: Int? = nil, chunk: @escaping @Sendable ([UInt8]) -> Void = { _ in },
        progress: @escaping @Sendable (Int, Int?) -> Void = { _, _ in }
    ) async throws(SailError) -> Int {
        let request = contentRequest(artifact: id)
        let stream = try await transport.open(request)
        guard stream.status == 200 else {
            let answer = HTTPResponse(status: stream.status, headers: stream.headers, body: await stream.collected(upTo: 64 * 1024))
            let refusal = (200 ..< 300).contains(stream.status) ? .unexpected(route: request.route, status: stream.status) : SailJSON.refusal(answer, route: request.route)
            try sessionEnded(by: refusal)
            throw refusal
        }
        let told = stream.headers["content-length"]
        let whole = told.flatMap(Int.init)
        if told != nil, whole.map({ $0 < 0 }) ?? true { throw Self.unread(request, "its length '\(told ?? "")' is no length") }
        let cap = min(limit, Self.artifactCeiling, expected.map { max($0, 0) } ?? Int.max)
        if let whole, whole > cap { throw Self.unread(request, "it is \(whole) bytes, more than \(cap)") }
        let bound = min(cap, whole ?? Int.max)
        do throws(SailError) {
            let written = try await write(stream.body, to: file, bound: bound, whole: whole, chunk: chunk, progress: progress, route: request)
            if let whole, written != whole { throw Self.unread(request, "it ended at \(written) of \(whole) bytes") }
            return written
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    /// Why the bytes of an answer cannot be taken as the artifact's.
    package static func unread(_ request: HTTPRequest, _ reason: String) -> SailError {
        .undecodable(Undecodable(route: request.route, field: "(body)", reason: reason))
    }

    private func write(
        _ body: AsyncThrowingStream<[UInt8], any Error>, to file: URL, bound: Int, whole: Int?, chunk: @Sendable ([UInt8]) -> Void,
        progress: @Sendable (Int, Int?) -> Void, route request: HTTPRequest
    ) async throws(SailError) -> Int {
        guard ArtifactFiles.make(file), let handle = try? FileHandle(forWritingTo: file) else {
            throw .unsendable("The file for the download cannot be made.")
        }
        defer { try? handle.close() }
        var written = 0
        do {
            for try await bytes in body {
                try Task.checkCancellation()
                guard written + bytes.count <= bound else { throw Self.unread(request, "it ran past \(bound) bytes") }
                try handle.write(contentsOf: bytes)
                chunk(bytes)
                written += bytes.count
                progress(written, whole)
            }
            try Task.checkCancellation()
        } catch let error as SailError {
            throw error
        } catch is CancellationError {
            throw .unreachable("cancelled")
        } catch {
            throw .unreachable(error.localizedDescription)
        }
        return written
    }
}

/// How the app makes the files it writes an artifact's bytes into: readable only while the device is unlocked, where the platform
/// protects files.
package enum ArtifactFiles {
    package static func make(_ file: URL) -> Bool {
        #if os(iOS)
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        #else
        let attributes: [FileAttributeKey: Any]? = nil
        #endif
        return FileManager.default.createFile(atPath: file.path, contents: nil, attributes: attributes)
    }
}
