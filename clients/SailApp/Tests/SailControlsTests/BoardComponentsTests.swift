import AppKit
import SailAPI
@testable import SailControls
import SailKitTestSupport
import SailLook
import Testing

/// What a task offers each person, the board's columns and cards, the channel header's switch and the thread header's task chip, each
/// laid out offscreen (no window ordered in, no menu opened) and put in its states through what it takes.
@MainActor @Suite struct BoardComponentsTests {
    init() {
        ExitWatch.install()
    }

    nonisolated static let me = "ada", grace = "grace", carol = "carol"

    /// Who the person is to a task.
    enum Role: String, CaseIterable, Sendable {
        /// Accountable, someone else holding it while it is in progress.
        case accountable
        /// Holding it, someone else accountable.
        case claimant
        /// Accountable and holding it.
        case both
        /// Neither.
        case other
    }

    static func task(_ stage: TaskStage, _ role: Role) -> ChannelThread.BoardTask {
        let accountable = [.accountable, .both].contains(role) ? me : grace
        let claimant = stage == .inProgress ? ([.claimant, .both].contains(role) ? me : carol) : nil
        return ChannelThread.BoardTask(stage: .known(stage), stageAt: Date(timeIntervalSince1970: 0), accountable: accountable, claimant: claimant, claimedAt: claimant.map { _ in Date() })
    }

    /// WIRE.md section 4g, as a person is offered it: a ready task is claimed by anyone once what it waits for is done; the claimant
    /// or the accountable person moves a claimed one to review or done; the claimant releases and the accountable person takes over
    /// or sends back; the accountable person alone closes a ready or reviewed task as done, sends a reviewed one back, reopens,
    /// drops and takes off, the last two not while another task not done waits for it. Nothing else, for no one.
    nonisolated static let table: [(TaskStage, Role, blocked: Bool, waitedOn: Bool, [TaskOffer])] = [
        (.ready, .other, false, false, [.claim]),
        (.ready, .other, true, false, []),
        (.ready, .accountable, false, false, [.claim, .moveToDone, .drop, .takeOff]),
        (.ready, .accountable, true, false, [.moveToDone, .drop, .takeOff]),
        (.ready, .accountable, false, true, [.claim, .moveToDone]),
        (.inProgress, .claimant, false, false, [.moveToReview, .moveToDone, .release]),
        (.inProgress, .accountable, false, false, [.moveToReview, .moveToDone, .takeOver, .sendBack, .drop, .takeOff]),
        (.inProgress, .accountable, false, true, [.moveToReview, .moveToDone, .takeOver, .sendBack]),
        (.inProgress, .both, false, false, [.moveToReview, .moveToDone, .release, .drop, .takeOff]),
        (.inProgress, .other, false, false, []),
        (.inReview, .accountable, false, false, [.moveToDone, .sendBack, .drop, .takeOff]),
        (.inReview, .other, false, false, []),
        (.done, .accountable, false, false, [.reopen, .drop, .takeOff]),
        (.done, .other, false, false, []),
        (.dropped, .accountable, false, false, [.reopen, .takeOff]),
        (.dropped, .other, false, false, []),
    ]

    @Test(arguments: 0 ..< table.count)
    func eachPersonIsOfferedWhatTheServerTakesFromThem(_ row: Int) {
        let (stage, role, blocked, waitedOn, wanted) = Self.table[row]
        let offered = TaskOffer.offered(Self.task(stage, role), me: Self.me, blocked: blocked, waitedOn: waitedOn)
        #expect(offered == wanted, "\(stage) \(role.rawValue)\(blocked ? ", blocked" : "")\(waitedOn ? ", waited on" : ""): \(offered)")
    }

