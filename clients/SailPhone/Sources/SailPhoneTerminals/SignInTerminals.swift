import SailAPI
import SailChat
import SailPanels
import SailTouchChat

/// The person's sign-ins to harnesses, asked from a row (People and agents, a note that their sign-in ended): each is a terminal the
/// server opens running the harness's own sign-in (WIRE.md 4u), held here as every terminal the person opened is, and shown where their
/// terminals are. A sign-in is in no list of terminals (the server keeps it out of every one), so it is called by its harness, and a
/// sign-in that ended or was let go is not reached again: it is asked again from its row. Once it signs the person in, the server says
/// so on the stream (`agent_auth.changed`), and the row that offered it follows.
extension TerminalsHub: AgentSignIns {
    /// The place a sign-in asked of no thread is kept under, its session's name making it one of its own.
    static let signInPlace = "sign-in"

    public func standing(of harness: String) -> SignInStanding? {
        signIns[harness]
    }

    public func signIn(to harness: String, named: String, thread: String?, opened: @escaping @MainActor () -> Void) {
        guard signIns[harness] != .asking, let signed = reach() else { return }
        signIns[harness] = .asking
        Task { [weak self, links] in
            let made: Result<(session: String, link: any SessionLink), SailError>
            do throws(SailError) {
                made = .success(try await links.signIn(to: harness, thread: thread, reach: signed))
            } catch {
                made = .failure(error)
            }
            self?.signedIn(made, harness: harness, named: named, thread: thread, opened: opened)
        }
    }

    /// A sign-in asked: its terminal held, started and shown, the row that asked it told; or why it did not open, said by harness.
    private func signedIn(
        _ made: Result<(session: String, link: any SessionLink), SailError>, harness: String, named: String, thread: String?, opened: @MainActor () -> Void
    ) {
        // Signed out meanwhile: the feed that asked is gone, and with it everything held.
        guard signIns[harness] == .asking else {
            if case let .success(made) = made { made.link.detach() }
            return
        }
        switch made {
        case let .success(made):
            signIns[harness] = nil
            let place = thread ?? Self.signInPlace
            let id = CloudTerminalsModel.id(thread: place, session: made.session)
            signInTitles[id] = SignInWords.terminal(named)
            kept.use(id, KeptTerminal(id: id, thread: place, session: made.session, link: observe(made.link, id: id)))
            entries[id] = .held
            made.link.start()
            opened()
            showsTerminal(id)
        case let .failure(error):
            signIns[harness] = Self.standing(error)
        }
    }

    /// Why a sign-in did not open: the server's refusal in its words, else that no answer came, which asking again may mend.
    static func standing(_ error: SailError) -> SignInStanding {
        if case .refused = error { return .refused(ChatWords.refusal(error) ?? error.description) }
        return .unanswered(error.description)
    }
}
