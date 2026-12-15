import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// A channel's board in the Channels section (``BoardView``), live from the app's ``SessionStore``: the board the store holds open
/// (``SessionStore/open(board:)``) as ``BoardFacts`` says it, the board of every channel's one source. A choice of a card's menu is
/// sent as the store sends it, the card dimmed while it is under way and its failure said under it. The column the pages read end in
/// asks for the next page as the person scrolls its end into sight or presses Show More, never by itself, while the last such read
/// has not failed; a failed read is said and asked again by Try Again. Clicking a card opens its thread (``onOpen``).
@MainActor
package final class BoardPane: NSView {
    /// How many times the board was drawn from the store: what a test holds a change's reach to.
    package private(set) var draws = 0

    var store: SessionStore?
    /// The channel whose board it shows; nil, none.
    var channel: String?
    /// A card clicked: its thread is opened.
    var onOpen: @MainActor (String) -> Void = { _ in }

    var look: Look {
        didSet { board.look = look }
    }

    package let board: BoardView

    init(look: Look, titleFont: TitleFont) {
        self.look = look
        board = BoardView(look: look, titleFont: titleFont)
        super.init(frame: .zero)
        addSubview(board)
        board.onOpen = { [weak self] id in self?.onOpen(id) }
        board.onOffer = { [weak self] id, offer in
            self?.store?.act(offer, on: id)
        }
        board.onAgain = { [weak self] id in self?.store?.retry(task: id) }
        board.onDiscard = { [weak self] id in self?.store?.discard(task: id) }
        board.onMore = { [weak self] in self?.more() }
        board.onTryAgain = { [weak self] in self?.tryAgain() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// The board shown again from the store.
    func show() {
        draws += 1
        board.show(shows, chosen: store?.openThread)
    }

    /// The next page asked, unless the last read of one failed: Try Again asks that.
    private func more() {
        guard let channel else { return }
        store?.moreCards(of: .channel(channel))
    }

    private func tryAgain() {
        guard let channel else { return }
        store?.retry(board: .channel(channel))
    }

    /// What the board shows of the store now.
    package var shows: BoardShows {
        BoardFacts.shows(of: store, channel.map(BoardScope.channel))
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        board.frame = bounds
    }
}

extension WriteOutcome {
    /// A write's outcome as a card, a thread or an inbox row says it: one that failed, refused or not known; nil, under way or none.
    init?(_ outcome: CommandOutcome) {
        switch outcome {
        case let .refused(words): self = .refused(words)
        case .unconfirmed: self = .unconfirmed
        case .underWay, .made: return nil
        }
    }
}

extension SessionStore {
    /// What `offer` asks of thread `id`'s task, sent as the store sends a write of a task.
    func act(_ offer: TaskOffer, on id: String) {
        switch offer {
        case .addToBoard: change(task: id, TaskChange())
        case .claim: claim(task: id)
        case .moveToReview: change(task: id, TaskChange(stage: .inReview))
        case .moveToDone: change(task: id, TaskChange(stage: .done))
        case .release: release(task: id)
        case .takeOver: takeOver(task: id)
        case .sendBack, .reopen: change(task: id, TaskChange(stage: .ready))
        case .drop: change(task: id, TaskChange(stage: .dropped))
        case .takeOff: takeOff(task: id)
        }
    }

    /// The word a write of thread `id`'s task under way is said with; nil while none is.
    func busy(task id: String) -> String? {
        guard let write = taskWrites[id], write.failed == nil else { return nil }
        let offer: TaskOffer = switch write.kind {
        case let .change(change):
            switch change.stage {
            case nil: .addToBoard
            case .inReview?: .moveToReview
            case .done?: .moveToDone
            case .dropped?: .drop
            case .ready?, .inProgress?: .sendBack
            }
        case .takeOff: .takeOff
        case let .claim(_, takeOver): takeOver ? .takeOver : .claim
        case .release: .release
        }
        return offer.busy
    }
}
