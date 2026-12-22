import SailTerminalWire

/// What the host on one connection hears of whether the person sees its session, and what makes that connection prove itself,
/// by what that host reads. `Presence` (SAILPT10 type 17, I17) came in the host release that also began writing `ReplayBegin`'s
/// offset (I18; both `2beac9fad`, WIRE.md 4n). A host since writes that offset, its ring's byte count, with every replay. A host
/// from before writes none, which reads as ``Frame/noResume``, and it ends a connection that sends a frame type it does not know:
/// the client attaches again, and the screen is cleared and replayed whole. So until a connection's first replay says which kind
/// of host it reached, nothing goes on it that the host may not read.
struct HostPresence: Sendable {
    private enum Host {
        case unknown
        case readsPresence
        case beforePresence
    }

    /// Whether the person sees the session: what every attach says, and what a host that reads `Presence` is told.
    private(set) var shown = true
    private var host = Host.unknown
    /// What the host on the connection last heard: the attach's word, then each `Presence`.
    private var told = true

    /// A connection attached saying `shown`: what its host reads is not known yet.
    mutating func attached(saying shown: Bool) {
        host = .unknown
        told = shown
    }

    /// The connection was lost: what the next one's host reads is not known until its own replay says.
    mutating func lost() {
        host = .unknown
    }

    /// The person sees the session now, or no longer does: the `Presence` that goes now, if one does.
    mutating func set(_ shown: Bool) -> Frame? {
        self.shown = shown
        return owed()
    }

    /// The connection's replay began naming `offset`, which says what its host reads: what the host is owed of this client's
    /// presence goes now.
    mutating func replayBegan(offset: Int64) -> Frame? {
        if host == .unknown { host = offset == Frame.noResume ? .beforePresence : .readsPresence }
        return owed()
    }

    /// What asks the connection to prove itself, leaving data the host must acknowledge, while changing nothing there. A host that
    /// reads `Presence` hears again what it last heard, a strict no-op (WIRE.md 4n, M3); never a `Resize`, for which it raises
    /// `SIGWINCH` even at the pty's own size (I27). A host from before `Presence` is given the pty's size as this client knows it,
    /// as every client did before I17: the kernel raises no `SIGWINCH` for a size the pty already has, and such a host ignores a
    /// reader's `Resize`. Nothing while the host is not known yet, or no size is.
    func probe(ptySize: TerminalSize?) -> Frame? {
        switch host {
        case .readsPresence: .presence(shown: told)
        case .beforePresence: ptySize.map { .resize($0) }
        case .unknown: nil
        }
    }

    private mutating func owed() -> Frame? {
        guard host == .readsPresence, told != shown else { return nil }
        told = shown
        return .presence(shown: shown)
    }
}
