import SailAPI

/// The demo server refusing every rename of a thread, in the recorded refusal of one by a person who is not its owner, its channel's
/// creator or an admin (WIRE.md 4zi): for a frame of the rename the server did not take (`-rename-refused`).
public struct ThreadRenameRefusals: DemoScript {
    public init() {}

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let parts = request.path.split(separator: "?").first.map { $0.split(separator: "/") } ?? []
        guard request.method == .patch, parts.count == 3, parts[1] == "threads" else { return nil }
        return try? goldens.exchange("refusal-thread-rename-forbidden", in: "wire").response
    }
}
