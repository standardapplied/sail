import Foundation
import SailAPI

/// The demo server's sign-ins to a harness (`POST /v1/agents/{harness}:sign-in-ticket`, WIRE.md 4u): the recorded ticket, for whichever
/// harness is asked, the harness and session as the request names them, as a test alters a golden; or with `refuses`, the recorded
/// refusal of a sign-in in a thread the person does not own, in its words (`-sign-in-refused`).
public struct SignInTickets: DemoScript {
    let refuses: Bool

    public init(refuses: Bool = false) {
        self.refuses = refuses
    }

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let path = (request.path.removingPercentEncoding ?? request.path).split(separator: "?").first.map(String.init) ?? ""
        let prefix = "/v1/agents/", suffix = ":sign-in-ticket"
        guard request.method == .post, path.hasPrefix(prefix), path.hasSuffix(suffix) else { return nil }
        let harness = String(path.dropFirst(prefix.count).dropLast(suffix.count))
        if refuses { return try? goldens.exchange("refusal-agent-sign-in-not-owner", in: "wire").response }
        guard let recorded = try? goldens.exchange("agent-sign-in-ticket", in: "wire"), var body = try? recorded.object() else { return nil }
        body["harness"] = harness
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        return HTTPResponse(status: recorded.response.status, headers: recorded.response.headers, body: data)
    }
}
