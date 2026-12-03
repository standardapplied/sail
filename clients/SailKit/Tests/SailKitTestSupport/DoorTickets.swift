import Foundation
import SailAPI
import SailTerminal

/// The API's ticket route, played for a ``FakeRunnerDoor``: what a drive's control plane answers
/// so the app's own terminal session reaches the door.
extension FakeRunnerDoor {
    /// What the ticket request `request` asks for, read from its body as the API reads it.
    public static func asked(_ request: HTTPRequest) -> TicketRequest {
        let asked = (request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let project = asked["project"] as? String ?? "", workspace = asked["workspace"] as? String ?? ""
        switch asked["action"] as? String {
        case "attach": return .attach(session: asked["session"] as? String ?? "")
        case "files": return .files(project: project, workspace: workspace)
        default: return .open(project: project, workspace: workspace)
        }
    }

    /// The API's answer to the ticket request `request`: `recorded`, its ticket one this door
    /// issued for what was asked and its address this door's. A session the door does not hold is
    /// refused as the API refuses one it cannot find.
    public func ticket(answering request: HTTPRequest, as recorded: HTTPResponse) -> HTTPResponse {
        guard var body = (try? JSONSerialization.jsonObject(with: recorded.body)) as? [String: Any] else { return recorded }
        let asked = Self.asked(request)
        if case let .attach(session) = asked, !sessions.contains(session), let gone = try? Exchange("refusal-not-found-session") {
            return HTTPResponse(status: gone.status, headers: gone.headers, body: gone.body)
        }
        let ticket = issue(for: asked)
        body["ticket"] = ticket.ticket
        body["address"] = ticket.address
        return HTTPResponse(status: recorded.status, headers: recorded.headers, body: (try? JSONSerialization.data(withJSONObject: body)) ?? recorded.body)
    }
}

/// A door's own tickets, for a session a test or a drive opens at it directly.
public struct DoorTickets: TicketSource {
    private let door: FakeRunnerDoor

    public init(_ door: FakeRunnerDoor) {
        self.door = door
    }

    public func ticket(for request: TicketRequest) async throws(SailError) -> TerminalTicket {
        door.issue(for: request)
    }
}
