import Foundation
import SailAPI
import SailKitTestSupport

/// The drive's chat server: a ``ChatDesk`` holding every chat the run opens, answering the chat
/// routes of the goldens' control plane and its reads; a chat step logs items into it.
final class DriveChats: Transport, Sendable {
    let desk: ChatDesk

    init() {
        desk = (try? ChatDesk()) ?? DriveChats.unreadable()
    }

    private static func unreadable() -> ChatDesk {
        fatalError("the drive's ChatDesk cannot read its goldens")
    }

    /// Whether `request` is a chat's: opening one in a workspace, or a call or read of one.
    func serves(_ request: HTTPRequest) -> Bool {
        let path = request.path.split(separator: "?").first.map(String.init) ?? ""
        return path.hasPrefix("/v1/sessions/") || (request.method == .post && path.hasSuffix("/chats"))
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        try await desk.send(request)
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await desk.open(request)
    }
}
