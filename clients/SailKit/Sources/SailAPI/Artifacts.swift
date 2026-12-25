import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A durable deliverable an agent or a person published (WIRE.md section 4za): a document, sheet, deck, PDF, page, code, image, data or
/// any other file, held by the server as bytes under its hash, visible by its `scope`. Its bytes are read apart, by ``SailClient/download(artifact:to:holding:progress:)``.
/// Its shape is `ArtifactStore.Artifact.toWire()`: no golden of it is recorded yet.
public struct Artifact: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    /// What it is called: the title it was published under, else its file's name; at most 240 characters.
    public let title: String
    public let kind: Open<Kind>
    public let mimeType: String
    public let filename: String
    /// The SHA-256 of its bytes, which its content's `ETag` is: the bytes of an artifact never change.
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

    /// The kinds the server files an artifact under (`artifacts.kind`).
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

extension Route {
    package static let artifacts = ["v1", "artifacts"]

    package static func artifact(_ id: String) -> [String] {
        artifacts + [id]
    }

    package static func artifacts(thread id: String) -> [String] {
        thread(id) + ["artifacts"]
    }
}

extension Endpoint where Response == ArtifactPage {
    /// A page of the artifacts of thread `id` the caller may see, newest change first: the first, or the one after `cursor`.
    public static func artifacts(thread id: String, cursor: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.artifacts(thread: id), query: [("limit", limit.map(String.init)), ("cursor", cursor)])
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

/// What a download of an artifact's bytes came to: written to the file asked, or the file already held is its bytes still (`304`).
public enum ArtifactFetch: Equatable, Sendable {
    case written(bytes: Int)
    case unchanged
}

extension SailClient {
    /// The request for artifact `id`'s bytes, as this caller sends it: its token in the header alone, never in the path, and the hash
    /// of a file held of it, so the server answers `304` rather than the same bytes again.
    package func contentRequest(artifact id: String, holding hash: String?) -> HTTPRequest {
        var request = authorized(HTTPRequest(.get, Route.artifact(id) + ["content"]))
        if let hash { request.headers["If-None-Match"] = "\"\(hash)\"" }
        return request
    }

    /// Artifact `id`'s bytes streamed to `file` as they arrive, never held whole: a chunk at a time, and `progress` told the bytes
    /// written and the whole, where the answer says it. `hash` names the bytes of a file already held at `file`, which a `304` keeps.
    /// A refusal is the server's words, a session ended is ``SignIn/ended``; on any failure, or a cancel, the part written is removed.
    public func download(
        artifact id: String, to file: URL, holding hash: String? = nil, progress: @escaping @Sendable (Int, Int?) -> Void = { _, _ in }
    ) async throws(SailError) -> ArtifactFetch {
        let request = contentRequest(artifact: id, holding: hash)
        let stream = try await transport.open(request)
        if stream.status == 304 { return .unchanged }
        guard (200 ..< 300).contains(stream.status) else {
            let answer = HTTPResponse(status: stream.status, headers: stream.headers, body: await stream.collected(upTo: 64 * 1024))
            let refusal = SailJSON.refusal(answer, route: request.route)
            try sessionEnded(by: refusal)
            throw refusal
        }
        let whole = stream.headers["content-length"].flatMap(Int.init)
        do {
            return .written(bytes: try await write(stream.body, to: file, whole: whole, progress: progress))
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private func write(
        _ body: AsyncThrowingStream<[UInt8], any Error>, to file: URL, whole: Int?, progress: @Sendable (Int, Int?) -> Void
    ) async throws(SailError) -> Int {
        guard FileManager.default.createFile(atPath: file.path, contents: nil), let handle = try? FileHandle(forWritingTo: file) else {
            throw .unsendable("The file for the download cannot be made.")
        }
        defer { try? handle.close() }
        var written = 0
        do {
            for try await chunk in body {
                try Task.checkCancellation()
                try handle.write(contentsOf: chunk)
                written += chunk.count
                progress(written, whole)
            }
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
