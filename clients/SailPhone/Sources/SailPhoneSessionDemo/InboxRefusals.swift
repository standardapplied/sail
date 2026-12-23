import SailAPI

/// The demo's server refusing every answer to an ask and every resume of a paused agent in the recorded refusal's words, for a frame
/// of a row that says why it was refused (`-inbox-refuses`).
public struct InboxRefusals: DemoScript {
    public init() {}

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let path = request.path
        let settles = [":answer", "%3Aanswer", ":resume", "%3Aresume"].contains { path.hasSuffix($0) }
        guard request.method == .post, settles else { return nil }
        return try? goldens.exchange("refusal-answer-already", in: "wire-next").response
    }
}
