import SailAPI
import SailDesign
import SailPanels
import SailPhoneShell
import SailSession

/// One line of the drawer's channels section as the drawer draws it: what a ``ChannelsPanelModel/Line`` is, with whether the person
/// is there and, for a thread, whether its sub-threads show. Equatable, so a row whose line did not change is not drawn again.
struct DrawerRow: Identifiable, Equatable {
    enum Kind: Equatable {
        /// A channel's head: its name, whether its threads show, whether it holds something unread, and whether something in it
        /// needs the person while it is folded.
        case channel(name: String, open: Bool, unread: Bool, needsYou: Bool, paused: Bool, pending: Bool)
        /// A thread, or a sub-thread at `level` 2 or 3, with whether its own sub-threads show and whether one it holds needs the person.
        case thread(ThreadRowFacts, level: Int, channel: String, expanded: Bool, needsYouBelow: Bool)
        case note(ChannelsPanelModel.Note)
    }

    let id: String
    let kind: Kind
    let selected: Bool

    /// The rows of `lines`, the place `destination` selected. `needing` is the panel's ids of folded rows that hold something for
    /// the person; `expanded` says whether a thread's sub-threads show.
    static func rows(of lines: [ChannelsPanelModel.Line], needing: Set<String>, expanded: (String) -> Bool, at destination: PhoneDestination) -> [DrawerRow] {
        lines.map { line in
            switch line {
            case let .channel(id, row, open):
                DrawerRow(
                    id: id,
                    kind: .channel(
                        name: row.name, open: open, unread: row.unread, needsYou: !open && needing.contains(id), paused: row.agentsPaused,
                        pending: row.pending
                    ),
                    selected: destination == .channel(id)
                )
            case let .thread(facts, channel):
                thread(facts, level: 1, channel: channel, needing: needing, expanded: expanded, at: destination)
            case let .child(facts, channel, _, level):
                thread(facts, level: level, channel: channel, needing: needing, expanded: expanded, at: destination)
            case let .note(note):
                DrawerRow(id: note.id, kind: .note(note), selected: false)
            }
        }
    }

    private static func thread(
        _ facts: ThreadRowFacts, level: Int, channel: String, needing: Set<String>, expanded: (String) -> Bool, at destination: PhoneDestination
    ) -> DrawerRow {
        let selected = if case let .thread(id) = destination { id == facts.id } else { false }
        let shows = expanded(facts.id)
        return DrawerRow(
            id: facts.id,
            kind: .thread(facts, level: level, channel: channel, expanded: shows, needsYouBelow: !shows && needing.contains(facts.id)),
            selected: selected
        )
    }
}

/// How a thread's row leads: the state glyph the row's status asks for, as the drawer shows it.
enum ThreadMark: Equatable {
    /// Needs the person: the quiet ring, its row saying "Needs you" in words.
    case needsYou
    /// Another state of the design's own set (working, waiting, paused, done…).
    case glyph(StatusGlyph)
    /// None: a quiet ring, so titles stand on one line.
    case idle
    /// An agent's desk at rest, pinned above its channel's groups: the pin.
    case pinned

    init(_ facts: ThreadRowFacts) {
        switch facts.row.status?.glyph {
        case .needsYou?: self = .needsYou
        case let glyph?: self = .glyph(glyph)
        case nil: self = .idle
        }
    }

    /// What VoiceOver says before the title: the status's own word.
    static func said(_ facts: ThreadRowFacts) -> String {
        facts.row.status?.said ?? ""
    }
}

/// The two letters of an agent's tag on a sub-thread's row, from its mark's family; none for a shell or a family without letters.
enum AgentTag {
    static func letters(_ mark: ProgramMark?) -> String? {
        switch mark?.family {
        case .claudeCode?: "CL"
        case .codex?: "Cx"
        case .antigravity?: "AG"
        default: nil
        }
    }
}
