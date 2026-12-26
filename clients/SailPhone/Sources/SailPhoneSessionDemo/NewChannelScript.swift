import Foundation
import SailAPI

/// The demo server answering New channel as a frame of it needs: never, for a frame of a create on its way (`-newchannel-hangs`); or
/// refusing it as recorded (WIRE.md 4zt Y5), for a frame of each refusal: a name another channel holds (`-newchannel-refuses`,
/// `refusal-channel-create-taken`), or one the server's rule refuses (`-newchannel-invalid`, `refusal-channel-create-invalid`).
public struct NewChannelScript: DemoScript {
    public enum Mode: Sendable {
        case hangs, refuses, invalid
    }

    let mode: Mode

    public init(_ mode: Mode) {
        self.mode = mode
    }

    public func answer(_ request: HTTPRequest, goldens: DemoGoldens) async -> HTTPResponse? {
        guard request.method == .post, request.path == "/v1/channels" else { return nil }
        switch mode {
        case .hangs:
            try? await Task.sleep(for: .seconds(3600))
            return HTTPResponse(status: 503, body: Data())
        case .refuses:
            return try? goldens.exchange("refusal-channel-create-taken", in: "wire").response
        case .invalid:
            return try? goldens.exchange("refusal-channel-create-invalid", in: "wire").response
        }
    }
}

/// The demo server never answering the first read of a channel's threads, or of a thread, for a frame of the page's skeleton while
/// it is read (`-reads-hang channel|thread`).
public struct HangingReads: DemoScript {
    public enum Mode: String, Sendable {
        case channel, thread
    }

    let mode: Mode

    public init(_ mode: Mode) {
        self.mode = mode
    }

    public func answer(_ request: HTTPRequest, goldens _: DemoGoldens) async -> HTTPResponse? {
        guard request.method == .get, Self.reads(request.path, mode) else { return nil }
        try? await Task.sleep(for: .seconds(3600))
        return HTTPResponse(status: 503, body: Data())
    }

    /// Whether `path` reads what `mode` holds back: a channel's threads, or a thread.
    static func reads(_ path: String, _ mode: Mode) -> Bool {
        let parts = path.split(separator: "?").first?.split(separator: "/").map(String.init) ?? []
        switch mode {
        case .channel: return parts.count == 4 && parts[1] == "channels" && parts[3] == "threads"
        case .thread: return parts.count == 3 && parts[1] == "threads"
        }
    }
}
