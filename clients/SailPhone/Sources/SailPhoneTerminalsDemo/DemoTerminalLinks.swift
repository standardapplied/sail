import SailAPI
import SailPhoneTerminals
import SailSurface
import SailTerminal
import SailTouchTerminalDemo

/// A scripted shell on every terminal, in place of a runner's door: what a simulator with no server shows. A session is still asked its
/// ticket of the API (the recorded one, played by ``TerminalsScript``), so the client's route is the real one; the door is the part
/// that is played, by the surface demo's shell and its full-screen program (the `claude` session shows the program).
@MainActor
public final class DemoTerminalLinks: TerminalLinks {
    /// Whether every session's connection is lost and being made again (`-terminals-reconnecting`).
    private let lost: Bool

    public init(lost: Bool = false) {
        self.lost = lost
    }

    public func attach(thread: String, session: String, reach: Reach) async throws(SailError) -> any SessionLink {
        _ = try await reach.client.send(try .threadTerminalTicket(thread, session: session))
        return try shell(fullScreen: session.contains("claude"))
    }

    public func open(thread: String, reach: Reach) async throws(SailError) -> (session: String, link: any SessionLink) {
        let answer = try await reach.client.send(try .threadTerminalTicket(thread, open: true))
        return (answer.session, try shell(fullScreen: false))
    }

    public func signIn(to harness: String, thread: String?, reach: Reach) async throws(SailError) -> (session: String, link: any SessionLink) {
        let answer = try await reach.client.send(try .agentSignInTicket(harness, thread: thread))
        return (answer.session, try shell(fullScreen: false))
    }

    public func template(
        _ slug: String, me _: String, reach: Reach, pressed _: @escaping @MainActor @Sendable () -> Bool
    ) async throws(SailError) -> (session: String, link: any SessionLink) {
        let answer = try await reach.client.send(try .namedTemplateTerminalTicket(slug))
        return (answer.session, try shell(fullScreen: false))
    }

    public func computers(running _: Set<String>) -> Set<String> {
        []
    }

    private func shell(fullScreen: Bool) throws(SailError) -> any SessionLink {
        do {
            let link = try DemoLink(fullScreen: fullScreen)
            if lost { link.lose() }
            return link
        } catch {
            throw .unsendable("The demo's terminal could not be made: \(error)")
        }
    }
}

extension DemoLink: SessionLink {
    public var phase: SessionPhase {
        lost ? .reconnecting(attempt: 1) : .attached
    }

    public func start() {}
    public func setShown(_: Bool) {}
    public func reconnectNow() {}
    public func detach() {}

    public func endAtHost() async -> EndOutcome {
        .ended
    }
}
