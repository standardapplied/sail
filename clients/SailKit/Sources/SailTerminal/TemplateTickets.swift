import Foundation
import SailAPI
import Synchronization

/// The tickets of the terminal into a channel's template, its editor's alone (WIRE.md section 4l, rule 27), asked by the channel as
/// the person who opened the terminal, never by a project or a workspace. The first, the one the terminal opened on, is handed to
/// its first ask; every other (a reconnect's to the session it holds, a new one's when it opens again) is asked of the server only
/// while the Environment says the edit is still this person's to type in: a save, a discard and a take-over each end every session
/// in the template, so a ticket asked after one would only be refused, and none is. A ticket starts a template that stopped (rule
/// 18), which only a person's press may, so with a ``TemplateWatch`` none is asked of one that stopped, nor before the Environment
/// held is the server's word as it stands. A template has no files door, so a files ticket is refused here.
public final class TemplateTickets: TicketSource {
    public let channel: String
    public let handle: String
    private let current: @MainActor @Sendable () -> (handle: String, client: SailClient)?
    /// Returns once a ticket may be asked over the client it is given; thrown, why none is.
    private let types: @MainActor @Sendable (SailClient) async throws(SailError) -> Void
    private let first: Mutex<TerminalTicket?>

    /// `first` is the ticket the terminal opened on; `editing` says whether the Environment held now offers this person the
    /// template's terminal.
    public convenience init(
        channel: String, handle: String, first: TerminalTicket, editing: @escaping @MainActor @Sendable () -> Bool,
        current: @escaping @MainActor @Sendable () -> (handle: String, client: SailClient)?
    ) {
        self.init(channel: channel, handle: handle, first: first, current: current) { _ throws(SailError) in
            guard editing() else { throw .refused(Self.notEditing) }
        }
    }

    /// `first` is the ticket the terminal opened on; every ticket after it waits on `watch`, which whoever holds the store tells
    /// the channel's Environment.
    public convenience init(
        channel: String, handle: String, first: TerminalTicket, watch: TemplateWatch,
        current: @escaping @MainActor @Sendable () -> (handle: String, client: SailClient)?
    ) {
        self.init(channel: channel, handle: handle, first: first, current: current) { client throws(SailError) in
            try await watch.types(in: channel, client: client)
        }
    }

    private init(
        channel: String, handle: String, first: TerminalTicket, current: @escaping @MainActor @Sendable () -> (handle: String, client: SailClient)?,
        types: @escaping @MainActor @Sendable (SailClient) async throws(SailError) -> Void
    ) {
        self.channel = channel
        self.handle = handle
        self.first = Mutex(first)
        self.types = types
        self.current = current
    }

    public func ticket(for request: TicketRequest) async throws(SailError) -> TerminalTicket {
        let session: String?
        switch request {
        case .files: throw .refused(Self.noFiles)
        case let .attach(held): session = held
        case .open: session = nil
        }
        if let first = first.withLock({ held -> TerminalTicket? in
            defer { held = nil }
            return held
        }) { return first }
        guard let signedIn = await current() else { throw .signIn(.signedOut) }
        guard signedIn.handle == handle else { throw .signIn(.another(owner: handle, signedIn: signedIn.handle)) }
        try await types(signedIn.client)
        return try await signedIn.client.send(try .templateTerminalTicket(channel: channel, session: session, open: session == nil)).terminal
    }

    /// Why a files ticket is not asked of a template.
    public static let noFiles = Refusal(code: .known(.conflict), message: "A template has no Files.")
    /// Why no ticket is asked once the Environment says the edit is not this person's to type in.
    public static let notEditing = Refusal(code: .known(.conflict), message: "This template’s edit is no longer open to you: its terminal has ended.")
    /// Why no ticket is asked of a template that stopped, but for a person's press: a ticket starts it.
    public static let stopped = Refusal(code: .known(.conflict), message: "This template stopped: Start runs it again.")
}

/// A channel's Environment as the store last told it, which the reconnects of its template's terminal wait on (``TemplateTickets``):
/// a ticket is asked only once the Environment is the server's word as it stands, and says the edit is this person's and its
/// template runs. A ticket starts a template that stopped, which only a person's press may (``press()``), and after a break or a
/// sleep the Environment held may still say an edit open that the server stopped or gave to another meanwhile. So while the
/// store's stream is not live with no gap, or holds the Environment at no cursor, an ask waits, asking nothing, for the telling
/// that makes it so: it waits on the stream, never on a clock. Once the Mac woke or reached its network again the stream's word
/// may be stale with nothing to say so (a stop told while it slept, not heard yet), so the Environment is read first
/// (`GET …/environment`, which starts nothing) and decides, with what was told meanwhile: such a reconnect asks two. Each terminal
/// keeps its own watch, told by whoever holds the store.
@MainActor
public final class TemplateWatch {
    private var held: ChannelEnvironment?
    private var me: String?
    /// The stopped edit the person pressed for, until a ticket is asked for it or the Environment tells another.
    private var started: ChannelEnvironment.Template.Editing?
    /// A press made while the Environment held was not the server's word as it stands (after a break or a wake): it is for the
    /// edit it was made on, by whom and since when, whatever phase the server's word then tells it in.
    private var pressedUnsure: Pressed?
    private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
    private var made = 0, tellings = 0
    /// Whether the store's stream is live now with no gap, and holds the Environment at a cursor.
    private let current: @MainActor () -> Bool
    /// How many times the Mac woke or reached its network again, and how many of those a read of the Environment begun after
    /// them has answered: a wake while a read is in flight is not answered by it.
    private var wakes = 0, readThrough = 0

