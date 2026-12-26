import Foundation
import SailAPI

/// The demo server answering the person's passkeys as a frame of the Account page needs: never, for a frame of their skeleton while
/// they are read (`-passkeys loading`); or not at all, as a server out of reach, for a frame of the read failing (`-passkeys failed`).
public struct DemoPasskeysRead: DemoScript {
    public enum Mode: String, Sendable {
        case loading, failed
    }

    let mode: Mode

    public init(_ mode: Mode) {
        self.mode = mode
    }

    public func answer(_ request: HTTPRequest, goldens _: DemoGoldens) async -> HTTPResponse? {
        guard request.method == .get, request.path == "/v1/passkeys" else { return nil }
        if mode == .loading { try? await Task.sleep(for: .seconds(3600)) }
        return HTTPResponse(status: 503, body: Data())
    }
}
