import SailAPI

/// A thing a message refers to, as its line shows it (WIRE.md section 4zg): the reference as sent, the words it is shown by, the
/// artifact where it is one the store holds, and what pressing it opens. The server says nothing of whether the reader may open what a
/// reference names, so a reference to an artifact or a thread offers it and the place opened says when it is not theirs, or gone; a
/// file of the workspace and a skill open nowhere on a phone yet, and stand as quiet words.
public struct ThreadRef: Equatable, Sendable {
    /// What pressing it opens: an artifact's preview, a thread, or nothing.
    public enum Opens: Equatable, Hashable, Sendable {
        case artifact(String)
        case thread(String)
        case nothing
    }

    public let ref: MessageRef
    public let artifact: Artifact?

    public init(_ ref: MessageRef, artifact: Artifact? = nil) {
        self.ref = ref
        self.artifact = artifact
    }

    /// The words it is shown by: the artifact's title where it is held, else the label sent, else the last part of its id.
    public var words: String {
        if let artifact { return artifact.title }
        if let label = ref.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty { return label }
        return ref.id.split(separator: "/").last.map(String.init) ?? ref.id
    }

    public var opens: Opens {
        switch ref.kind {
        case .known(.artifact): .artifact(ref.id)
        case .known(.thread): .thread(ref.id)
        case .known(.file), .known(.skill), .unknown: .nothing
        }
    }

    /// The kind of artifact it names: the held artifact's, else the one its words' extension says as the server infers it from a file's
    /// name (`ArtifactKinds.inferKind`), else a file.
    public var artifactKind: Artifact.Kind {
        if case let .known(kind)? = artifact?.kind { return kind }
        return ArtifactWords.kind(ofFile: words)
    }
}
