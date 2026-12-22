import Foundation
import SailAPI
import SailKitTestSupport
import SailSurface
import SailTerminal
import SailTouchTerminal
import Testing
@testable import SailPhoneTerminals

/// The device's own way to a session, over a runner's door played by a test: the thread's ticket asked of the API as the person
/// signed in, a real terminal session through the door, what its phases are, and its end at the host.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct LiveLinksTests {
    static let thread = "00000000-0000-7000-8000-000000000046"

    /// The API over the door: the ticket route answers with the recorded answer made out for what the door holds.
    actor Desk: Transport {
        let door: FakeRunnerDoor
        private(set) var asked: [String] = []

        init(door: FakeRunnerDoor) {
            self.door = door
        }

        func send(_ request: HTTPRequest) throws(SailError) -> HTTPResponse {
            asked.append(request.route)
            if request.method == .get, request.path.hasSuffix("/computer"), let running = try? Exchange("thread-computer", in: "wire") {
                return HTTPResponse(status: running.status, headers: running.headers, body: running.body)
            }
            guard request.method == .post, request.path.hasSuffix(":ticket") || request.path.hasSuffix("%3Aticket") else {
                throw .unreachable("no answer for \(request.route)")
            }
            let wire = (request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
            let open = wire["open"] as? Bool == true
            guard let recorded = try? Exchange(open ? "thread-terminal-ticket-open" : "thread-terminal-ticket", in: "wire"),
                  var body = (try? JSONSerialization.jsonObject(with: recorded.body)) as? [String: Any]
            else { throw .unreachable("no golden") }
            let place = body["place"] as? [String: Any] ?? [:]
            let session = wire["session"] as? String ?? body["session"] as? String ?? ""
            if !open, !door.sessions.contains(session) {
                let gone = try? Exchange("refusal-not-found-session")
                return HTTPResponse(status: gone?.status ?? 404, headers: gone?.headers ?? [:], body: gone?.body ?? Data())
            }
            let ticket = door.issue(for: open ? .open(project: place["project"] as? String ?? "", workspace: place["workspace"] as? String ?? "") : .attach(session: session))
            body["ticket"] = ticket.ticket
            body["address"] = ticket.address
            if !open { body["session"] = session }
            return HTTPResponse(status: recorded.status, headers: recorded.headers, body: (try? JSONSerialization.data(withJSONObject: body)) ?? recorded.body)
        }

        func open(_ request: HTTPRequest) throws(SailError) -> HTTPStream {
            throw .unreachable("no stream \(request.route)")
        }
    }

    @Test func aSessionIsAttachedThroughTheDoorAndEndedAtTheHost() async throws {
        let door = try FakeRunnerDoor()
        door.hold("app-shell")
        let client = SailClient(transport: Desk(door: door), token: "t")
        let reach = Reach(handle: "sam", client: client)
        let links = LiveTerminalLinks(current: { reach })
        let link = try await links.attach(thread: Self.thread, session: "app-shell", reach: reach)
        link.start()
        #expect(await Wait.until { link.phase == .attached })
        #expect(TerminalLife(link.phase) == .live)
        #expect(await link.endAtHost() == .ended)
        #expect(await Wait.until { !door.sessions.contains("app-shell") })
    }

    @Test func aNewSessionIsOpenedThroughTheDoorUnderTheNameTheServerGave() async throws {
        let door = try FakeRunnerDoor()
        let client = SailClient(transport: Desk(door: door), token: "t")
        let reach = Reach(handle: "sam", client: client)
        let links = LiveTerminalLinks(current: { reach })
        let (name, link) = try await links.open(thread: Self.thread, reach: reach)
        #expect(name == "app-0a1b2c3d")
        link.start()
        #expect(await Wait.until { link.phase == .attached })
        #expect(await Wait.until { door.sessions.contains(name) })
        link.detach()
    }

    @Test func aTicketTheServerRefusedIsTheCallersToSay() async throws {
        let door = try FakeRunnerDoor()
        let client = SailClient(transport: Desk(door: door), token: "t")
        let reach = Reach(handle: "sam", client: client)
        let links = LiveTerminalLinks(current: { reach })
        // The door holds no such session, so the API refuses its ticket as it refuses one it cannot find.
        do {
            _ = try await links.attach(thread: Self.thread, session: "app-gone", reach: reach)
            Issue.record("expected a refusal")
        } catch {
            #expect(TerminalsHub.words(error) == "This session ended.")
        }
    }

    @Test func aComputerToldStoppedThenRunningWakesItsThreadOnce() async throws {
        let door = try FakeRunnerDoor()
        door.hold("app-shell")
        let reach = Reach(handle: "sam", client: SailClient(transport: Desk(door: door), token: "t"))
        let links = LiveTerminalLinks(current: { reach })
        _ = try await links.attach(thread: Self.thread, session: "app-shell", reach: reach)
        #expect(links.computers(running: [Self.thread]) == [Self.thread], "told running with no ask waiting for it")
        #expect(links.computers(running: [Self.thread]).isEmpty, "told again, nothing new")
        #expect(links.computers(running: []).isEmpty)
        #expect(links.computers(running: [Self.thread]) == [Self.thread])
    }
}
