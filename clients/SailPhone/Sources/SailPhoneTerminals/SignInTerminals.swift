import SailAPI
import SailChat
import SailPanels
import SailTerminal
import SailTouchChat
import UIKit

/// Where a sign-in was asked: the harness, and the thread whose note asked it, none for People and agents.
public struct SignInPlace: Hashable, Sendable {
    public let harness: String
    public let thread: String?
}

/// A sign-in's terminal held: its row id, the harness it signs in to and what that is called, and the thread it was asked in.
public struct SignInTerminal: Equatable, Sendable {
    public let id: String
    public let harness: String
    public let named: String
    public let thread: String?
}

/// The time the system grants an app to finish what it does once it leaves the front: asked as it leaves, given back when it comes
/// back or the time runs out. The app's is `UIApplication`'s; a test plays its own.
@MainActor
public protocol BackgroundHolds: AnyObject {
    /// The hold begun, nil where the system grants none; `expiring` is told when its time runs out, and must give it back.
    func begin(expiring: @escaping @MainActor () -> Void) -> Int?
    func end(_ hold: Int)
}

/// The system's background time (`beginBackgroundTask`), about thirty seconds on a recent iPhone, at the system's discretion.
@MainActor
public final class ApplicationHolds: BackgroundHolds {
    public init() {}

    public func begin(expiring: @escaping @MainActor () -> Void) -> Int? {
        let task = UIApplication.shared.beginBackgroundTask(withName: "Sign-in") { MainActor.assumeIsolated { expiring() } }
        return task == .invalid ? nil : task.rawValue
    }

    public func end(_ hold: Int) {
        UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: hold))
    }
}

/// The person's sign-ins to harnesses, asked from a row (People and agents, a note that their sign-in ended): each is a terminal the
/// server opens running the harness's own sign-in (WIRE.md 4u), held here as every terminal the person opened is, and shown where their
/// terminals are when the place that asked still shows. One per harness: while it is open every place returns to it, and it is kept
/// through the app leaving the front (signing in takes the person to a browser), held alive for the time the system grants. A sign-in
/// is in no list of terminals, so it is called by its harness, and its connection, once lost, is not reached again: the server offers
/// no ticket to a sign-in already open (BACKEND-GAPS P3), so its page says so and offers a sign-in afresh. Once the server says the
/// person is signed in (`agent_auth.changed`, the agents' list read again), what was refused of that harness is let go. Rows reach it
/// through ``SignInDoors``, for a harness whose sign-in the server does not drive.
extension TerminalsHub {
    /// The place a sign-in asked of no thread is kept under, its session's name making it one of its own.
    static let signInPlace = "sign-in"

    public func standing(of harness: String, in thread: String?) -> SignInStanding? {
        signIns[harness] == nil ? signInAsks[SignInPlace(harness: harness, thread: thread)] : .open
    }

    /// The sign-in open as row `id`, nil for any other terminal.
    public func signIn(of id: String) -> SignInTerminal? {
        signIns.values.first { $0.id == id }
    }

    public func signIn(to harness: String, named: String, thread: String?, still: @escaping @MainActor () -> Bool, opened: @escaping @MainActor () -> Void) {
        if let open = signIns[harness] {
            opened()
            showsTerminal(open.id)
            return
        }
        let place = SignInPlace(harness: harness, thread: thread)
        guard !signInAsks.contains(where: { $0.key.harness == harness && $0.value == .asking }), let signed = reach() else { return }
        signInAsks[place] = .asking
        let generation = signInGeneration
        Task { [weak self, links] in
            let made: Result<(session: String, link: any SessionLink), SailError>
            do throws(SailError) {
                made = .success(try await links.signIn(to: harness, thread: thread, reach: signed))
            } catch {
                made = .failure(error)
            }
            self?.answered(made, place: place, named: named, generation: generation, still: still, opened: opened)
        }
    }

