import Foundation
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

/// The demo's server never answering what settles an item from its row (an answer, a resume, Mark done, a snooze), for a frame of
/// a row whose button is busy (`-inbox-hangs`).
public struct InboxHangs: DemoScript {
    public init() {}

    public func answer(_ request: HTTPRequest, goldens _: DemoGoldens) async -> HTTPResponse? {
        let path = request.path
        let settles = [":answer", "%3Aanswer", ":resume", "%3Aresume", ":done", "%3Adone", ":snooze", "%3Asnooze"].contains { path.hasSuffix($0) }
        guard request.method == .post, settles else { return nil }
        try? await Task.sleep(for: .seconds(3600))
        return HTTPResponse(status: 503, body: Data())
    }
}