    /// The moves the server refuses everyone are offered to no one: a ready task to review, anything but a claim into progress, a
    /// dropped one to review or done; and a thread off the board offers only Add to Board, a stage this app does not know nothing.
    @Test func whatNoOneMayDoIsNeverOffered() {
        for stage in TaskStage.allCases {
            for role in Role.allCases {
                for blocked in [false, true] {
                    for waitedOn in [false, true] {
                        let offered = TaskOffer.offered(Self.task(stage, role), me: Self.me, blocked: blocked, waitedOn: waitedOn)
                        #expect(!offered.contains(.addToBoard))
                        if stage == .ready { #expect(!offered.contains(.moveToReview) && !offered.contains(.release) && !offered.contains(.takeOver)) }
                        if stage == .dropped { #expect(!offered.contains(.moveToReview) && !offered.contains(.moveToDone) && !offered.contains(.drop)) }
                        if stage != .ready { #expect(!offered.contains(.claim)) }
                        if blocked { #expect(!offered.contains(.claim)) }
                        if waitedOn { #expect(!offered.contains(.drop) && !offered.contains(.takeOff)) }
                        if role == .other { #expect(offered == (stage == .ready && !blocked ? [.claim] : []), "\(stage): \(offered)") }
                    }
                }
            }
        }
        #expect(TaskOffer.offered(nil, me: Self.me, blocked: false, waitedOn: false) == [.addToBoard])
        let unknown = ChannelThread.BoardTask(stage: .unknown("paused"), stageAt: Date(), accountable: Self.me)
        #expect(TaskOffer.offered(unknown, me: Self.me, blocked: false, waitedOn: false).isEmpty)
    }

    /// A menu of offers: each group under a separator, the moves first, who holds it next, taking it away last in the error's ink.
    @Test func aMenuGroupsWhatItOffers() {
        var ran: [TaskOffer] = []
        let actions = TaskOffer.actions([.moveToReview, .moveToDone, .takeOver, .sendBack, .drop, .takeOff]) { ran.append($0) }
        #expect(actions.map(\.title) == ["Move to In Review", "Move to Done", "Take Over", "Send Back to Ready", "Drop", "Take Off the Board"])
        #expect(actions.map(\.startsGroup) == [false, false, true, false, true, false] && actions.map(\.destructive) == [false, false, false, false, true, true])
        #expect(actions.allSatisfy { !$0.onRow })
        actions[2].run()
        #expect(ran == [.takeOver])
    }

    // MARK: The board

    static func tile(_ id: String, _ title: String = "Fix the flaky sign-in test", offers: [TaskOffer] = [.claim], pending: Bool = false, outcome: WriteOutcome? = nil) -> BoardTileFacts {
        BoardTileFacts(id: id, card: BoardCardFacts(title: title, claimant: nil, state: .quiet), offers: offers, pending: pending, outcome: outcome)
    }

    static func columns(_ count: Int = 4, more: Bool = false) -> [BoardColumnFacts] {
        (0 ..< count).map { index in
            BoardColumnFacts(id: "\(index)", title: "Column \(index)", tiles: index == 0 ? [tile("a", "Ship it"), tile("b", "Write it")] : [], more: more && index == count - 1)
        }
    }

    static func board(_ shows: BoardShows, width: Double = 1200, direction: NSUserInterfaceLayoutDirection = .leftToRight) throws -> BoardView {
        let view = BoardView(look: .light, titleFont: try TitleFont(directory: ControlsTests.fonts))
        view.userInterfaceLayoutDirection = direction
        view.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        view.show(shows, chosen: nil)
        view.layoutSubtreeIfNeeded()
        return view
    }

    /// The columns share the board's width inside its inset, never wider than their most nor narrower than their least, where the
    /// board scrolls sideways from where they start in the reading direction; right to left the first stands at the right.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func theColumnsShareTheWidthAndScrollSidewaysBelowTheirLeast(_ direction: NSUserInterfaceLayoutDirection) throws {
        #expect(BoardMeasure.columnWidth(2000, count: 4) == BoardMeasure.columnMost && BoardMeasure.columnWidth(600, count: 4) == BoardMeasure.columnLeast)
        #expect(near(BoardMeasure.columnWidth(1200, count: 4), (1200 - 2 * BoardMeasure.inset - 3 * BoardMeasure.columnGap) / 4))
        let rightToLeft = direction == .rightToLeft
        for width in [1200.0, 600] {
            let view = try Self.board(.columns(Self.columns(), failed: nil), width: width, direction: direction)
            let frames = view.columns.map { $0.convert($0.bounds, to: view) }, each = BoardMeasure.columnWidth(width, count: 4)
            #expect(frames.allSatisfy { near($0.width, each) }, "\(width) pt: \(frames)")
            for (one, next) in zip(frames, frames.dropFirst()) {
                #expect(near(rightToLeft ? one.minX - next.maxX : next.minX - one.maxX, BoardMeasure.columnGap), "\(width) pt \(direction): \(frames)")
            }
            let first = try #require(frames.first)
            #expect(near(rightToLeft ? width - first.maxX : first.minX, BoardMeasure.inset), "\(width) pt \(direction): the first column at \(first)")
            let holder = try #require(view.scroll.documentView)
            #expect(near(holder.frame.width, max(width, 2 * BoardMeasure.inset + 4 * each + 3 * BoardMeasure.columnGap)) && near(holder.frame.height, view.scroll.contentSize.height))
        }
    }

    /// Each column's head names it and counts its cards once every card of it is read; the cards stand from the head down a card's
    /// gap apart, each as tall as it says; the board says itself column by column.
    @Test func aColumnCountsItsCardsOnceWhole() throws {
        let view = try Self.board(.columns(Self.columns(more: true), failed: nil))
        #expect(view.said == ["Column 0 2: Ship it · Unclaimed; Write it · Unclaimed", "Column 1 0", "Column 2 0", "Column 3: Not loaded yet"])
        let column = try #require(view.columns.first)
        let tiles = column.tiles
        #expect(near(column.scroll.frame.minY, BoardMeasure.head) && near(tiles[0].frame.minY, 0) && near(tiles[1].frame.minY, tiles[0].frame.maxY + BoardMeasure.cardGap))
        #expect(near(tiles[0].frame.height, tiles[0].card.height(at: Double(column.bounds.width))))
        #expect(view.columns[3].head?.accessibilityLabel() == "Column 3" && view.columns[0].accessibilityLabel() == "Column 0, 2" && view.columns[0].accessibilityRole() == .group)
        #expect(tiles[0].card.accessibilityLabel() == "Ship it · Unclaimed" && tiles[0].card.accessibilityCustomActions()?.map(\.name) == ["Claim"])
    }

    /// A column draws a page of the cards it holds however many it holds, and its foot says what is left: Show More draws a page
    /// more, then, in the column the pages read end in, asks for the next page; scrolling its end into sight does the same, and
    /// nothing else asks — no layout, no resize, no column the pages read do not reach, which says Not loaded yet.
    @Test func aColumnDrawsAPageAtATimeAndAsksOnlyWhenScrolled() throws {
        let many = (0 ..< 1000).map { Self.tile("\($0)") }
        let facts = [
            BoardColumnFacts(id: "ready", title: "Ready", tiles: many, more: true, asks: true), BoardColumnFacts(id: "done", title: "Done", tiles: [], more: true),
        ]
        let view = try Self.board(.columns(facts, failed: nil), width: 1200)
        var asked = 0
        view.onMore = { asked += 1 }
        let ready = try #require(view.columns.first), done = try #require(view.columns.last)
        #expect(ready.tiles.count == BoardMeasure.drawn && !ready.more.isHidden && ready.notLoaded.isHidden)
        #expect(done.more.isHidden && !done.notLoaded.isHidden && view.said.last == "Done: Not loaded yet")
        view.frame.size.height = 900
        view.layoutSubtreeIfNeeded()
        #expect(asked == 0, "a layout or a resize asks for nothing")
        func scrollToTheEnd() {
            view.layoutSubtreeIfNeeded()
            ready.scroll.contentView.scroll(to: NSPoint(x: 0, y: max(Double(ready.scroll.documentView?.frame.height ?? 0) - Double(ready.scroll.contentSize.height), 0)))
        }
        scrollToTheEnd()
        #expect(ready.tiles.count == 2 * BoardMeasure.drawn && asked == 0, "its end in sight draws a page more of what it holds")
        let few = (0 ..< 60).map { Self.tile("\($0)") }
        view.show(.columns([BoardColumnFacts(id: "ready", title: "Ready", tiles: few, more: true, asks: true)] + facts.dropFirst(), failed: nil), chosen: nil)
        #expect(ready.tiles.count == 60)
        ready.more.performClick(nil)
        #expect(asked == 1, "all drawn, Show More asks for the next page")
        view.show(.columns([BoardColumnFacts(id: "ready", title: "Ready", tiles: few)] + facts.dropFirst(), failed: nil), chosen: nil)
        #expect(ready.more.isHidden && view.said.first?.hasPrefix("Ready 60: ") == true)
    }

    /// A card whose write was refused says so under it wherever it stands: moved to another column, it is drawn there with its
    /// note.
    @Test func aNoteMovesWithItsCard() throws {
        let refused = Self.tile("a", outcome: .refused("Grace holds this task."))
        let view = try Self.board(.columns([BoardColumnFacts(id: "ready", title: "Ready", tiles: [refused]), BoardColumnFacts(id: "done", title: "Done", tiles: [])], failed: nil))
        view.show(.columns([BoardColumnFacts(id: "ready", title: "Ready", tiles: []), BoardColumnFacts(id: "done", title: "Done", tiles: [refused])], failed: nil), chosen: nil)
        view.layoutSubtreeIfNeeded()
        #expect(view.columns[0].tiles.isEmpty && view.columns[1].tiles.first?.note?.tone == .error && view.said == ["Ready 0", "Done 1: Fix the flaky sign-in test · Unclaimed, says Grace holds this task."])
    }

    /// A change of one column lays out that column alone.
    @Test func aChangeLaysOutOnlyTheColumnItChanged() throws {
        var facts = Self.columns()
        let view = try Self.board(.columns(facts, failed: nil))
        facts[2] = BoardColumnFacts(id: "2", title: "Column 2", tiles: [Self.tile("c", "Ship more")])
        let passes = LayoutPasses.ran
        view.show(.columns(facts, failed: nil), chosen: nil)
        view.layoutSubtreeIfNeeded()
        let laid = LayoutPasses.ran[ObjectIdentifier(BoardColumn.self)].map { $0.passes - (passes[ObjectIdentifier(BoardColumn.self)]?.passes ?? 0) }
        #expect(laid == 1, "\(LayoutPasses.said(since: passes) ?? "nothing")")
    }

    /// A column's head leads with its glyph where a card's words start, its name in sentence case at full weight a row's gap after
    /// it, its count in the label's style and the tertiary ink a head's count gap after the name; VoiceOver hears the name and the
    /// count; narrow, the name is cut at its end and said whole on hover; right to left, mirrored. A head with no glyph starts its
    /// name where the glyph would stand.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aColumnsHeadLeadsWithItsGlyph(_ direction: NSUserInterfaceLayoutDirection) throws {
        var facts = Self.columns()
        facts[0] = BoardColumnFacts(id: "needs", title: BoardWords.needsYou, glyph: .waitsOnYou, tiles: [Self.tile("a", "Ship it")])
        let view = try Self.board(.columns(facts, failed: nil), direction: direction)
        let head = try #require(view.columns.first?.head), width = Double(head.bounds.width), side = StatusGlyph.side, rightToLeft = direction == .rightToLeft
        let glyph = try #require(head.glyphFrame)
        #expect(glyph == NSRect(x: rightToLeft ? width - BoardMeasure.headLeading - side : BoardMeasure.headLeading, y: ((BoardMeasure.head - side) / 2).rounded(.down), width: side, height: side), "\(direction): \(glyph)")
        #expect(head.title == "Needs you" && head.glyph == .waitsOnYou && head.count == 1 && head.accessibilityLabel() == "Needs you, 1" && head.tip == nil)
        #expect(head.fittedName.string == "Needs you" && WorkComponentsTests.weight(head.fittedName) == .semibold)
        #expect(BoardMeasure.headName == .labelStrong && BoardMeasure.headCount == .label)
        #expect(view.columns[1].head?.glyphFrame == nil, "a column given no glyph draws none")
        let narrow = BoardHead(String(repeating: "In progress ", count: 6), glyph: .inProgress, count: 2, look: .light)
        narrow.frame = NSRect(x: 0, y: 0, width: 160, height: BoardMeasure.head)
        #expect(narrow.fittedName.string.hasSuffix("\u{2026}") && narrow.tip == narrow.title)
    }

    /// A card's ⋯ stands over its title's end before its glyph, never over it, so its state stays in sight under the pointer; a card
    /// with no glyph has its ⋯ at its padding. VoiceOver hears the card's words and its agent's state. Right to left, mirrored.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aCardsMenuStandsBeforeItsGlyph(_ direction: NSUserInterfaceLayoutDirection) throws {
        let needs = BoardTileFacts(id: "a", card: BoardCardFacts(title: "Deploy the docs site", claimant: "Grace", state: .needsYou), offers: [.claim])
        let view = try Self.board(.columns([BoardColumnFacts(id: "c", title: "Needs you", glyph: .waitsOnYou, tiles: [needs, Self.tile("b", "Ship it")])], failed: nil), direction: direction)
        let column = try #require(view.columns.first), stated = try #require(column.tiles.first), quiet = try #require(column.tiles.last)
        for tile in [stated, quiet] {
            tile.layoutSubtreeIfNeeded()
        }
        let width = Double(stated.bounds.width), inset = BoardMeasure.headLeading, rightToLeft = direction == .rightToLeft
        #expect(!stated.menuFrame.intersects(stated.card.glyph.frame), "\(direction): the ⋯ at \(stated.menuFrame) covers the glyph at \(stated.card.glyph.frame)")
        #expect(near(rightToLeft ? Double(stated.menuFrame.minX) : width - Double(stated.menuFrame.maxX), inset + StatusGlyph.side + BoardCardMeasure.glyphGap), "\(direction): \(stated.menuFrame)")
        #expect(near(rightToLeft ? Double(quiet.menuFrame.minX) : width - Double(quiet.menuFrame.maxX), inset) && quiet.card.glyphRoom == 0)
        #expect(stated.card.accessibilityLabel() == "Deploy the docs site · Grace, Needs you" && quiet.card.accessibilityLabel() == "Ship it · Unclaimed")
        #expect(stated.facts.said == "Deploy the docs site · Grace", "what the board says, read by the drive, is unchanged")
    }

    /// First read, each column's head stands over skeleton bars where a card's title and claim will be; empty, the board says what
    /// to do; failed, why, with Try Again where asking again may mend it; a later read failed over columns held, in a banner.
    @Test func readingEmptyAndFailed() throws {
        let reading = try Self.board(.reading([Status(.ready), Status(.inProgress)]))
        #expect(reading.said == ["reading"] && reading.columns.count == 2 && reading.columns.allSatisfy { $0.skeletons.count == 2 * BoardMeasure.skeletonWords.count && $0.tiles.isEmpty })
        #expect(reading.columns.map { $0.head?.title } == ["Ready", "In progress"] && reading.columns.map { $0.head?.glyph } == [.ready, .inProgress] && reading.columns.allSatisfy { $0.head?.count == nil })
        let empty = try Self.board(.empty)
        #expect(empty.columns.isEmpty && empty.state?.title.stringValue == BoardWords.empty && empty.state?.body.stringValue == BoardWords.emptyBody && empty.state?.actions.isEmpty == true)
        var tried = 0
        let failed = try Self.board(.failed(.unreachable("the server")))
        failed.onTryAgain = { tried += 1 }
        #expect(failed.state?.title.stringValue == BoardWords.failed)
        try #require(failed.state?.actions.first).performClick(nil)
        #expect(tried == 1)
        let later = try Self.board(.columns(Self.columns(), failed: .unreachable("the server")))
        let banner = try #require(later.banner)
        #expect(banner.action?.title == "Try Again" && near(later.scroll.frame.minY, banner.frame.maxY) && later.columns.count == 4)
        later.show(.columns(Self.columns(), failed: nil), chosen: nil)
        #expect(later.banner == nil)
    }

    /// A card opens its thread when clicked; its menu, on ⋯ and a right-click, offers what the person may do and tells the board the
    /// choice; under the pointer ⋯ shows over its title's end, backed in its fill; pending, it is dimmed and offers nothing; a write
    /// refused says the server's words under it with Discard, and one not known Ask Again.
    @Test func aCardOpensOffersAndSaysWhatBecameOfItsWrite() throws {
        let view = try Self.board(.columns([BoardColumnFacts(id: "ready", title: "Ready", tiles: [Self.tile("a", offers: [.claim, .moveToDone])])], failed: nil))
        var opened: [String] = [], chose: [String] = [], again: [String] = [], discarded: [String] = []
        view.onOpen = { opened.append($0) }
        view.onOffer = { chose.append("\($0) \($1.title)") }
        view.onAgain = { again.append($0) }
        view.onDiscard = { discarded.append($0) }
        let tile = try #require(view.tile("a"))
        tile.card.performClick(nil)
        #expect(opened == ["a"])
        let menu = try #require(tile.card.menu)
        #expect(menu.items.map(\.title) == ["Claim", "Move to Done"] && tile.more.menu === menu)
        menu.performActionForItem(at: 1)
        #expect(chose == ["a Move to Done"])
        #expect(tile.more.superview?.isHidden == true, "⋯ shows only under the pointer")
        Hover.put(over: tile, true)
        #expect(tile.more.superview?.isHidden == false)
        view.show(.columns([BoardColumnFacts(id: "ready", title: "Ready", tiles: [Self.tile("a", pending: true)])], failed: nil), chosen: "a")
        #expect(view.tile("a") === tile && !tile.card.isEnabled && tile.card.menu == nil && tile.card.chosen && tile.facts.said == "Fix the flaky sign-in test · Unclaimed, pending")
        view.show(.columns([BoardColumnFacts(id: "ready", title: "Ready", tiles: [Self.tile("a", outcome: .refused("Grace holds this task."))])], failed: nil), chosen: nil)
        view.layoutSubtreeIfNeeded()
        let refused = try #require(tile.note)
        #expect(refused.tone == .error && refused.action?.title == "Discard" && near(refused.frame.minY, tile.card.frame.maxY + BoardMeasure.cardGap))
        #expect(near(tile.frame.height, tile.card.frame.height + BoardMeasure.cardGap + refused.frame.height))
        refused.action?.performClick(nil)
        view.show(.columns([BoardColumnFacts(id: "ready", title: "Ready", tiles: [Self.tile("a", outcome: .unconfirmed)])], failed: nil), chosen: nil)
        let unknown = try #require(tile.note)
        #expect(unknown.tone == .warning && unknown.action?.title == "Ask Again")
        unknown.action?.performClick(nil)
        #expect(discarded == ["a"] && again == ["a"])
    }

    /// Laid out, the board left as it is lays nothing out again: its layout writes nothing that asks for another.
    @Test func layingOutAgainLaysNothingOut() throws {
        let view = try Self.board(.columns(Self.columns(more: true), failed: .unreachable("the server")))
        let passes = LayoutPasses.ran
        view.layoutSubtreeIfNeeded()
        #expect(LayoutPasses.said(since: passes) == nil, "\(LayoutPasses.said(since: passes) ?? "")")
    }

    // MARK: The headers

    /// With the switch's three views, from 540 pt (under the 673 pt the threads and the thread are laid in at the least, where three
    /// views fit with room; under 540 pt the name gives up its least and then the views meet, as the V5 sheets' question 1 found and
    /// its ruling kept) up, in both directions and whatever the connection says,
    /// nothing in the channel's bar overlaps or leaves it, the name keeps its least, and the switch follows the name a gap after it,
    /// whole; choosing on it tells the bar's owner.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func theSwitchFollowsTheNameAndNothingOverlaps(_ direction: NSUserInterfaceLayoutDirection) throws {
        let long = String(repeating: "billing-and-invoicing-", count: 6), rightToLeft = direction == .rightToLeft
        for width in stride(from: 540.0, through: 900, by: 8) {
            for name in ["app", long] {
                var chose: [ChannelPart] = []
                let header = ChannelHeader(
                    name: name, members: ChannelComponentsTests.members, parts: ChannelPart.allCases, chosen: .board, look: .light, mono: try ControlsTests.mono(), onPart: { chose.append($0) }
                ) {}
                header.userInterfaceLayoutDirection = direction
                header.frame = NSRect(x: 0, y: 0, width: width, height: ChannelHeaderMeasure.height)
                for connection in ChannelConnection.allCases {
                    header.connection = connection
                    header.layoutSubtreeIfNeeded()
                    let parts = try #require(header.parts)
                    let shown: [(String, NSView)] = [("sign", header.sign), ("name", header.title), ("switch", parts), ("word", header.word), ("mark", header.spinner), ("members", header.members.button), ("New Thread", header.newThread)].filter { !$0.1.isHidden }
                    for (index, (one, view)) in shown.enumerated() {
                        #expect(header.bounds.contains(view.frame), "\(width) pt \(direction) \(connection): \(one) \(view.frame) leaves the bar")
                        for (other, beside) in shown.dropFirst(index + 1) {
                            #expect(view.frame.intersection(beside.frame).width < 0.5, "\(width) pt \(direction) \(connection): \(one) \(view.frame) overlaps \(other) \(beside.frame)")
                        }
                    }
                    #expect(Double(header.title.frame.width) >= min(ChannelHeaderMeasure.nameLeast, Double(header.title.cell?.cellSize.width ?? 0)) - 0.5, "\(width) pt \(direction) \(connection): the name is cut to \(header.title.frame.width)")
                    #expect(near(parts.frame.width, parts.fittingSize.width))
                    #expect(near(rightToLeft ? header.title.frame.minX - parts.frame.maxX : parts.frame.minX - header.title.frame.maxX, ChannelHeaderMeasure.gap), "\(width) pt \(direction): the switch at \(parts.frame), the name at \(header.title.frame)")
                }
                header.parts?.step(-1)
                #expect(chose == [.threads] && header.parts?.chosen == .threads)
            }
        }
        let without = ChannelHeader(name: "app", members: ChannelComponentsTests.members, look: .light, mono: try ControlsTests.mono()) {}
        #expect(without.parts == nil)
    }
}
