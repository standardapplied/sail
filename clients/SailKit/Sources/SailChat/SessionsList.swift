import SailAPI
import SailWorkbench

/// Every live session of a person across their workspaces, as one list says them: the chats that
/// need the person first, then those working, those whose turn failed, the rest, and the
/// terminals; in a group by project, then workspace, then the listing's own order.
public struct SessionsList: Equatable, Sendable {
    public static let error = "Error", chats = "Chats", terminals = "Terminals"
    public static let unlisted = "Couldn’t list your sessions. Pull down to try again."
    public static let partly = "Some workspaces didn’t answer. Pull down to try again."

    public struct Group: Equatable, Sendable {
        public let head: String
        public let lines: [SessionLine]
    }

    public private(set) var groups: [Group] = []
    /// How many chats wait for the person: the tab's badge.
    public private(set) var needsYou = 0
    /// What it says under its groups: nothing listed, or not every workspace answered.
    public private(set) var words: String?

    /// Nothing asked yet: no group and nothing said.
    public init() {}

    /// The live sessions of `handle` in what each workspace `found` listed; `whole` unless a
    /// listing failed.
    public init(_ found: [Place: RunnerSessions], for handle: String, whole: Bool) {
        let places = found.keys.sorted { ($0.names.project, $0.names.name) < ($1.names.project, $1.names.name) }
        let lines = places.flatMap { SessionLine.lines(found[$0] ?? RunnerSessions(sessions: []), in: $0, for: handle) }
        let heads = [ChatWords.needsYou, ChatWords.working, Self.error, Self.chats, Self.terminals]
        groups = heads.map { head in Group(head: head, lines: lines.filter { Self.head(of: $0) == head }) }.filter { !$0.lines.isEmpty }
        needsYou = groups.first { $0.head == ChatWords.needsYou }?.lines.count ?? 0
        words = whole ? (lines.isEmpty ? SessionLine.none : nil) : (lines.isEmpty ? Self.unlisted : Self.partly)
    }

    private static func head(of line: SessionLine) -> String {
        guard let chat = line.chat else { return terminals }
        return switch chat.state {
        case .known(.needsYou): ChatWords.needsYou
        case .known(.working): ChatWords.working
        case .known(.error): error
        default: chats
        }
    }

    /// The lines of the live sessions in `place`: what a chat's title switches among.
    public func lines(in place: Place) -> [SessionLine] {
        groups.flatMap(\.lines).filter { $0.place == place }
    }
}

/// Asks the control plane for every live session of the person signed in, through the kit's own
/// sweep, and keeps what the newest asking found; a view shows ``list`` and is told when it changes.
/// What it showed stays until the newest asking ends, so a list never empties while it is asked.
@MainActor
public final class SessionsDesk {
    public private(set) var list = SessionsList()
    /// The signed-in person's client and handle; none, it asks nothing.
    public var client: SailClient?
    public var handle: String?
    public var onChange: @MainActor () -> Void = {}
    /// The asking under way, or the last one: what a caller awaits.
    public private(set) var asked: Task<Void, Never>?

    private var asking = 0
    private var found: [Place: RunnerSessions] = [:]

    public init() {}

    /// Asks every running workspace of the person for its sessions; an asking before it is
    /// cancelled and what it finds after is dropped.
    @discardableResult
    public func ask() -> Task<Void, Never> {
        asked?.cancel()
        asking += 1
        found = [:]
        guard let client, let handle else {
            let none = Task {}
            asked = none
            return none
        }
        let number = asking
        let task = Task { [weak self] in
            let whole = await SessionsSweep.run(for: handle, through: client) { [weak self] place, listing in
                await self?.take(listing, in: place, asking: number)
            }
            self?.ended(number, for: handle, whole: whole)
        }
        asked = task
        return task
    }

    /// No one is signed in: nothing is listed and nothing asked comes back.
    public func reset() {
        asked?.cancel()
        asking += 1
        client = nil
        handle = nil
        list = SessionsList()
        onChange()
    }

    private func take(_ listing: RunnerSessions, in place: Place, asking number: Int) {
        guard number == asking else { return }
        found[place] = listing
    }

    private func ended(_ number: Int, for handle: String, whole: Bool) {
        guard number == asking else { return }
        list = SessionsList(found, for: handle, whole: whole)
        onChange()
    }
}
