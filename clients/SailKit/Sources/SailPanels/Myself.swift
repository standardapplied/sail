import SailSession

/// The person signed in, as a write's `updated_by` may name them (WIRE.md 4zze): by their id on their own skills, by their handle on
/// the company's skills and on every connector.
public struct Myself: Equatable, Sendable {
    public let id: String?
    public let handle: String?

    public init(id: String? = nil, handle: String? = nil) {
        self.id = id
        self.handle = handle
    }

    /// As `store` holds them and their sign-in, standing as `standing`, names them.
    @MainActor
    public init(_ store: SessionStore?, standing: AgentsStanding) {
        self.init(id: store?.me?.person.id, handle: standing.handle)
    }

    /// Whether `by` is the person: a write of theirs is told as theirs.
    public func wrote(_ by: String?) -> Bool {
        by.map { $0 == id || $0 == handle } ?? false
    }
}
