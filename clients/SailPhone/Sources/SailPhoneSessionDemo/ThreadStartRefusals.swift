import SailAPI

/// The demo server refusing every new thread, in the recorded refusal of a mention it does not know: for a frame of a new thread the
/// server did not take (`-newthread-refuses`).
public struct ThreadStartRefusals: DemoScript {
    public init() {}

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let path = request.path
        guard request.method == .post, path.hasPrefix("/v1/channels/"), path.hasSuffix("/threads") else { return nil }
        return try? goldens.exchange("refusal-mention", in: "wire-next").response
    }
}
