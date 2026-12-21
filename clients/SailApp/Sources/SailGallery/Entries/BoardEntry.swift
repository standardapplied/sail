import AppKit
import SailAPI
import SailControls
import SailLook
import SailPanels

/// A channel's board: whole, with Needs you and every column, cards under way, refused and not known; while first read, empty,
/// failed, narrow enough to scroll sideways, and right to left; and what a card's menu offers each person in each stage.
@MainActor
extension GalleryEntry {
    static let board = GalleryEntry(name: "board", title: "Board", columns: 1, specimens: boards)
    static let boardMenus = GalleryEntry(name: "board-menus", title: "Board card menus", columns: 4, specimens: boardMenuSpecimens)

    /// The board's widths: the card beside a sidebar on a wide window, and a window's least, where it scrolls sideways.
    static let boardWide = 1180.0, boardNarrow = 620.0, boardTall = 460.0

    static func boards(look: Look, mono: LabelFont) -> [Specimen] {
        let titleFont = try? TitleFont(directory: Gallery.fonts)
        func board(_ label: String, _ shows: BoardShows, width: Double = boardWide, rightToLeft: Bool = false) -> Specimen? {
            guard let titleFont else { return nil }
            let view = BoardView(look: look, titleFont: titleFont)
            view.show(shows, chosen: "fix")
            return Specimen(label: label, view: view, size: NSSize(width: width, height: boardTall), rightToLeft: rightToLeft) { _ in
                view.layoutSubtreeIfNeeded()
                for skeleton in view.columns.flatMap(\.skeletons) {
                    skeleton.alphaValue = 1
                }
            }
        }
        let error = SailError.unreachable("the server")
        return [
            board("whole: Needs you, then a column a stage; the open thread's card chosen; Done not all read, Show more", .columns(fullBoard, failed: nil)),
            board("first read", .reading(TaskStage.board.map(Status.init))),
            board("a first page that ends in Ready: Show more, Not loaded yet", .columns(firstPage, failed: nil)),
            board("empty", .empty),
            board("its read failed", .failed(error)),
            board("a later read failed", .columns(fullBoard, failed: error)),
            board("narrow: the columns keep their least and scroll sideways", .columns(fullBoard, failed: nil), width: boardNarrow),
            board("right to left", .columns(fullBoard, failed: nil), rightToLeft: true),
        ].compactMap(\.self)
    }

    static let colleague = "grace"

    /// A task of `stage`, `accountable` the person accountable and `claimant` its claimant.
    static func task(_ stage: TaskStage, accountable: String = me, claimant: String? = nil, needs: String = ChannelThread.BoardTask.nobody) -> ChannelThread.BoardTask {
        ChannelThread.BoardTask(stage: .known(stage), stageAt: now, needs: needs, accountable: accountable, claimant: claimant, claimedAt: claimant.map { _ in now })
    }

    static func tile(_ id: String, _ title: String, claim: String?, _ state: ThreadState, _ task: ChannelThread.BoardTask, blocked: Bool = false, pending: Bool = false, outcome: WriteOutcome? = nil) -> BoardTileFacts {
        BoardTileFacts(
            id: id, card: BoardCardFacts(title: title, claimant: claim, state: state), offers: TaskOffer.offered(task, me: me, blocked: blocked, waitedOn: false), pending: pending,
            outcome: outcome
        )
    }

    static var fullBoard: [BoardColumnFacts] {
        [
            BoardColumnFacts(id: "needs", title: BoardWords.needsYou, glyph: .waitsOnYou, tiles: [
                tile("docs", "Deploy the docs site", claim: BoardWords.staged(.inProgress, claimant: "Grace"), .needsYou, task(.inProgress, accountable: colleague, claimant: colleague, needs: me)),
            ]),
            BoardColumnFacts(id: "ready", title: TaskStage.ready.said, glyph: .ready, tiles: [
                tile("onboarding", "Ship the onboarding checklist", claim: nil, .quiet, task(.ready)),
                tile("bucket", "Rename the staging bucket", claim: BoardWords.waitsFor(2), .quiet, task(.ready, accountable: colleague), blocked: true),
                tile("acme", "Quarterly numbers for Acme", claim: nil, .quiet, task(.ready, accountable: colleague), pending: true),
            ]),
            BoardColumnFacts(id: "progress", title: TaskStage.inProgress.said, glyph: .inProgress, tiles: [
                tile("fix", "Fix the flaky sign-in test", claim: "Ada", state(.init(turn: true, agent: true)), task(.inProgress, accountable: colleague, claimant: me)),
                tile("billing", "Migrate the billing service off the legacy queue and onto the new event stream", claim: "Grace", .quiet, task(.inProgress, claimant: colleague),
                     outcome: .refused("Grace holds this task.")),
            ]),
            BoardColumnFacts(id: "review", title: TaskStage.inReview.said, glyph: .inReview, tiles: [
                tile("notes", "Write the release notes", claim: nil, .waiting(on: "Grace"), task(.inReview), outcome: .unconfirmed),
            ]),
            BoardColumnFacts(id: "done", title: TaskStage.done.said, glyph: .done, tiles: [
                tile("nightly", "Nightly report", claim: nil, .done, task(.done, accountable: colleague)),
                tile("bucket-old", "Rotate the signing keys", claim: nil, .done, task(.done)),
            ], more: true, asks: true),
        ]
    }

