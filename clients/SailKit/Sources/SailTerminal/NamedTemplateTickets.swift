import SailAPI
import Synchronization

/// The tickets of the terminal into a named template (WIRE.md 4zzb), its editor's alone, asked by its slug as the person who opened
/// the terminal. The first, the one the terminal opened on, is handed to its first ask. Before every other the template is read:
/// the server tells nothing of the edit of a template no channel uses, so only a read says it is still this person's to type in.
/// A ticket starts a template that stopped, which only a person's press may, so one that stopped is asked a ticket only where
/// `pressed` says the person asked since the last one.
public final class NamedTemplateTickets: TicketSource {
    public let slug: String
    public let handle: String
    /// The person's id, which the template names its editor by.
    private let me: String
    private let pressed: @MainActor @Sendable () -> Bool
    private let current: @MainActor @Sendable () -> (handle: String, client: SailClient)?
    private let first: Mutex<TerminalTicket?>

    /// `pressed` is asked once for each ticket of a stopped template, and answers whether the person pressed for it (Start, Try
    /// again), forgetting the press as it does.
    public init(
        slug: String, handle: String, me: String, first: TerminalTicket, pressed: @escaping @MainActor @Sendable () -> Bool,
        current: @escaping @MainActor @Sendable () -> (handle: String, client: SailClient)?
    ) {
        self.slug = slug
        self.handle = handle
        self.me = me
        self.first = Mutex(first)
        self.pressed = pressed
        self.current = current
    }

    public func ticket(for request: TicketRequest) async throws(SailError) -> TerminalTicket {
        let session: String?
        switch request {
        case .files: throw .refused(TemplateTickets.noFiles)
        case let .attach(held): session = held
        case .open: session = nil
        }
        if let first = first.withLock({ held -> TerminalTicket? in
            defer { held = nil }
            return held
        }) { return first }
        guard let signedIn = await current() else { throw .signIn(.signedOut) }
        guard signedIn.handle == handle else { throw .signIn(.another(owner: handle, signedIn: signedIn.handle)) }
        let template = try await signedIn.client.send(.namedTemplate(slug))
        guard template.offers(me: me).terminal, let editing = template.template?.editing else { throw .refused(TemplateTickets.notEditing) }
        if editing.phase != .known(.open) {
            guard await pressed() else { throw .refused(TemplateTickets.stopped) }
        }
        return try await signedIn.client.send(try .namedTemplateTerminalTicket(slug, session: session, open: session == nil)).terminal
    }
}
