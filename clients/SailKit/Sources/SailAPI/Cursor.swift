/// A place in the server's one sequence of changes: what a `GET` answers with (header `Seq`) is
/// true at it, and the event stream is opened after the earliest one the app holds. Not a
/// message's `seq`, which counts inside its thread.
public struct Cursor: Hashable, Comparable, Sendable {
    public let value: Int

    public init(_ value: Int) {
        self.value = value
    }

    /// The cursor `header` spells, or nil when it is not a number.
    public init?(header: String) {
        guard let value = Int(header) else { return nil }
        self.init(value)
    }

    public static func < (first: Self, second: Self) -> Bool {
        first.value < second.value
    }
}

extension SailClient {
    /// The answer `endpoint` gives and the cursor it is true at. An answer with no cursor is
    /// refused as unreadable: what the app keeps from it could not be placed in the stream.
    public func read<Response>(
        _ endpoint: Endpoint<Response>
    ) async throws(SailError) -> (response: Response, cursor: Cursor) {
        let (response, position) = try await positioned(endpoint)
        guard let cursor = position.flatMap(Cursor.init(header:)) else {
            throw .undecodable(Undecodable(route: endpoint.request.route, field: "Seq", reason: "the header is missing or not a number"))
        }
        return (response, cursor)
    }
}
