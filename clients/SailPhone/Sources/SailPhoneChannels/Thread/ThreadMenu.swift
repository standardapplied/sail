import SailAPI
import SailDesign
import SailPanels
import SailSession
import SailTouchLook

/// A thread's menu card, opened by More in its bar (owner, 27 Dec, as the channel's title opens its own), a pure function of what the
/// screen holds: the thread's title, and under it its channel and who started it; Rename where the thread offers it, and Mark done
/// (Reopen once done); one group headed "This thread's": its Sandbox (its state's word where it has one; the row stands without
/// one too, so a thread with no sandbox, or one deleted, reaches its page and Start sandbox), its Artifacts
/// (counted once every page of them is read) and its People and agents (counted); then, where the board offers it, putting it on the
/// board or taking it off.
struct ThreadMenuFacts: Equatable {
    /// The ids the card's actions and rows go by.
    enum ID {
        static let rename = "rename", done = "done", sandbox = "sandbox", artifacts = "artifacts", people = "people"
    }

    /// The head of the thread's own group.
    static let mine = "This thread's"

    let title: String
    let detail: String?
    let actions: [TouchMenuAction]
    let groups: [[TouchMenuItem]]
    let heads: [String?]

    /// The card of the thread titled `title` in `place` (its channel as "# name", a sub-thread's parent), started by `starter` (nil:
    /// the person); `renames` where its rename is offered, `done` as it stands; its `sandbox`, how many `artifacts` (nil where not all
    /// read), how many `people`; and the board's `offers` of it.
    init(
        title: String, place: String?, starter: String?, renames: Bool, done: Bool, sandbox: ChannelThread.Computer?, artifacts: Int?, people: Int?,
        offers: [TaskOffer]
    ) {
        self.title = title
        let started = "started by " + (starter ?? "you")
        detail = place.map { $0 + " · " + started } ?? started
        var actions: [TouchMenuAction] = []
        if renames { actions.append(TouchMenuAction(id: ID.rename, symbol: .pencil, title: RenameWords.rename)) }
        actions.append(TouchMenuAction(id: ID.done, symbol: done ? .undo : .done, title: done ? PanelWords.reopen : PanelWords.markDone))
        self.actions = actions
        var mine = [TouchMenuItem(id: ID.sandbox, symbol: .computer, title: SandboxPageWords.title, value: sandbox.flatMap(Self.word), goes: true)]
        let counted = artifacts.flatMap { $0 > 0 ? String($0) : nil }
        // The artifacts' glyph is the document outline the app's other lists of them use: the photo's mountain draws filled.
        mine.append(TouchMenuItem(id: ID.artifacts, symbol: .document, title: ArtifactWords.title, value: counted, goes: true))
        let members = people.flatMap { $0 > 0 ? String($0) : nil }
        mine.append(TouchMenuItem(id: ID.people, symbol: .people, title: ThreadWords.members, value: members, goes: true))
        let board = offers.map { (offer: TaskOffer) -> TouchMenuItem in
            TouchMenuItem(id: Self.id(of: offer), symbol: .board, title: TaskWords.title(offer))
        }
        groups = board.isEmpty ? [mine] : [mine, board]
        heads = [Self.mine]
    }

    /// The id a board's offer goes by on the card.
    static func id(of offer: TaskOffer) -> String {
        "board." + TaskWords.title(offer)
    }

    /// The sandbox's state in a word, as its page says it; nil where the thread has none.
    static func word(_ sandbox: ChannelThread.Computer) -> String? {
        if sandbox.kind == .known(.none) { return nil }
        switch sandbox.state {
        case .known(.running): return SandboxPageWords.running
        case .known(.starting): return SandboxPageWords.starting
        case .known(.stopped): return SandboxPageWords.stopped
        case .known(.failed): return ThreadWords.couldNotStart
        case .known(.none), .unknown: return nil
        }
    }
}

/// What a thread says of its being done: under its title, and in the toast its mark brings.
enum ThreadDoneWords {
    static let done = "Done", marked = "Marked done", reopened = "Reopened", undo = "Undo"

    /// Undo after Mark done, refused, in the server's words.
    static func notReopened(_ words: String) -> String {
        "Couldn’t reopen. " + words
    }
}
