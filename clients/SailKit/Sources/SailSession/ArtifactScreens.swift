import Foundation
import SailAPI

/// One artifact as its row says it, in a thread's list and on a message that refers to it: its kind, title and the line under it
/// (kind, size, who published it), the page it was exported to, and whether the person may delete it (its owner; the server alone
/// knows an admin, and says so to one who asks).
public struct ArtifactRow: Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: Artifact.Kind
    public let title: String
    public let detail: String
    public let link: URL?
    public let deletes: Bool
    /// A delete of it on its way.
    public let deleting: Bool

    public init(id: String, kind: Artifact.Kind, title: String, detail: String, link: URL? = nil, deletes: Bool = false, deleting: Bool = false) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.link = link
        self.deletes = deletes
        self.deleting = deleting
    }
}

/// The server's refusal of the person's delete of an artifact, in its words, until a screen has said it.
public struct ArtifactRefusal: Equatable, Sendable {
    public let artifact: String
    public let error: SailError
}

/// A thread's artifacts as their page shows them: the rows held, newest change first, nil until the first page is read; why a read
/// failed; whether more are left to read; and the refusal of a delete, in the server's words.
public struct ArtifactsScreen: Equatable, Sendable {
    public let rows: [ArtifactRow]?
    public let failed: SailError?
    public let more: Bool
    /// The cursor of the next page, which a screen asks for as it reaches the end, once a cursor.
    public let next: String?
    public let refused: ArtifactRefusal?
}

/// An artifact as its preview shows it: the artifact where the store holds it, why it could not be read, and its bytes as they stand.
public struct ArtifactPreview: Equatable, Sendable {
    public let artifact: Artifact?
    public let row: ArtifactRow?
    public let failed: SailError?
    public let bytes: ArtifactDownload.State?
    public let refused: ArtifactRefusal?
    /// The server has no artifact by this id for the person: its read, or its bytes, refused as not found or forbidden.
    public let gone: Bool

    public init(artifact: Artifact?, row: ArtifactRow?, failed: SailError?, bytes: ArtifactDownload.State?, refused: ArtifactRefusal?, gone: Bool = false) {
        self.artifact = artifact
        self.row = row
        self.failed = failed
        self.bytes = bytes
        self.refused = refused
        self.gone = gone
    }
}

extension SessionStore {
    /// Thread `id`'s artifacts' page.
    public func artifactsScreen(thread id: String) -> ArtifactsScreen {
        let refused = artifacts[id]?.lazy.compactMap { [self] in refusal(of: $0.id) }.first
        return ArtifactsScreen(
            rows: artifacts[id].map { list in list.map { row(of: $0) } }, failed: failed[.artifacts(id)], more: artifactsNext[id] != nil, next: artifactsNext[id],
            refused: refused
        )
    }

    /// Artifact `id`'s preview.
    public func artifactPreview(_ id: String) -> ArtifactPreview {
        let held = artifact(id)
        return ArtifactPreview(
            artifact: held, row: held.map { row(of: $0) }, failed: failed[.artifact(id)], bytes: downloads[id]?.state, refused: refusal(of: id), gone: artifactGone(id)
        )
    }

    private func refusal(of id: String) -> ArtifactRefusal? {
        if case let .failed(error)? = artifactDeletes[id] { ArtifactRefusal(artifact: id, error: error) } else { nil }
    }

    /// `artifact` as its row says it, its publisher named as its channel's members name them.
    public func row(of artifact: Artifact) -> ArtifactRow {
        let me = me?.person
        let by = artifact.channelID.flatMap { name(of: artifact.createdBy, in: $0) } ?? (artifact.createdBy == me?.id ? me?.name : nil)
        return ArtifactRow(
            id: artifact.id, kind: artifact.kind.known ?? .file, title: ArtifactWords.clean(artifact.title), detail: ArtifactWords.detail(artifact, by: by.map(ArtifactWords.clean)),
            link: artifact.sourceURL.flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" && $0.host != nil ? $0 : nil },
            deletes: artifact.ownerID == me?.id, deleting: artifactDeletes[artifact.id] == .deleting
        )
    }
}

extension Open {
    /// The word this client knows, nil for one a newer server sent.
    var known: Known? {
        if case let .known(known) = self { known } else { nil }
    }
}