    /// A first page that ends in Ready: Ready says Show More, and the columns after it that they are not loaded yet.
    static var firstPage: [BoardColumnFacts] {
        [BoardColumnFacts(id: "ready", title: TaskStage.ready.said, glyph: .ready, tiles: fullBoard[1].tiles, more: true, asks: true)]
            + TaskStage.board.dropFirst().map { BoardColumnFacts(id: $0.rawValue, title: $0.said, glyph: StatusGlyph($0), tiles: [], more: true) }
    }

    /// A card under the pointer, its ⋯ over its title's end; then for the person accountable in each stage, the claimant (alone and
    /// accountable too), and anyone else in each stage, a card and the items its menu offers them; and a card waiting for a task not
    /// done, and one another task waits for.
    static func boardMenuSpecimens(look: Look, mono _: LabelFont) -> [Specimen] {
        let hovered = BoardTile(tile("fix", "Fix the flaky sign-in test and the upload retry after it", claim: "Ada", .working, task(.inProgress, claimant: me)), look: look)
        let pointed = Specimen(label: "under the pointer: its ⋯", view: hovered, size: NSSize(width: MenuSpecimen.width, height: hovered.height(at: MenuSpecimen.width))) { _ in
            Hover.put(over: hovered.card, true)
            Hover.put(over: hovered, true)
        }
        func menu(_ label: String, _ task: ChannelThread.BoardTask, title: String = "Fix the flaky sign-in test", claim: String? = nil, blocked: Bool = false, waitedOn: Bool = false) -> Specimen {
            let view = MenuSpecimen(
                BoardCardFacts(title: title, claimant: claim ?? task.claimant.map(name), state: .quiet), offers: TaskOffer.offered(task, me: me, blocked: blocked, waitedOn: waitedOn),
                look: look
            )
            return Specimen(label: label, view: view, size: view.size)
        }
        let stages = TaskStage.board + [.dropped]
        let accountable = stages.map { stage in menu("accountable: \(stage.said.lowercased())", task(stage, claimant: stage == .inProgress ? colleague : nil)) }
        let others = stages.map { stage in menu("anyone else: \(stage.said.lowercased())", task(stage, accountable: colleague, claimant: stage == .inProgress ? colleague : nil)) }
        return [pointed] + accountable + [
            menu("the claimant", task(.inProgress, accountable: colleague, claimant: me)),
            menu("the claimant, accountable", task(.inProgress, claimant: me)),
        ] + others + [
            menu("anyone: ready, waiting", task(.ready, accountable: colleague), title: "Rename the staging bucket", claim: BoardWords.waitsFor(1), blocked: true),
            menu("accountable: waited for", task(.ready), title: "Ship the onboarding checklist", waitedOn: true),
        ]
    }
}

extension TaskStage {
    /// The stages a board has a column for, in order.
    static let board: [TaskStage] = [.ready, .inProgress, .inReview, .done]
}

/// What a menu is opened on (a card, a row) over the items its menu offers, as the menu lists them: each group under a gap, those
/// that destroy something in the error's ink; or that it offers nothing.
@MainActor
final class MenuSpecimen: NSView {
    static let width = 240.0

    let size: NSSize
    private let top: NSView
    private let topHeight: Double
    /// Each item's words, and whether a gap stands before it.
    private let lines: [(label: NSTextField, startsGroup: Bool)]

    /// `top`, `height` tall, over `actions` as its menu lists them.
    init(_ top: NSView, height: Double, actions: [SailList.Action], look: Look) {
        self.top = top
        topHeight = height
        func label(_ words: String, _ ink: Tint) -> NSTextField {
            NSTextField(labelWithAttributedString: NSAttributedString(string: words, attributes: [.font: NSFont.interface(.label), .foregroundColor: NSColor(ink)]))
        }
        let items = actions.map { (label($0.title, $0.destructive ? Tint(look.error) : look.text), $0.startsGroup) }
        lines = items.isEmpty ? [(label("Offers nothing", look.textTertiary), false)] : items
        let groups = Double(lines.count { $0.startsGroup })
        size = NSSize(width: Self.width, height: height + Look.Space.s + Double(lines.count) * Self.line + groups * Look.Space.s)
        super.init(frame: .zero)
        addSubview(top)
        for line in lines {
            addSubview(line.label)
        }
    }

    /// A card saying `facts` over what its menu offers of `offers`.
    convenience init(_ facts: BoardCardFacts, offers: [TaskOffer], look: Look) {
        let card = BoardCard(facts, look: look, target: nil, action: nil)
        self.init(card, height: card.height(at: Self.width), actions: TaskOffer.actions(offers) { _ in }, look: look)
    }

    private static let line = TextStyle<TextFace.Sans>.label.lineHeight

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func layout() {
        super.layout()
        let width = Double(bounds.width)
        top.frame = NSRect(x: 0, y: 0, width: width, height: topHeight)
        var y = topHeight + Look.Space.s
        for line in lines {
            if line.startsGroup { y += Look.Space.s }
            line.label.frame = NSRect(x: BoardMeasure.headLeading, y: y, width: width - BoardMeasure.headLeading, height: Self.line)
            y += Self.line
        }
    }
}
