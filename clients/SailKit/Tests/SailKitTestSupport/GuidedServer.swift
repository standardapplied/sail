import Foundation
import SailAPI

/// The server as a test plays it for sign-ins: each request, by its method and path, answered in order with what the test queued,
/// a recorded golden at its status (or another status; `wire/`, else `wire-next/`, where the reattach's refusals stay), a failure,
/// or a golden held until the test lets it go. It keeps what was asked; a code sent is kept apart and its route named "POST code", so
/// nothing that prints the routes prints it. The phone's suites and SailKit's share it.
public actor GuidedServer: Transport {
    public enum Reply: Sendable {
        case golden(String, status: Int? = nil)
        case held(String, status: Int? = nil)
        case status(Int)
        case fail(SailError)
        /// A refusal as the server words it, at `status`: one it sends that no golden records.
        case refusal(Int, String, String)
        /// Claude Code's recorded flow, over in `state` (`failed`, `expired`) with `error`, as a read of it says.
        case over(String, String)
        /// Claude Code's recorded start with its page at another address.
        case page(String)
    }

    private var replies: [String: [Reply]] = [:]
    public private(set) var sent: [String] = []
    public private(set) var codes: [String] = []
    public private(set) var reads = 0
    private var held: [CheckedContinuation<Void, Never>] = []

    public init() throws {}

    public var waiting: Int {
        held.count
    }

    public func answer(_ method: HTTPMethod, _ path: String, _ reply: Reply) throws {
        replies["\(method.rawValue) \(path)", default: []].append(reply)
    }

    /// Whether what `condition` asks of the server holds within five seconds.
    public func until(_ condition: @Sendable (isolated GuidedServer) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(self) {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    public func release() {
        for wait in held { wait.resume() }
        held = []
    }

    public func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        let route = "\(request.method.rawValue) \(request.path)"
        if request.path.hasSuffix("/code") {
            sent.append("POST code")
            let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }
            codes.append(body?["code"] ?? "")
        } else {
            sent.append(route)
        }
        if request.method == .get { reads += 1 }
        guard var queue = replies[route], !queue.isEmpty else { throw .unreachable("no answer queued") }
        let reply = queue.removeFirst()
        replies[route] = queue
        switch reply {
        case let .golden(name, status):
            return try Self.response(name, status: status)
        case let .held(name, status):
            await withCheckedContinuation { (wait: CheckedContinuation<Void, Never>) in held.append(wait) }
            return try Self.response(name, status: status)
        case let .status(status):
            return HTTPResponse(status: status, body: Data())
        case let .fail(error):
            throw error
        case let .refusal(status, code, message):
            let error: [String: Any] = ["code": code, "message": message, "field_errors": [] as [Any]]
            return HTTPResponse(status: status, body: Self.json(["error": error, "schema_version": 1]))
        case let .over(state, error):
            return try Self.altered(status: 200) { body in
                for key in ["url", "code_hint", "hint", "expires_at"] { body[key] = nil }
                (body["state"], body["error"]) = (state, error)
            }
        case let .page(address):
            return try Self.altered(status: 201) { body in body["url"] = address }
        }
    }

    private static func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private static func altered(status: Int, _ change: (inout [String: Any]) -> Void) throws(SailError) -> HTTPResponse {
        let recorded = try response("agent-sign-in-start-claude", status: status)
        guard var body = (try? JSONSerialization.jsonObject(with: recorded.body)) as? [String: Any] else { throw .unreachable("no body") }
        change(&body)
        return HTTPResponse(status: status, headers: recorded.headers, body: json(body))
    }

    public func open(_: HTTPRequest) throws(SailError) -> HTTPStream {
        throw .unreachable("no stream")
    }

    private static func response(_ name: String, status: Int?) throws(SailError) -> HTTPResponse {
        do {
            let exchange = try (try? Exchange(name, in: "wire")) ?? Exchange(name, in: "wire-next")
            return HTTPResponse(status: status ?? exchange.status, headers: exchange.headers, body: exchange.body)
        } catch {
            throw .unreachable("no golden \(name)")
        }
    }
}
