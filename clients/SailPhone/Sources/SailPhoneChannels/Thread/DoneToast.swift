import SailSession

/// What a thread's toast says of the person's own mark of it done or open again, apart from any view: nothing until a mark the person
/// asked for here is sent and answered. A mark the store did not send (another on its way, signed out) asks nothing; one another
/// device made, or the stream told, was never asked here and says nothing; one answered the other way (another device reopened it
/// meanwhile) says nothing; one refused is said where marks are said, not in a toast. Undo after Mark done says nothing once it took,
/// and, the one error a toast says, that it failed, in the server's words.
struct DoneToast: Equatable {
    /// What the toast says.
    enum Say: Equatable {
        /// "Marked done", with Undo.
        case marked
        /// "Reopened".
        case reopened
        /// Undo after Mark done was refused, in these words.
        case undoFailed(String)
    }

    private enum Asked: Equatable {
        case mark(done: Bool)
        case undo
    }

    private var asked: Asked?

    /// The person marked the thread done or open again; `sent` whether the store sent it (it made a write of it, now on its way).
    mutating func marked(done: Bool, sent: Bool) {
        asked = sent ? .mark(done: done) : nil
    }

    /// The person pressed the toast's Undo after Mark done; `sent` as for ``marked(done:sent:)``.
    mutating func undid(sent: Bool) {
        asked = sent ? .undo : nil
    }

    /// What to say now that the thread stands `done`, its mark at `outcome` (nil once answered, or none asked); nil while there is
    /// nothing to say. Says each answer once.
    mutating func settle(done: Bool, outcome: CommandOutcome?) -> Say? {
        guard let asking = asked else { return nil }
        switch outcome {
        case .underWay?, .made?: return nil
        case let .refused(words)?, let .unconfirmed(words)?:
            asked = nil
            return asking == .undo ? .undoFailed(words) : nil
        case nil:
            asked = nil
            switch asking {
            case let .mark(wanted) where wanted == done: return wanted ? .marked : .reopened
            case .mark, .undo: return nil
            }
        }
    }
}