    /// A sign-in asked: its terminal held and started, and shown where the place that asked still shows; or why it did not open,
    /// said where it was asked. An answer for a person signed out since is let go unseen.
    private func answered(
        _ made: Result<(session: String, link: any SessionLink), SailError>, place: SignInPlace, named: String, generation: Int,
        still: @MainActor () -> Bool, opened: @MainActor () -> Void
    ) {
        guard generation == signInGeneration, signInAsks[place] == .asking else {
            if case let .success(made) = made { made.link.detach() }
            return
        }
        switch made {
        case let .success(made):
            signInAsks[place] = nil
            let id = CloudTerminalsModel.id(thread: place.thread ?? Self.signInPlace, session: made.session)
            let open = SignInTerminal(id: id, harness: place.harness, named: named, thread: place.thread)
            (signIns[place.harness], signInRows[id]) = (open, open)
            kept.use(id, KeptTerminal(id: id, thread: place.thread ?? Self.signInPlace, session: made.session, link: observe(made.link, id: id)))
            entries[id] = .held
            made.link.start()
            list.heldChanged()
            guard still() else { return }
            opened()
            showsTerminal(id)
        case let .failure(error):
            signInAsks[place] = Self.standing(error)
        }
    }

    /// The page of lost sign-in `id` asks afresh: the lost one let go, a new one asked of the same place, shown in its place.
    public func signInAgain(_ id: String, still: @escaping @MainActor () -> Bool) {
        guard let lost = lostSignIns.removeValue(forKey: id) else { return }
        signInRows[id] = nil
        kept.forget(id)?.link.detach()
        (phases[id], entries[id]) = (nil, nil)
        signIn(to: lost.harness, named: lost.named, thread: lost.thread, still: still, opened: {})
    }

    /// What sign-in session `id` said of its connection: one lost (it gave up, or a reconnect found no ticket to it) is said lost on
    /// its page; one that ended at its host (signed in, or the person left the program) is no longer open, and once no page shows
    /// it, it leaves the hub.
    func heardSignIn(_ phase: SessionPhase, id: String) {
        guard let open = signIn(of: id) else { return }
        switch phase {
        case .parked, .ended(.ticketRefused(SignInTickets.lost)):
            signIns[open.harness] = nil
            lostSignIns[id] = open
        case .ended:
            signIns[open.harness] = nil
            leftSignIn(id)
        default: break
        }
    }

    /// A page no longer shows sign-in `id`: one no longer open (ended, or lost) leaves the hub.
    func leftSignIn(_ id: String) {
        guard signInRows[id] != nil, signIn(of: id) == nil, viewers[id]?.isEmpty ?? true else { return }
        (lostSignIns[id], signInRows[id]) = (nil, nil)
        kept.forget(id)?.link.detach()
        (phases[id], entries[id]) = (nil, nil)
        list.heldChanged()
    }

    /// The person ends sign-in `id` from its page: its session ended at the host through its own connection where that still holds
    /// (the session is the person's own; WIRE.md 4u hides it from every list, so no other way reaches it), else only let go here;
    /// gone from the hub either way, its page going back.
    func endSignIn(_ id: String) async -> CloseResult {
        closing.insert(id)
        defer { closing.remove(id) }
        if let open = signIn(of: id) { signIns[open.harness] = nil }
        (lostSignIns[id], signInRows[id]) = (nil, nil)
        if let held = kept.forget(id) {
            if held.link.phase == .attached { _ = await held.link.endAtHost() }
            held.link.detach()
        }
        (phases[id], entries[id]) = (nil, nil)
        if selected == id { selected = nil }
        over.insert(id)
        list.heldChanged()
        return .closed
    }

    /// The agents' list read again: a harness it says the person is signed in to has nothing refused left to say.
    func signedIn(_ agents: CompanyAgents) {
        for agent in agents.agents where agent.signedIn == true {
            for place in signInAsks.keys where place.harness == agent.harness && signInAsks[place] != .asking { signInAsks[place] = nil }
        }
    }

    /// The app is leaving the front with a sign-in open: the system's time is asked for, given back when it runs out.
    func holdWhileAway() {
        guard held == nil, !signIns.isEmpty else { return }
        held = holds.begin { [weak self] in self?.letGoOfHold() }
    }

    func letGoOfHold() {
        guard let hold = held else { return }
        held = nil
        holds.end(hold)
    }

    /// Why a sign-in did not open: the server's refusal in its words, else that no answer came, which asking again may mend.
    static func standing(_ error: SailError) -> SignInStanding {
        if case .refused = error { return .refused(ChatWords.refusal(error) ?? error.description) }
        return .unanswered(error.description)
    }
}
