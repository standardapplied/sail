import AppKit
import Foundation
import SailAPI
import SailControls
import SailChat
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// A chat pane over a ChatDesk: what it draws, how it streams and scrolls, what its composer offers.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ChatPaneTests {
    static let dock = Place.workspace(project: "harbor", name: "dock")
    static let claude = AgentStart(harness: "claude-code", display: "Claude Code", mode: "default", form: .chat, modeLabel: "Asks first")
    static let five = "00000000-0000-7000-8000-000000000005"

    static func client(_ transport: any Transport) -> SailClient {
        SailClient(transport: transport, token: "sess_a1")
    }

    /// A pane for chat `chat` (a new chat when nil), `size` big, reading `desk` as one signed in.
    static func pane(_ desk: ChatDesk, chat: String? = five, look: Look = .light, size: NSSize = NSSize(width: 900, height: 700)) throws -> ChatPane {
        var bench = Workbench()
        let id = bench.newChat(in: dock, agent: claude)
        if let chat { bench.bind(id, to: chat) }
        let pane = try #require(bench.panes[id])
        let readers = ChatReaders(), calls = client(desk)
        readers.signedIn(calls)
        let conversation = ChatConversation(chat: chat, place: dock, agent: claude) { calls }
        let view = ChatPane(
            pane, conversation: conversation, readers: readers, look: look, mono: try LabelFont(directory: LookTests.fonts),
            titles: try TitleFont(directory: LookTests.fonts)
        )
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        return view
    }

    static func settle(_ view: ChatPane) {
        view.layoutSubtreeIfNeeded()
    }

    /// Rows drawn once from the golden log: a view per row in sight, each made once, a draw with
    /// nothing new making none.
    @Test func aTablesCellsAreTextThatCanBeCopied() throws {
        let blocks = MessageBlocks.split("| Test | Covers |\n| :--- | ---: |\n| BerthTest | sizes |\n| PierTest | piers |\n")
        let table = try #require(blocks.lazy.compactMap { if case let .table(table) = $0 { table } else { nil } }.first, "no table in \(blocks)")
        let grid = TableGrid(table, ink: ChatInk(look: .light, mono: try LabelFont(directory: LookTests.fonts)))
        let size = grid.size(least: 200)
        #expect(grid.cells.joined().allSatisfy { $0.isSelectable && $0.superview === grid })
        #expect(grid.cells.map { $0.map(\.stringValue) } == [["TEST", "COVERS"], ["BerthTest", "sizes"], ["PierTest", "piers"]])
        let sizes = grid.cells[1][1], piers = grid.cells[2][1]
        #expect(abs(Double(sizes.frame.maxX) - Double(piers.frame.maxX)) < 1 && Double(size.height) == TableBlock.cell.head + 2 * TableBlock.cell.row, "a right column is not aligned right")
    }

    @Test func theGoldensRowsAreDrawnOnce() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        Self.settle(view)
        let rows = view.conversation.model.rows.count
        #expect(rows > 0 && view.rows.live.count == rows && view.rows.made == rows)
        view.drawNow()
        #expect(view.rows.made == rows, "a draw with nothing new made row views again")
        #expect(view.empty.isHidden && !view.rows.isHidden)
        view.stopFollowing()
    }

    /// Invariant 3: 200 text items streaming into one reply lay each settled block out once, only
    /// the open one again; blocks above never move.
    @Test func streamingLaysOutOnlyTheLastBlock() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        try desk.append("message", to: Self.five, ["text": "Explain the berths"])
        var tops: [Double] = []
        for index in 1 ... 200 {
            try desk.append("text", to: Self.five, ["text": index % 10 == 0 ? "paragraph \(index).\n\n" : "word \(index) "])
            #expect(await RunnerTabTests.until { view.conversation.model.last == Int64(6 + index) })
            Self.settle(view)
            let row = try #require(view.rows.live.values.compactMap { $0 as? TextRow }.first)
            let settledTops = row.blocks.views.dropLast().map { Double($0.frame.minY) }
            #expect(Array(settledTops.prefix(tops.count)) == tops, "a block above moved")
            tops = settledTops
        }
        let row = try #require(view.rows.live.values.compactMap { $0 as? TextRow }.first)
        #expect(row.settledLayouts == row.blocks.views.count - 1, "a settled block was laid out \(row.settledLayouts) times for \(row.blocks.views.count - 1) blocks")
        view.stopFollowing()
    }

    /// Invariant 4: Send between turns, Queue and Stop (⌘.) while a turn is open, Stopping once
    /// asked, and no composer once the chat ended, "Chat ended" in its place.
    @Test func theComposerOffersWhatTheTurnAllows() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        Self.settle(view)
        let composer = view.composer
        #expect(composer.send.title == "Send" && !composer.send.isEnabled && composer.stop.isHidden)
        let field = try #require(composer.field.enclosingScrollView)
        #expect(composer.send.superview === field.superview && composer.send.frame.minY >= field.frame.maxY - 1 && composer.mode.frame.minY >= field.frame.maxY - 1, "the bar is not under the field (4b): field \(field.frame), Send \(composer.send.frame)")
        composer.text = "Run the tests"
        #expect(composer.send.isEnabled)
        #expect(composer.mode.stringValue == "Asks first" && !composer.mode.isHidden)
        desk.turnOpen(Self.five, true)
        try desk.append("text", to: Self.five)
        #expect(await RunnerTabTests.until { view.conversation.model.turnOpen })
        #expect(composer.newLine.stringValue == "⏎ queue", "the hint mid-turn is \(composer.newLine.stringValue)")
        #expect(composer.send.title == "Queue" && !composer.stop.isHidden && composer.stop.keyEquivalent == "." && composer.stop.keyEquivalentModifierMask == .command)
        composer.stopPressed()
        #expect(await RunnerTabTests.until { composer.stop.busyWord == "Stopping" })
        try desk.append("interrupted", to: Self.five)
        try desk.append("turn_ended", to: Self.five)
        #expect(await RunnerTabTests.until { composer.stop.isHidden })
        #expect(composer.stop.keyEquivalent.isEmpty, "a hidden Stop holds ⌘.")
        desk.end(Self.five)
        #expect(await RunnerTabTests.until { composer.closed })
        #expect(composer.notice.stringValue == "Chat ended" && !composer.notice.isHidden)
        view.stopFollowing()
    }

    /// A refused send says the server's words and puts its words back in the empty field; sending
    /// again lets the line go; words edited away let the message go; one refused while the field
    /// held other words says its own.
    @Test func aRefusedSendComesBackOnlyIntoAnEmptyField() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        desk.refuse(.send, as: "refusal-chat-ended")
        view.composer.text = "Fix the berths"
        view.composer.sendPressed()
        #expect(await RunnerTabTests.until { view.composer.text == "Fix the berths" }, "the refused words did not come back")
        let reason = try #require(view.conversation.model.unsent.first?.reason.description)
        #expect(view.composer.notice.stringValue == reason && view.composer.notice.textColor == NSColor(Look.light.error))
        desk.refuse(.send, as: "refusal-chat-ended")
        view.composer.text = "And the piers"
        view.composer.sendPressed()
        #expect(await RunnerTabTests.until { view.conversation.model.unsent.count == 1 && view.composer.text == "And the piers" })
        view.composer.text = "And the piers, all of them"
        #expect(view.conversation.model.unsent.isEmpty && view.composer.notice.isHidden, "a message whose words were edited away kept its line")
        #expect(ChatPane.said(.notSent(text: "Fix the berths at pier four before the tide turns tonight", reason: reason), look: .light).words == "Not sent: “Fix the berths at pier four before the…”. \(reason)")
        view.stopFollowing()
    }

    /// The composer says New session's mode in its words while the chat is in that mode, and nothing
    /// once another mode is in force, whose words it was not given.
    @Test func theModeIsSaidWhileTheChatIsInIt() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        #expect(!view.composer.mode.isHidden && view.composer.mode.stringValue == "Asks first", "the mode \(String(describing: view.conversation.model.mode)) was said as \(view.composer.mode.stringValue)")
        try desk.append("mode_changed", to: Self.five, ["mode": "plan"])
        #expect(await RunnerTabTests.until { view.composer.mode.isHidden }, "another mode was said in New session's words")
        view.stopFollowing()
        for width in [160.0, 240.0, 480.0] {
            let composer = try Self.pane(desk, chat: nil, size: NSSize(width: width, height: 500)).composer, mode = composer.mode
            let controls = ([composer.send, composer.stop, composer.newLine] as [NSView]).filter { !$0.isHidden }.map { Double($0.frame.minX) }.min() ?? .infinity
            #expect(mode.isHidden || (mode.frame.width == mode.fittingSize.width && Double(mode.frame.maxX) <= controls), "the mode is cut or under a control at \(width) pt: \(mode.frame)")
            let hint = composer.placeholder, whole = Double(hint.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: hint.frame.width, height: 1000)).height ?? 0)
            #expect(whole <= Double(hint.frame.height) + 0.5, "the placeholder is cut at \(width) pt: \(whole) pt of words in \(hint.frame.height)")
        }
        #expect(try Self.pane(desk, chat: nil, size: NSSize(width: 160, height: 500)).composer.mode.isHidden, "the mode was not dropped whole where it cannot fit")
    }

    /// ⏎ sends and clears the field; ⇧⏎ makes a new line; ⏎ while an input method composes sends
    /// nothing.
    @Test func returnSendsAndShiftReturnAndMarkedTextDoNot() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        let field = view.composer.field
        view.composer.text = "Which tests cover the berths?"
        field.setMarkedText("べ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!view.composer.textView(field, doCommandBy: #selector(NSResponder.insertNewline(_:))), "⏎ was taken from the input method")
        #expect(!desk.requests.contains { $0.path.hasSuffix("/messages") }, "⏎ sent while an input method was composing")
        field.unmarkText()
        view.composer.text = "Which tests cover the berths?"
        _ = view.composer.textView(field, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(view.composer.text.isEmpty)
        #expect(await RunnerTabTests.until { view.conversation.model.rows.contains { $0.kind == .said("Which tests cover the berths?") } })
        view.stopFollowing()
    }

    /// Pinned at the bottom it follows the newest line; scrolled up it stays where the person is and
    /// Jump to Latest shows, which takes them back down.
    @Test func scrolledUpItStaysAndJumpToLatestBringsItBack() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        for index in 1 ... 120 {
            try desk.append("message", to: Self.five, ["text": "Message \(index), long enough to take a line or two in the column."])
        }
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 125 })
        Self.settle(view)
        let clip = view.rows.scroll.contentView
        #expect(view.rows.pinned && view.rows.jump.isHidden)
        #expect(abs(Double(clip.bounds.maxY) - Double(view.rows.document.frame.height)) < 1, "not at the bottom")
        clip.scroll(to: NSPoint(x: 0, y: 400))
        view.rows.scroll.reflectScrolledClipView(clip)
        #expect(!view.rows.pinned && !view.rows.jump.isHidden)
        let shown = Double(clip.bounds.minY)
        try desk.append("message", to: Self.five, ["text": "One more"])
        #expect(await RunnerTabTests.until { view.conversation.model.last == 126 })
        Self.settle(view)
        #expect(abs(Double(clip.bounds.minY) - shown) < 1, "a new row moved the person scrolled up")
        view.rows.jumpToLatest()
        #expect(view.rows.pinned && view.rows.jump.isHidden)
        #expect(abs(Double(clip.bounds.maxY) - Double(view.rows.document.frame.height)) < 1)
        view.stopFollowing()
    }

    /// Scrolled up, a narrower window that rewraps every row above keeps the row at the top of the
    /// view where it was.
    @Test func scrolledUpTheRowInSightStaysAsTheRowsAboveRewrap() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        for index in 1 ... 120 {
            try desk.append("message", to: Self.five, ["text": "Message \(index), long enough to take a line or two in the column."])
        }
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 125 })
        Self.settle(view)
        let clip = view.rows.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 2000))
        view.rows.scroll.reflectScrolledClipView(clip)
        Self.settle(view)
        let top = Double(clip.bounds.minY) + 1
        let (row, shown) = try #require(view.rows.live.first { Double($0.value.frame.minY) <= top && Double($0.value.frame.maxY) > top })
        let offset = Double(clip.bounds.minY) - Double(shown.frame.minY)
        view.frame.size.width = 420
        Self.settle(view)
        let after = try #require(view.rows.live[row], "the row in sight was let go")
        #expect(abs(Double(clip.bounds.minY) - Double(after.frame.minY) - offset) < 1, "the row in sight moved by \(Double(clip.bounds.minY) - Double(after.frame.minY) - offset) pt")
        view.stopFollowing()
    }

    /// A pane made again in another look over the same conversation (a change of appearance) keeps
    /// the person scrolled up where they were, not pinned to the bottom.
    @Test func aPaneMadeAgainKeepsThePlaceScrolledTo() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        for index in 1 ... 120 {
            try desk.append("message", to: Self.five, ["text": "Message \(index), long enough to take a line or two in the column."])
        }
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 125 })
        Self.settle(view)
        let clip = view.rows.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 1200))
        view.rows.scroll.reflectScrolledClipView(clip)
        Self.settle(view)
        let place = try #require(view.rows.place, "scrolled up, it has no place")
        var bench = Workbench()
        let id = bench.newChat(in: Self.dock, agent: Self.claude)
        bench.bind(id, to: Self.five)
        let pane = try #require(bench.panes[id])
        let again = ChatPane(pane, conversation: view.conversation, readers: ChatReaders(), look: .dark, mono: try LabelFont(directory: LookTests.fonts), titles: try TitleFont(directory: LookTests.fonts))
        again.frame = view.frame
        again.rows.go(to: place)
        Self.settle(again)
        #expect(!again.rows.pinned && again.rows.jump.isHidden == false, "the pane made again is pinned to the bottom")
        #expect(again.rows.place.map { $0.row == place.row && abs($0.offset - place.offset) < 1 } == true, "it shows \(String(describing: again.rows.place)), not \(place)")
        view.stopFollowing()
    }

    /// Ten thousand rows cost a screen of row views, at the bottom and scrolled to the top.
    @Test func tenThousandRowsMakeAScreenOfViews() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        for index in 1 ... 10_000 {
            try desk.append(index.isMultiple(of: 3) ? "message" : "text", to: Self.five, ["text": "Line \(index) of the long conversation."])
        }
        view.follow()
        #expect(await RunnerTabTests.until(30) { view.conversation.model.last == 10_005 })
        Self.settle(view)
        #expect(view.rows.live.count < 120, "\(view.rows.live.count) row views for one screen")
        view.rows.scroll.contentView.scroll(to: .zero)
        view.rows.scroll.reflectScrolledClipView(view.rows.scroll.contentView)
        #expect(view.rows.live.count < 120 && view.rows.live.keys.contains(0))
        view.stopFollowing()
    }

    /// Invariant 5: a new chat says where it works, the composer below it; nothing in the header
    /// but where.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aNewChatSaysWhereItWillWork(_ name: String, _ look: Look) throws {
        let desk = try ChatDesk(), view = try Self.pane(desk, chat: nil, look: look)
        #expect(!view.empty.isHidden && view.rows.isHidden, "\(name)")
        #expect(view.empty.title.stringValue == "Start a conversation in dock")
        #expect(view.header.title.stringValue == "New chat" && view.header.place.stringValue == "in dock · harbor · Claude Code")
        #expect(view.header.glyph.isHidden && view.header.state.isHidden)
        #expect(view.composer.placeholder.stringValue == "Ask Claude Code to change, explain or build something in harbor")
        #expect(view.header.layer?.backgroundColor == NSColor(look.canvas).cgColor)
    }

    /// The column is at most 600 pt and centred; at the least window the composer stays inside.
    @Test(arguments: [480.0, 900.0, 1276.0, 1600.0])
    func theColumnIsCentredAndBounded(_ width: Double) async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk, size: NSSize(width: width, height: 600))
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        Self.settle(view)
        let column = ConversationView.column(in: width)
        #expect(column.width <= 600 - 2 * ConversationView.side + 0.5)
        #expect(abs(column.start * 2 + column.width - width) < 0.5, "not centred")
        for row in view.rows.live.values {
            #expect(Double(row.frame.minX) >= column.start - 0.5 && Double(row.frame.maxX) <= column.start + column.width + 0.5)
        }
        #expect(view.composer.frame.minX >= 0 && view.composer.frame.maxX <= width)
        view.stopFollowing()
    }
}
