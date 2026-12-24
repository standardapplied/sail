import Foundation
import SailAPI

/// The demo server's sign-ins that the server drives (WIRE.md 4zk): a start answered with the recorded start of the harness asked
/// (Claude Code's for any harness that recorded none), its id kept, its end a quarter of an hour from now as the server sets it, and its
/// codes the demo's own, plainly made up; a read answered as the start; a code answered done, or with the recorded refusal of a code
/// cut short (`malformed`) or of one the harness refused (`refused`); a cancel as recorded. With `hangs`, a start is never answered
/// (its page on its way, for a frame of that).
public struct GuidedSignInScript: DemoScript, Equatable {
    public enum Code: Equatable, Sendable {
        case completes, malformed, refused
    }

    let code: Code
    let hangs: Bool

    public init(code: Code = .completes, hangs: Bool = false) {
        self.code = code
        self.hangs = hangs
    }

    /// The demo's code to enter on the page, which no harness would print.
    public static let userCode = "DEMO-0000"
    /// The demo's code pasted from the page, which no page would give.
    public static let pasted = "demo-code-not-real#demo-state"
    /// A code cut short: no `#` in it.
    public static let cut = "demo-code-not-real"

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        let path = (request.path.removingPercentEncoding ?? request.path).split(separator: "?").first.map(String.init) ?? ""
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 4, parts[0] == "v1", parts[1] == "agents", parts[3] == "sign-in" else { return nil }
        let harness = parts[2]
        switch (request.method, parts.count) {
        case (.post, 4):
            if hangs {
                try? await Task.sleep(for: .seconds(3600))
                return nil
            }
            return start(harness, goldens: goldens, status: nil)
        case (.get, 5):
            return start(harness, goldens: goldens, status: 200)
        case (.post, 6) where parts[5] == "code":
            switch code {
            case .completes: return try? goldens.exchange("agent-sign-in-code-completed", in: "wire").response
            case .malformed: return try? goldens.exchange("refusal-agent-sign-in-code-malformed", in: "wire").response
            case .refused: return try? goldens.exchange("refusal-agent-sign-in-code-refused", in: "wire").response
            }
        case (.delete, 5):
            return try? goldens.exchange("agent-sign-in-cancelled", in: "wire").response
        default:
            return nil
        }
    }

    /// The recorded start of `harness`, for it, ending a quarter of an hour from now, with the demo's code; at `status` where given.
    private func start(_ harness: String, goldens: DemoGoldens, status: Int?) -> HTTPResponse? {
        let name = switch harness {
        case "codex": "agent-sign-in-start-codex"
        case "antigravity": "agent-sign-in-start-antigravity"
        default: "agent-sign-in-start-claude"
        }
        guard let recorded = try? goldens.exchange(name, in: "wire"), var body = try? recorded.object() else { return nil }
        body["harness"] = harness
        body["expires_at"] = ISO8601DateFormatter().string(from: Date().addingTimeInterval(15 * 60))
        if body["user_code"] != nil { body["user_code"] = Self.userCode }
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        return HTTPResponse(status: status ?? recorded.status, headers: recorded.headers, body: data)
    }
}