    public init(current: @escaping @MainActor () -> Bool) {
        self.current = current
    }

    /// Whether an ask waits for the Environment to be current.
    public var waits: Bool {
        !waiting.isEmpty
    }

    /// The store tells the channel's Environment as it holds it now, and who is signed in (`me`, their id); nil, it holds none.
    /// Told on every change of the store, its connection's among them: an ask waiting goes on once what is told is current.
    public func tell(_ environment: ChannelEnvironment?, me: String?) {
        (held, self.me) = (environment, me)
        tellings += 1
        let now = Self.mine(environment, me)
        if let unsure = pressedUnsure, environment != nil, current() {
            pressedUnsure = nil
            started = now.flatMap { Pressed($0) == unsure ? $0 : nil }
        } else if now != started {
            started = nil
        }
        guard environment != nil, current() else { return }
        for (id, resume) in waiting {
            waiting[id] = nil
            resume.resume()
        }
    }

    /// The Mac woke or reaches its network again: the next ask reads the Environment before it trusts the store's word.
    public func reached() {
        wakes += 1
    }

    /// The person pressed for the terminal (Start, Try Again, Open Again) on the edit as it is told now: where it is theirs and
    /// stopped, one ticket may be asked for it, which starts it, while the Environment still tells that same stopped edit.
    public func press() {
        if current() {
            (started, pressedUnsure) = (Self.mine(held, me), nil)
        } else {
            (started, pressedUnsure) = (nil, Self.mine(held, me).map(Pressed.init))
        }
    }

    /// Returns once a ticket to `channel`'s template may be asked: the Environment is current and says the edit is this person's,
    /// and running or stopped and pressed for. Thrown, why none is asked (``TemplateTickets/notEditing``,
    /// ``TemplateTickets/stopped``), the read's failure (the asker tries again as its waits say) or that the wait was let go.
    func types(in channel: String, client: SailClient) async throws(SailError) {
        while true {
            guard !Task.isCancelled else { throw .unsendable("The template let go of its terminal.") }
            if wakes != readThrough {
                let seen = wakes, before = tellings
                let read = try await client.send(.environment(channel: channel))
                readThrough = max(readThrough, seen)
                if let refusal = refusal(read) { throw .refused(refusal) }
                if tellings != before, let held, let refusal = refusal(held) { throw .refused(refusal) }
                (started, pressedUnsure) = (nil, nil)
                return
            }
            if let held, current() {
                if let refusal = refusal(held) { throw .refused(refusal) }
                (started, pressedUnsure) = (nil, nil)
                return
            }
            await wait()
        }
    }

    /// Why no ticket is asked by what `environment` says, or nil where one may be.
    private func refusal(_ environment: ChannelEnvironment) -> Refusal? {
        guard let me, environment.templateOffers(me: me).terminal, let editing = environment.template?.editing else { return TemplateTickets.notEditing }
        let pressed = editing == started || pressedUnsure == Pressed(editing)
        return editing.phase == .known(.open) || pressed ? nil : TemplateTickets.stopped
    }

    /// The edit a press was made on: by whom and since when.
    private struct Pressed: Equatable {
        let by: String
        let since: Date

        init(_ editing: ChannelEnvironment.Template.Editing) {
            (by, since) = (editing.by, editing.since)
        }
    }

    /// The edit `environment` tells, where it is `me`'s.
    private static func mine(_ environment: ChannelEnvironment?, _ me: String?) -> ChannelEnvironment.Template.Editing? {
        guard let editing = environment?.template?.editing, editing.by == me else { return nil }
        return editing
    }

    /// Waits until the Environment is told while it is current, or the wait is let go.
    private func wait() async {
        made += 1
        let id = made
        await withTaskCancellationHandler {
            await withCheckedContinuation { resume in
                if Task.isCancelled { resume.resume() } else { waiting[id] = resume }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.letGo(id) }
        }
    }

    private func letGo(_ id: Int) {
        waiting.removeValue(forKey: id)?.resume()
    }
}
