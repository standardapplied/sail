import SailAPI

/// The demo server that cannot say what the person may do (`-fake-whoami unread`): `GET /v1/whoami` is refused for now, as a server
/// starting again refuses it, so every page withholds what it offers and says why.
public struct UnreadStanding: DemoScript {
    public init() {}

    public func answer(_ request: HTTPRequest, goldens _: DemoGoldens) async -> HTTPResponse? {
        guard request.method == .get, request.path == "/v1/whoami" else { return nil }
        return DemoFoundations.refused(503, code: "unavailable", "The server is starting. Try again in a moment.")
    }
}
