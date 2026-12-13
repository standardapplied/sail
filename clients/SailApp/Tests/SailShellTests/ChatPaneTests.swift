import AppKit
import Foundation
import SailAPI
@testable import SailControls
import SailChat
import SailKitTestSupport
import SailLook
import SailVT
@testable import SailShell
import SailWorkbench
import Testing

/// A chat pane over a ChatDesk: what it draws, how it streams and scrolls, what its composer offers.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ChatPaneTests {
    static let dock = Place.workspace(project: "harbor", name: "dock")
    static let modes = (try? Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, body: Exchange("workspace-agents-dock").body)))?.offered.first?.chat?.modes
    static let claude = AgentStart(harness: "claude-code", display: "Claude Code", mode: "default", form: .chat, chatModes: modes)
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

    static var ink: ChatInk {
        get throws { ChatInk(look: .light, mono: try LabelFont(directory: LookTests.fonts)) }
    }

    static func table(_ markdown: String) throws -> MessageBlocks.Table {
        let blocks = MessageBlocks.split(markdown)
        return try #require(blocks.lazy.compactMap { if case let .table(table) = $0 { table } else { nil } }.first, "no table in \(blocks)")
    }

    /// The columns, in points, where `view` draws ink inside `band` on the ground at the band's
    /// corner, as it draws itself now, drawn at 4 pixels a point whatever the screen's scale: a 1x
    /// screen (CI's) would round every edge to a whole point and the 2x Macs to half of one.
    static func ink(in view: NSView, _ band: NSRect) throws -> ClosedRange<Double>? {
        view.layoutSubtreeIfNeeded()
        let scale = 4.0
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int((Double(view.bounds.width) * scale).rounded(.up)), pixelsHigh: Int((Double(view.bounds.height) * scale).rounded(.up)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let rows = max(0, Int(Double(band.minY) * scale)) ..< min(bitmap.pixelsHigh, Int(Double(band.maxY) * scale))
        let xs = max(0, Int(Double(band.minX) * scale)) ..< min(bitmap.pixelsWide, Int(Double(band.maxX) * scale))
        let ground = try #require(bitmap.colorAt(x: xs.lowerBound, y: rows.lowerBound)?.usingColorSpace(.sRGB))
        let columns = xs.filter { x in
            rows.contains { y in
                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return abs(pixel.redComponent - ground.redComponent) + abs(pixel.greenComponent - ground.greenComponent) + abs(pixel.blueComponent - ground.blueComponent) + abs(pixel.alphaComponent - ground.alphaComponent) > 0.3
            }
        }
        guard let first = columns.first, let last = columns.last else { return nil }
        return Double(first) / scale ... Double(last + 1) / scale
    }

    /// The kind of view a block is drawn in.
    static func kind(_ block: MessageBlocks.Block) -> String {
        switch block {
        case .paragraph, .heading: "Paragraph"
        case .code: "CodeBlock"
        case .list: "ListBlock"
        case .quote: "QuoteBlock"
        case .rule: "RuleBlock"
        case .table: "TableBlock"
        }
    }

    /// Every word `view` and the text views inside it show.
    static func words(in view: NSView) -> String {
        (((view as? NSTextView).map { [$0.string] } ?? []) + view.subviews.map(words)).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// A table is one text the person can select and copy as clean tab-separated rows (its head as
    /// written, no tab before a first cell, a tab inside a cell a space), each column on its stop
    /// (a right column aligned right) and each line centred on its row; rows streaming in are
    /// appended to the same text, the rows before them kept.
    @Test func aTableIsOneTextThatCanBeCopied() throws {
        let markdown = "| Test | Covers |\n| :--- | ---: |\n| BerthTest | sizes |\n| PierTest | piers |\n"
        let block = TableBlock(try Self.table(markdown), ink: try Self.ink)
        #expect(block.fit(400) == TableBlock.cell.head + 2 * TableBlock.cell.row)
        #expect(block.text.isSelectable && block.text.string == "\tTEST\tCOVERS\n\tBerthTest\tsizes\n\tPierTest\tpiers")
        func copied(_ text: MessageText, _ range: NSRange) -> String? {
            text.pasteboard = NSPasteboard(name: NSPasteboard.Name("table-copy-\(UUID())"))
            text.setSelectedRange(range)
            text.copy(nil)
            return text.pasteboard.string(forType: .string)
        }
        let all = NSRange(location: 0, length: block.text.string.utf16.count)
        #expect(copied(block.text, all) == "Test\tCovers\nBerthTest\tsizes\nPierTest\tpiers")
        #expect(copied(block.text, (block.text.string as NSString).range(of: "\tBerthTest\tsizes")) == "BerthTest\tsizes")
        let tabbed = TableBlock(try Self.table("| Pier\tName | Covers |\n| - | - |\n| Pier\tFour | sizes |\n"), ink: try Self.ink)
        #expect(copied(tabbed.text, NSRange(location: 0, length: tabbed.text.string.utf16.count)) == "Pier Name\tCovers\nPier Four\tsizes", "a tab in a cell made another column")
        let layout = try #require(block.text.layoutManager), container = try #require(block.text.textContainer)
        func box(_ words: String) -> NSRect {
            let glyphs = layout.glyphRange(forCharacterRange: (block.text.string as NSString).range(of: words), actualCharacterRange: nil)
            return layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: block.text.textContainerOrigin.x, dy: block.text.textContainerOrigin.y)
        }
        #expect(abs(box("sizes").maxX - box("piers").maxX) < 1, "a right column is not aligned right: \(box("sizes")) \(box("piers"))")
        #expect(abs(Double(box("BerthTest").minX) - TableBlock.cell.x) < 1 && abs(box("BerthTest").minX - box("PierTest").minX) < 1)
        let middles = ["TEST", "BerthTest", "PierTest"].map { Double(box($0).midY) }
        let rows = [TableBlock.cell.head / 2, TableBlock.cell.head + TableBlock.cell.row / 2, TableBlock.cell.head + 1.5 * TableBlock.cell.row]
        #expect(zip(middles, rows).allSatisfy { abs($0 - $1) < 2.5 }, "the lines' middles \(middles) are off their rows' \(rows)")
        #expect(block.show(.table(try Self.table(markdown + "| DockTest | docks |\n"))) && block.text.string.hasSuffix("piers\n\tDockTest\tdocks"))
        #expect(!block.show(.table(try Self.table("| Other | Head |\n| - | - |\n| a | b |\n"))), "another table was shown in place")
    }

    /// A streaming table grows by its last row: a row appended styles its own line alone, a column
    /// widened every line once; a last row that stops being a row and comes back is never doubled;
    /// a repaint draws only the grid lines it crosses.
    @Test func aStreamingTableSetsItsLastRowAlone() throws {
        let head = "| Test | Covers |\n| - | - |\n", ink = try Self.ink
        let block = TableBlock(try Self.table(head + "| r | s |\n| r | s |\n"), ink: ink)
        #expect(block.restyled == 1)
        for count in 3 ... 500 {
            #expect(block.show(.table(try Self.table(head + String(repeating: "| r | s |\n", count: count)))))
        }
        #expect(block.restyled == 1, "rows streaming in styled every line again \(block.restyled - 1) times")
        #expect(block.text.string.components(separatedBy: "\n").count == 501)
        #expect(block.show(.table(try Self.table(head + String(repeating: "| r | s |\n", count: 500) + "| a berth named at length | s |\n"))) && block.restyled == 2)
        _ = block.fit(400)
        let line = { (index: Double) in NSRect(x: 0, y: TableBlock.cell.head + index * TableBlock.cell.row - 5, width: 10, height: 10) }
        #expect(block.grid.lines(crossing: line(100)).count <= 2 && block.grid.lines(crossing: line(100)).contains(100), "a repaint of one line draws \(block.grid.lines(crossing: line(100)))")
        #expect(block.grid.lines(crossing: block.grid.bounds) == 0 ..< 502)
        let stack = BlockStack(ink: ink)
        for rows in ["| 1 | 2 |\n| 3 | 4 |\n", "| 1 | 2 |\n", "| 1 | 2 |\n| 3 | 4 |\n"] {
            stack.show(MessageBlocks.split(head + rows))
        }
        let table = try #require(stack.views.first as? TableBlock)
        #expect(table.text.string.components(separatedBy: "\n") == ["\tTEST\tCOVERS", "\t1\t2", "\t3\t4"], "a row came back doubled: \(table.text.string)")
    }

    /// A reply of every kind of block: a code block, a table, a rule, a one-line paragraph, a
    /// heading, a list and a quote.
    static let everyBlock = "Berths.\n\n# Berths\n\n```swift\nlet berth = 1\n```\n\n| Test | Covers |\n| - | - |\n| BerthTest | sizes |\n\n---\n\n- one\n- two\n\n> quoted\n\nDone."

    /// A reply's blocks take the column's width each time it changes, narrower and wider: a code
    /// block's box with Copy inside it, a table, a rule, a one-line paragraph, a heading, a list
    /// and a quote.
    @Test func everyBlockTakesTheColumnsWidthAsItChanges() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        try desk.append("message", to: Self.five, ["text": "Show the berths"])
        try desk.append("text", to: Self.five, ["text": Self.everyBlock])
        #expect(await RunnerTabTests.until { view.conversation.model.last == 7 })
        for width in [900.0, 420.0, 1100.0] {
            view.frame.size.width = width
            Self.settle(view)
            let column = ChatColumn(pane: width).width
            let row = try #require(view.rows.live.values.compactMap { $0 as? TextRow }.first)
            #expect(Set(row.blocks.views.map { "\(type(of: $0))" }) == ["Paragraph", "CodeBlock", "TableBlock", "RuleBlock", "ListBlock", "QuoteBlock"])
            for block in row.blocks.views {
                #expect(abs(Double(block.frame.width) - column) < 0.5, "a \(type(of: block)) is \(block.frame.width) pt wide in a \(column) pt column at \(width)")
            }
            let code = try #require(row.blocks.views.compactMap { $0 as? CodeBlock }.first)
            #expect(code.copy.frame.maxX <= code.bounds.width && code.copy.frame.maxX > code.bounds.width - 40, "Copy is at \(code.copy.frame) in a block \(code.bounds.width) wide at \(width)")
        }
        view.stopFollowing()
    }

    /// A reply that is one long list streams into its one list view: the items before the last
    /// are neither shown nor laid out again.
    @Test func aLongListStreamsShowingItsLastItemAlone() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        try desk.append("message", to: Self.five, ["text": "List the berths"])
        var first: ListBlock?
        for index in 1 ... 300 {
            try desk.append("text", to: Self.five, ["text": "- berth \(index) is `B\(index)`\n", "new_paragraph": false])
            #expect(await RunnerTabTests.until { view.conversation.model.last == Int64(6 + index) })
            Self.settle(view)
            let row = try #require(view.rows.live.values.compactMap { $0 as? TextRow }.first)
            let list = try #require(row.blocks.views.last as? ListBlock, "no list at item \(index)")
            first = first ?? list
            #expect(list === first, "the streaming list was made again at item \(index)")
        }
        let list = try #require(first)
        let again = list.items.indices.filter { list.items[$0].layouts != 1 }
        #expect(list.items.count == 300 && again.isEmpty, "items shown and laid out again: \(again.prefix(10)) of \(list.items.count)")
        view.stopFollowing()
    }

    /// A heading, a quote and a list streaming in grow in their one view, set in place.
    @Test(arguments: [("# Ber", "ths of pier four", "four"), ("> Ber", "ths\n> and piers", "piers"), ("- one", "\n- two\n- three", "three")])
    func eachKindStreamsInPlace(_ start: String, _ more: String, _ last: String) throws {
        let stack = BlockStack(MessageBlocks.split(start), ink: try Self.ink)
        _ = stack.fit(400)
        let view = try #require(stack.views.first)
        stack.show(MessageBlocks.split(start + more))
        _ = stack.fit(400)
        #expect(stack.views.count == 1 && stack.views.first === view, "“\(start)” was made again as it streamed")
        #expect(Self.words(in: view).hasSuffix(last) && stack.layouts == 2, "“\(start)” shows \(Self.words(in: view)), laid out \(stack.layouts) times")
    }

    /// A reply whose last block changes kind as it streams shows it as its kind now, the blocks
    /// before it kept: a paragraph that turns out a list, a table after it, a fence that closes,
    /// a dash that becomes a rule.
    @Test func aBlockThatChangesKindMidStreamIsShownAsItsNewKind() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        try desk.append("message", to: Self.five, ["text": "Show the berths"])
        let pieces = ["The berths", "\n\n1.", " one\n2. two", "\n\n| a | b |\n| - | - |\n| 1 | 2 |", "\n\n```swift\nlet x = 1\n", "```\n", "\n\n-", "-", "-"]
        var before: [Fitted] = []
        for (index, piece) in pieces.enumerated() {
            try desk.append("text", to: Self.five, ["text": piece, "new_paragraph": false])
            #expect(await RunnerTabTests.until { view.conversation.model.last == Int64(7 + index) })
            Self.settle(view)
            let row = try #require(view.rows.live.values.compactMap { $0 as? TextRow }.first)
            let blocks = try #require(view.conversation.model.rows.lazy.compactMap { row -> [MessageBlocks.Block]? in
                if case let .text(text) = row.kind { text.blocks.blocks } else { nil }
            }.last)
            #expect(row.blocks.views.map { "\(type(of: $0))" } == blocks.map(Self.kind), "after “\(piece)” the views are \(row.blocks.views.map { type(of: $0) }) for \(blocks)")
            #expect(zip(before.dropLast(), row.blocks.views).allSatisfy { $0 === $1 }, "a block before the last was made again after “\(piece)”")
            before = row.blocks.views
        }
        #expect(before.map { "\(type(of: $0))" } == ["Paragraph", "ListBlock", "TableBlock", "CodeBlock", "RuleBlock"])
        view.stopFollowing()
    }

    /// Scenario 9: a 2,000-line code block streaming in 200 items keeps its one view, its code set
    /// whole once and appended after; Copy gives the code exactly as the reply has it.
    @Test func aLongFenceStreamsIntoOneViewSetOnce() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        try desk.append("message", to: Self.five, ["text": "Print the berths"])
        try desk.append("text", to: Self.five, ["text": "```swift\n", "new_paragraph": false])
        var first: CodeBlock?
        for index in 0 ..< 200 {
            let lines = (0 ..< 10).map { "let berth\(index * 10 + $0) = \(index * 10 + $0)\n" }.joined()
            try desk.append("text", to: Self.five, ["text": lines, "new_paragraph": false])
            #expect(await RunnerTabTests.until { view.conversation.model.last == Int64(8 + index) })
            Self.settle(view)
            let blocks = view.rows.live.values.compactMap { ($0 as? TextRow)?.blocks.views.last as? CodeBlock }
            let code = try #require(blocks.first, "no code block at item \(index)")
            first = first ?? code
            #expect(code === first, "the streaming code block was made again at item \(index)")
        }
        let code = try #require(first)
        #expect(code.typeset == 1, "the code was set whole \(code.typeset) times")
        let streamed = view.conversation.model.rows.lazy.compactMap { row -> String? in
            guard case let .text(text) = row.kind, case let .code(_, code)? = text.blocks.blocks.last else { return nil }
            return code
        }.last
        code.pasteboard = NSPasteboard(name: NSPasteboard.Name("chat-copy-\(UUID())"))
        code.copyCode()
        #expect(code.pasteboard.string(forType: .string) == streamed && streamed?.hasPrefix("let berth0 = 0\n") == true)
        view.stopFollowing()
    }

    /// A fence grows by the bytes that came: an accent streamed onto its last letter is appended,
    /// its code never set again; Copy gives it as it now reads.
    @Test func aFenceGrowsByTheBytesThatCame() throws {
        let code = CodeBlock(language: "swift", text: "let cafe", ink: try Self.ink)
        #expect(code.show(.code(language: "swift", text: "let cafe\u{301} = 1")) && code.typeset == 1, "the code was set whole \(code.typeset) times")
        code.pasteboard = NSPasteboard(name: NSPasteboard.Name("fence-copy-\(UUID())"))
        code.copyCode()
        #expect(code.pasteboard.string(forType: .string) == "let cafe\u{301} = 1")
    }

    /// Invariant 2: a link opens only to http, https or mailto, its address in its tooltip; any
    /// other is its words alone.
    @Test func onlyWebAndMailLinksAreLinks() throws {
        let ink = try Self.ink
        let said = ink.inline("[docs](https://example.com/d) [mail](mailto:dock@example.com) [file](file:///etc/hosts) [app](sail://dock)", .interface(.body), ink: Look.light.text)
        var links: [String] = []
        said.enumerateAttribute(.link, in: NSRange(location: 0, length: said.length)) { value, _, _ in
            if let url = value as? URL { links.append(url.absoluteString) }
        }
        let text = MessageText(said, look: ink.look)
        _ = text.fit(600)
        let layout = try #require(text.layoutManager), container = try #require(text.textContainer)
        let tips = ["docs", "mail", "file", "app"].map { word -> String? in
            let glyphs = layout.glyphRange(forCharacterRange: (said.string as NSString).range(of: word), actualCharacterRange: nil)
            let box = layout.boundingRect(forGlyphRange: glyphs, in: container)
            return text.link(at: NSPoint(x: box.midX + text.textContainerOrigin.x, y: box.midY + text.textContainerOrigin.y))?.words
        }
        #expect(links == ["https://example.com/d", "mailto:dock@example.com"] && tips == links.map(Optional.some) + [nil, nil], "the links' tooltips say \(tips)")
        #expect(said.string == "docs mail file app")
        let loud = try #require(URL(string: "HTTPS://example.com")), script = try #require(URL(string: "javascript:alert(1)"))
        #expect(InlineText.opens(loud) != nil && InlineText.opens(script) == nil)
    }

    /// Inline code sits on a wash around its glyphs and 4 pt of padding each side, a point taller
    /// than its font each way: never a slab the line's height (4a's `code`).
    @Test func inlineCodeIsWashedAroundItsGlyphs() throws {
        let ink = try Self.ink
        for markdown in ["Run `BerthTest` now", "`BerthTest` checks sizes"] {
            let text = MessageText(ink.inline(markdown, .interface(.body), ink: Look.light.text), look: ink.look)
            _ = text.fit(400)
            let layout = try #require(text.layoutManager), container = try #require(text.textContainer), string = text.string as NSString
            let code = string.range(of: "BerthTest"), glyphs = layout.glyphRange(forCharacterRange: code, actualCharacterRange: nil)
            let wash = try #require(InlineCode.washes(in: text).first?.box, "no wash in “\(markdown)”")
            let start = Double(layout.location(forGlyphAt: glyphs.location).x) + Double(layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minX)
            let width = Double(NSAttributedString(string: "BerthTest", attributes: [.font: ink.codeFont]).size().width)
            let font = ink.codeFont, line = TextStyle.body.lineHeight
            #expect(abs(start - Double(wash.minX) - InlineCode.padding) < 0.75 && abs(Double(wash.maxX) - start - width - InlineCode.padding) < 0.75, "“\(markdown)”: the wash \(wash) pads the code at \(start)…\(start + width) unevenly")
            #expect(Double(wash.minX) >= -0.5 && abs(Double(wash.height) - Double(font.ascender - font.descender) - 2) < 0.5 && Double(wash.height) < line - 3, "“\(markdown)”: the wash is \(wash.height) pt tall")
            #expect(text.textStorage?.attribute(.backgroundColor, at: code.location, effectiveRange: nil) == nil)
        }
    }

    /// Invariant 3: reads that come between two display frames are drawn once, at the next one;
    /// out of sight nothing is drawn until the pane shows again; its tab is told of every read.
    @Test func readsAreDrawnOnceAFrameAndOnlyInSight() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        var told = 0
        view.onRead = { _ in told += 1 }
        let before = view.draws
        for _ in 0 ..< 5 {
            view.conversation.onChange()
        }
        #expect(view.draws == before && view.drawPending && told == 5, "five reads drew \(view.draws - before) times, told \(told)")
        #expect(await RunnerTabTests.until { !view.drawPending }, "no display frame drew the reads")
        #expect(view.draws == before + 1)
        view.isHidden = true
        for _ in 0 ..< 3 {
            view.conversation.onChange()
        }
        #expect(view.draws == before + 1 && told == 8, "a pane out of sight drew")
        view.isHidden = false
        #expect(await RunnerTabTests.until { !view.drawPending }, "the pane shown again did not draw what it read")
        #expect(view.draws == before + 2)
    }

    /// Scenario 4: a message sent mid-turn waits in a chip above the composer, not in the
    /// conversation, and moves into the conversation once delivered.
    @Test func aQueuedMessageMovesInOnceDelivered() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        desk.turnOpen(Self.five, true)
        try desk.append("text", to: Self.five)
        #expect(await RunnerTabTests.until { view.conversation.model.turnOpen })
        view.composer.text = "Use too large"
        view.composer.sendPressed()
        #expect(await RunnerTabTests.until { view.composer.chips.count == 1 && !desk.queued(in: Self.five).isEmpty }, "no chip for the queued message")
        #expect(!view.conversation.model.rows.contains { $0.kind == .said("Use too large", attachments: []) })
        for seq in desk.queued(in: Self.five) {
            try desk.append("delivered", to: Self.five, ["message": seq])
        }
        #expect(await RunnerTabTests.until { view.composer.chips.isEmpty && view.conversation.model.rows.contains { $0.kind == .said("Use too large", attachments: []) } })
        view.stopFollowing()
    }

    /// The working dots are the accent in each look, as every wait in the app is drawn, never the
    /// info tone; a change of look repaints them.
    @Test func theWorkingDotsAreTheSpinnersInkInEachLook() throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk, look: .light)
        for look in [Look.light, .dark] {
            view.paint(look)
            let ink = NSColor(Tint(look.accent)).cgColor
            #expect(view.rows.working.dots.allSatisfy { $0.backgroundColor == ink }, "the dots are \(view.rows.working.dots.map(\.backgroundColor)) in \(look.palette.isDark ? "dark" : "light")")
            #expect(!view.rows.working.dots.contains { $0.backgroundColor == NSColor(Tint(look.info)).cgColor })
        }
    }

    /// A chat's working glyph, the tab's and the bar's and a menu's, turns in the accent, as every
    /// wait does. Every other state is the one state mark: needs you the accent in its ring, a
    /// failed chat `error`, an ended one grey; the glyph draws no shape of its own.
    @Test(arguments: [Look.light, .dark])
    func theWorkingGlyphTurnsInTheAccent(_ look: Look) throws {
        let glyph = StateGlyph(side: 9, look: look)
        glyph.mark = .working
        #expect(glyph.ring.arc.strokeColor == NSColor(Tint(look.accent)).cgColor && !glyph.ring.layer.isHidden)
        #expect(StateGlyph.paint(.working, look: look) == nil && glyph.stateMark.paint == nil)
        #expect(StateGlyph.paint(.needsYou, look: look) == .needsYou(look) && StateGlyph.paint(.error, look: look) == .failed(look) && StateGlyph.paint(.ended, look: look) == .ended(look))
        for side in [9.0, 10] {
            let slot = StateGlyph(side: side, look: look)
            slot.mark = .needsYou
            let frame = slot.stateMark.frame
            #expect(slot.stateMark.paint == .needsYou(look) && frame.width == 14 && frame.minX == frame.minX.rounded() && abs(frame.midX - side / 2) <= 0.5, "\(side): \(frame)")
            slot.mark = .error
            #expect(slot.stateMark.frame.size == NSSize(width: 8, height: 8) && slot.subviews == [slot.stateMark] && slot.layer?.sublayers?.contains { $0 is CAShapeLayer && $0 !== slot.ring.layer } != true)
        }
    }

    /// The open call is said once, on the working line with what it acts on (1a); its row waits
    /// until it closes, then shows above.
    @Test func theOpenCallIsSaidOnTheWorkingLineAlone() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        desk.turnOpen(Self.five, true)
        try desk.append("message", to: Self.five, ["text": "Run them"])
        try desk.append("tool", to: Self.five, ["id": "t9", "words": "Run the tests"])
        #expect(await RunnerTabTests.until { view.rows.working.words.stringValue == "Run the tests" && !view.rows.working.isHidden })
        Self.settle(view)
        #expect(view.rows.working.target.stringValue == "./gradlew test" && !view.rows.working.target.isHidden)
        let said = { view.rows.live.values.compactMap { ($0 as? ToolRow)?.line.words.stringValue } }
        #expect(!said().contains("Run the tests"), "the open call is said twice: \(said())")
        let reduced = Motion.shared.reduced
        defer { Motion.shared.reduced = reduced }
        Motion.shared.reduced = false
        view.rows.working.show(try #require(view.conversation.working), now: Date())
        #expect(view.rows.working.dots.allSatisfy { $0.animation(forKey: Motion.pulseKey) != nil }, "the working dots do not pulse")
        Motion.shared.reduced = true
        #expect(view.rows.working.dots.allSatisfy { $0.animation(forKey: Motion.pulseKey) == nil }, "the working dots pulse on under Reduce Motion")
        try desk.append("tool_done", to: Self.five, ["id": "t9"])
        #expect(await RunnerTabTests.until { said().contains("Run the tests") && view.rows.working.words.stringValue == ChatWords.working }, "the closed call's row did not show")
        view.stopFollowing()
    }

    /// Commands as Codex and Antigravity sent them on 5 December, a heredoc, two lines, one line of
    /// 2,000 characters and two `python3 -c` of many lines, their run opened, each keep to their row in both looks: as tall as a one-line command's row, every
    /// part inside it, its words and target one line each, a shell's line around its words not said again, and the rows and the answer under them
    /// where one-line commands leave them; no tooltip on any row (the owner, 7 December: the chevron opens the command whole).
    @Test(arguments: [Look.light, Look.dark]) func aCommandOfManyLinesKeepsToItsRow(look: Look) async throws {
        func drawn(_ calls: [CommandCall]) async throws -> (rows: [ToolRow], frames: [NSRect], answer: NSRect) {
            let desk = try ChatDesk("chat-items"), view = try Self.pane(desk, look: look)
            view.follow()
            defer { view.stopFollowing() }
            for (index, call) in calls.enumerated() {
                try desk.append("tool", to: Self.five, call.fields(id: "c\(index)"))
                try desk.append("tool_done", to: Self.five, ["id": "c\(index)"])
            }
            let last = try desk.append("text", to: Self.five, ["text": "Added my name is chatgpt on a new line in hello.txt."])
            try #require(await RunnerTabTests.until { view.conversation.model.last == last })
            Self.settle(view)
            let run = try #require(view.rows.live.values.compactMap { $0 as? RunRow }.first, "the commands are not one run")
            try ChatCardsTests.click(run, at: NSPoint(x: run.bounds.midX, y: ToolRow.height / 2))
            Self.settle(view)
            let live = view.rows.live.sorted { $0.key < $1.key }.map(\.value)
            let rows = live.compactMap { ($0 as? ToolRow) ?? ($0 as? RunRow)?.first }.suffix(calls.count)
            let answer = try #require(live.last as? TextRow)
            return (Array(rows), rows.map(\.frame), answer.frame)
        }
        let long = try await drawn(CommandCall.all)
        let short = try await drawn(["python hello.py", "ls -l hello.txt", "tail -n 2 hello.txt", "ls", "pwd"].map { CommandCall(words: $0, line: "/bin/bash -lc '\($0)'") })
        #expect(long.rows.map(\.line.words.stringValue) == ["python - <<'PY'…", "set -C…", CommandCall.long.words, "Check image pixel colors", "Read PNG corner pixel color"])
        let targets: [String] = ["", "", "", #"python3 -c "…"#, #"python3 -c "…"#]
        #expect(long.rows.map(\.line.target.stringValue) == targets, "a shell's line around the words is said again")
        #expect(long.rows.allSatisfy(\.opens) && !short.rows.contains(where: \.opens), "a row that cuts its command does not open, or one that shows it whole does")
        let tips = (long.rows + short.rows).flatMap(Self.tips)
        #expect(tips.isEmpty, "a command row says on hover \(tips)")
        #expect(short.rows.allSatisfy { $0.line.target.stringValue.isEmpty }, "a short command's shell line is said")
        #expect(long.rows.allSatisfy { $0.line.words.lineBreakMode == .byTruncatingTail && $0.line.target.lineBreakMode == .byTruncatingTail }, "a line too long for the row is cut with no mark")
        for row in long.rows {
            #expect(Double(row.frame.height) == ToolRow.height, "a row \(row.frame.height) pt tall")
            let chevron = Double(row.bounds.width) - ConversationMeasure.fold.chevron - Look.Space.s
            #expect(row.line.frame == row.bounds)
            let inked = { (part: NSView) in Double(part.frame.maxX) - (part is NSTextField ? NSTextField.labelPadding : 0) }
            #expect(row.line.subviews.allSatisfy { inked($0) <= chevron + 0.5 }, "\(row.line.words.stringValue.prefix(20)): a part runs under the chevron: \(row.line.subviews.map(\.frame))")
            let outside = row.line.subviews.filter { !row.line.bounds.contains($0.frame) }.map(\.frame)
            #expect(outside.isEmpty, "\(row.line.words.stringValue.prefix(20)): parts drawn outside the row at \(outside)")
        }
        #expect(long.frames == short.frames && long.answer == short.answer, "the rows or the answer moved: \(long.frames), \(long.answer) against \(short.frames), \(short.answer)")
    }

    /// A click on a row's line opens it to show its command whole under it, in the box a permission
    /// card shows one in, every line inside the row, and the rows under it keep their distance
    /// from it, overlapping nothing; a second click shuts it and all stand as before. A long path the row cuts with "…" opens
    /// the same way. The box's words are the line's whole target, selectable.
    @Test func aRowThatCutsItsCommandOpensToShowItWhole() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk, size: NSSize(width: 520, height: 900))
        view.follow()
        defer { view.stopFollowing() }
        try desk.append("text", to: Self.five, ["text": "Reading the image's corner."])
        try desk.append("tool", to: Self.five, CommandCall.cornerPixel.fields(id: "c0"))
        try desk.append("tool_done", to: Self.five, ["id": "c0"])
        try desk.append("text", to: Self.five, ["text": "Now the image."])
        try desk.append("tool", to: Self.five, ["id": "c1", "kind": "read", "words": "Read the image", "detail": ["type": "read", "path": CommandCall.imagePath, "clipped": false] as [String: any Sendable]])
        try desk.append("tool_done", to: Self.five, ["id": "c1"])
        let last = try desk.append("text", to: Self.five, ["text": "The image has a solid royal blue background."])
        try #require(await RunnerTabTests.until { view.conversation.model.last == last })
        Self.settle(view)
        func rows() -> [ToolRow] {
            view.rows.live.sorted { $0.key < $1.key }.compactMap { $0.value as? ToolRow }.suffix(2)
        }
        func answer() throws -> NSRect {
            try #require(view.rows.live.sorted { $0.key < $1.key }.last?.value as? TextRow).frame
        }
        let (command, path) = (try #require(rows().first, "no tool rows in \(view.rows.live.keys.sorted())"), try #require(rows().last))
        #expect(command.opens && path.opens && path.line.target.stringValue == CommandCall.imagePath && Double(path.line.target.fittingSize.width) > Double(path.line.target.frame.width), "the path is not cut: \(path.line.target.frame)")
        func gaps() throws -> [Double] {
            [Double(path.frame.minY - command.frame.maxY), Double(try answer().minY - path.frame.maxY)]
        }
        let before = (gaps: try gaps(), command: command.frame, path: path.frame, answer: try answer())
        let line = NSPoint(x: command.bounds.midX, y: ToolRow.height / 2)
        #expect(command.hitTest(command.convert(line, to: command.superview)) === command, "the line does not take the click")
        try ChatCardsTests.click(command, at: line)
        Self.settle(view)
        let box = try #require(command.detail, "the click did not open the row")
        let grew = Double(command.frame.height) - ToolRow.height
        #expect(box.text.string == CommandCall.cornerPixel.line && box.text.isSelectable)
        #expect(command.bounds.contains(box.frame) && box.frame.minY >= ToolRow.height && grew > 20 * Double(TextStyle.small.size), "the box at \(box.frame) in a row \(command.frame.height) tall")
        let apart = try gaps()
        #expect(apart == before.gaps, "the rows under stand \(apart) from it, were \(before.gaps)")
        try ChatCardsTests.click(command, at: line)
        Self.settle(view)
        let shut = try answer()
        #expect(command.detail == nil && command.frame == before.command && path.frame == before.path && shut == before.answer)
        try ChatCardsTests.click(path, at: NSPoint(x: path.bounds.midX, y: ToolRow.height / 2))
        Self.settle(view)
        #expect(path.detail?.text.string == CommandCall.imagePath)
    }

    /// A call with no target whose words span lines shows their first, says nothing on hover, and
    /// opens to show them.
    @Test func wordsOfManyLinesWithNoTargetOpenToShowThemWhole() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        defer { view.stopFollowing() }
        let bare: [String: any Sendable] = ["type": "command", "background": false, "clipped": false]
        try desk.append("text", to: Self.five, ["text": "Emptying hello.txt."])
        try desk.append("tool", to: Self.five, ["id": "c0", "kind": "command", "words": CommandCall.twoLines.words, "detail": bare])
        let last = try desk.append("tool_done", to: Self.five, ["id": "c0"])
        try #require(await RunnerTabTests.until { view.conversation.model.last == last })
        Self.settle(view)
        let row = try #require(view.rows.live.values.compactMap { $0 as? ToolRow }.first { $0.line.words.stringValue == "set -C…" }, "no row says set -C…")
        #expect(row.line.target.stringValue.isEmpty && Self.tips(in: row).isEmpty && row.opens)
        try ChatCardsTests.click(row, at: NSPoint(x: row.bounds.midX, y: ToolRow.height / 2))
        Self.settle(view)
        #expect(row.detail?.text.string == CommandCall.twoLines.words)
    }

    /// What `view` and the views inside it say on hover.
    static func tips(in view: NSView) -> [String] {
        (view.tip.map { [$0] } ?? []) + view.subviews.flatMap(tips)
    }

    /// Every label's words in `view` and the views inside it.
    static func labels(in view: NSView) -> [String] {
        ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(labels)
    }

    /// The three commands Codex ran on 6 December, nothing said between them, are one line in both
    /// looks: "Ran 3 commands", a tool row tall, shut, no command or shell line said, the answer a
    /// row's gap under it. A click on the line opens it: the three rows at the tool rows' pitch
    /// under it, each opening on its own, nothing said on hover; a second click folds them, the
    /// line and the answer where they were, and the composer never moves.
    @Test(arguments: [Look.light, Look.dark]) func aRunOfStepsIsOneLineThatOpensToItsRows(look: Look) async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk, look: look)
        view.follow()
        defer { view.stopFollowing() }
        let sed = CommandCall(words: "sed -i '$d' hello.txt && tail -2 hello.txt", line: #"/bin/bash -lc "sed -i '\$d' hello.txt && tail -2 hello.txt""#)
        try desk.append("message", to: Self.five, ["text": "update the file to add my name is chatgpt"])
        for (index, call) in [CommandCall.appended, .heredoc, sed].enumerated() {
            try desk.append("tool", to: Self.five, call.fields(id: "c\(index)"))
            try desk.append("tool_done", to: Self.five, ["id": "c\(index)"])
        }
        let last = try desk.append("text", to: Self.five, ["text": "Added my name is chatgpt on a new line in hello.txt."])
        try #require(await RunnerTabTests.until { view.conversation.model.last == last })
        Self.settle(view)
        func run() throws -> RunRow {
            try #require(view.rows.live.values.compactMap { $0 as? RunRow }.last, "no run among \(view.rows.live.values.map { type(of: $0) })")
        }
        func answer() throws -> NSRect {
            try #require(view.rows.live.sorted { $0.key < $1.key }.last?.value as? TextRow).frame
        }
        func click(_ row: NSView) throws {
            try ChatCardsTests.click(row, at: NSPoint(x: row.bounds.midX, y: ToolRow.height / 2))
            Self.settle(view)
        }
        let shut = (run: try run().frame, answer: try answer(), composer: view.composer.frame)
        let folded = try run()
        #expect(folded.line.words.stringValue == "Ran 3 commands")
        #expect(folded.line.chevron == false && folded.first == nil)
        #expect(Double(shut.run.height) == ToolRow.height)
        #expect(!view.rows.live.values.contains { $0 is ToolRow }, "a step of the run shut is drawn")
        #expect(!Self.labels(in: view.rows.document).contains { $0.contains("/bin/bash") || $0.contains("printf") }, "a command is said in the shut run: \(Self.labels(in: view.rows.document))")
        #expect(Double(shut.answer.minY - shut.run.maxY) == ConversationMeasure.gap)
        try click(try run())
        let opened = try run(), first = try #require(opened.first, "the click did not open the run")
        let rows = [first] + view.rows.live.sorted { $0.key < $1.key }.compactMap { $0.value as? ToolRow }.suffix(2)
        let said: [String] = [CommandCall.appended.words, "python - <<'PY'…", sed.words]
        #expect(rows.map(\.line.words.stringValue) == said)
        #expect(rows.allSatisfy { $0.line.target.stringValue.isEmpty })
        #expect(opened.line.chevron == true && opened.line.words.stringValue == "Ran 3 commands")
        #expect(Self.tips(in: folded).isEmpty && Self.tips(in: opened).isEmpty, "the run's line or a step says on hover \(Self.tips(in: opened))")
        let pitch: Double = ToolRow.height + ConversationMeasure.listedGap
        #expect(Double(first.frame.minY) == pitch && opened.bounds.contains(first.frame))
        let tops = [Double(opened.convert(first.frame, to: view.rows.document).minY)] + rows.dropFirst().map { Double($0.frame.minY) }
        #expect(zip(tops, tops.dropFirst()).allSatisfy { $1 - $0 == pitch }, "the steps are not at the tool rows' pitch: \(tops)")
        let under = try answer()
        #expect(Double(under.minY - rows[2].frame.maxY) == ConversationMeasure.gap)
        #expect(view.composer.frame == shut.composer)
        try click(rows[1])
        #expect(rows[1].detail?.text.string == CommandCall.heredoc.words, "a step of the open run does not open on its own")
        try click(rows[1])
        #expect(rows[1].detail == nil)
        try click(try run())
        let refolded = try run(), below = try answer()
        #expect(refolded.first == nil && refolded.frame == shut.run, "the run folded elsewhere")
        #expect(below == shut.answer && view.composer.frame == shut.composer)
        #expect(!view.rows.live.values.contains { $0 is ToolRow })
    }

    /// Codex's turn of 6 December, ended 39 s after the message: what it did before its answer,
    /// its first words and a run of three commands, is one line in both looks, "Worked for 39 s, 3 steps", a
    /// tool row tall, no icon, its words at its start, shut, the answer a row's gap under it. A click opens it: its first
    /// words under the line, the run under them still "Ran 3 commands"; a second click folds them,
    /// the line and the answer where they were, and the composer never moves.
    @Test(arguments: [Look.light, Look.dark]) func anEndedTurnsWorkIsOneLineThatOpensToItsRows(look: Look) async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk, look: look)
        view.follow()
        defer { view.stopFollowing() }
        try desk.append("message", to: Self.five, ["text": "update the file to add my name is chatgpt", "at": "2026-12-06T20:00:00.000Z"])
        try desk.append("text", to: Self.five, ["text": "I'll add that line to hello.txt."])
        for (index, call) in [CommandCall.appended, .heredoc, .twoLines].enumerated() {
            try desk.append("tool", to: Self.five, call.fields(id: "c\(index)"))
            try desk.append("tool_done", to: Self.five, ["id": "c\(index)"])
        }
        try desk.append("text", to: Self.five, ["text": "Added my name is chatgpt on a new line in hello.txt."])
        let last = try desk.append("turn_ended", to: Self.five, ["at": "2026-12-06T20:00:39.400Z", "duration_ms": 0])
        try #require(await RunnerTabTests.until { view.conversation.model.last == last })
        Self.settle(view)
        func worked() throws -> WorkedRow {
            try #require(view.rows.live.sorted { $0.key < $1.key }.compactMap { $0.value as? WorkedRow }.last, "no line among \(view.rows.live.values.map { type(of: $0) })")
        }
        func answer() throws -> TextRow {
            try #require(view.rows.live.sorted { $0.key < $1.key }.last?.value as? TextRow)
        }
        func click(_ row: NSView) throws {
            try ChatCardsTests.click(row, at: NSPoint(x: row.bounds.midX, y: ToolRow.height / 2))
            Self.settle(view)
        }
        func words(_ row: TextRow) -> String {
            row.blocks.views.compactMap { ($0 as? Paragraph)?.text.string }.joined()
        }
        let shut = (line: try worked().frame, answer: try answer().frame, composer: view.composer.frame)
        let folded = try worked()
        #expect(folded.line.words.stringValue == "Worked for 39 s, 3 steps" && folded.line.chevron == false && folded.first == nil)
        #expect(Double(folded.line.words.frame.minX) + NSTextField.labelPadding == 0, "the line's words stand off its start, where no icon is")
        #expect(Double(shut.line.height) == ToolRow.height && Double(shut.answer.minY - shut.line.maxY) == ConversationMeasure.gap)
        #expect(words(try answer()) == "Added my name is chatgpt on a new line in hello.txt.")
        #expect(!view.rows.live.values.contains { $0 is RunRow || $0 is ToolRow }, "a step of the shut turn is drawn")
        #expect(view.rows.live.values.compactMap { $0 as? TextRow }.map(words) == ["Added my name is chatgpt on a new line in hello.txt."], "the turn's first words are in sight")
        try click(try worked())
        let opened = try worked(), first = try #require(opened.first as? TextRow, "the click did not open the turn's work")
        #expect(opened.line.chevron == true && words(first) == "I'll add that line to hello.txt.")
        let run = try #require(view.rows.live.values.compactMap { $0 as? RunRow }.last, "the run is not under the line")
        #expect(run.line.words.stringValue == "Ran 3 commands" && run.first == nil && run.frame.minY > opened.frame.maxY)
        #expect(try answer().frame.minY > run.frame.maxY && view.composer.frame == shut.composer)
        try click(try worked())
        let refolded = try worked()
        #expect(refolded.first == nil && refolded.frame == shut.line, "the line folded elsewhere")
        #expect(try answer().frame == shut.answer && view.composer.frame == shut.composer)
        #expect(!view.rows.live.values.contains { $0 is RunRow || $0 is ToolRow })
    }

    /// A run opened at the foot of a chat taller than its pane keeps its last step in sight, clear
    /// of Jump to Latest, as an opened row keeps its foot; it stays where it was otherwise.
    @Test func aRunOpenedAtTheChatsFootKeepsItsLastStepInSight() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk, size: NSSize(width: 520, height: 420))
        view.follow()
        defer { view.stopFollowing() }
        for index in 1 ... 20 {
            try desk.append("message", to: Self.five, ["text": "Message \(index) of a chat taller than its pane."])
        }
        for index in 0 ..< 6 {
            try desk.append("tool", to: Self.five, ["id": "c\(index)", "words": "Run step \(index)"])
            try desk.append("tool_done", to: Self.five, ["id": "c\(index)"])
        }
        let last = try desk.append("message", to: Self.five, ["text": "And then?"])
        try #require(await RunnerTabTests.until { view.conversation.model.last == last })
        Self.settle(view)
        let run = try #require(view.rows.live.values.compactMap { $0 as? RunRow }.last)
        try ChatCardsTests.click(run, at: NSPoint(x: run.bounds.midX, y: ToolRow.height / 2))
        Self.settle(view)
        let step = try #require(view.rows.live.values.compactMap { $0 as? ToolRow }.first { $0.line.words.stringValue == "Run step 5" }, "the run's last step is not drawn")
        let shown = view.rows.scroll.contentView.bounds
        #expect(Double(step.frame.maxY) <= Double(shown.maxY) - ButtonSize.small.height, "the last step's foot at \(step.frame.maxY), what is shown ends at \(shown.maxY)")
    }

    /// A turn's work opened at the foot of a chat taller than its pane keeps its last row in sight,
    /// clear of Jump to Latest, as a run opened there does.
    @Test func aTurnsWorkOpenedAtTheChatsFootKeepsItsLastRowInSight() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk, size: NSSize(width: 520, height: 420))
        view.follow()
        defer { view.stopFollowing() }
        for index in 1 ... 20 {
            try desk.append("message", to: Self.five, ["text": "Message \(index) of a chat taller than its pane."])
        }
        for index in 0 ..< 6 {
            try desk.append("tool", to: Self.five, ["id": "c\(index)", "words": "Run step \(index)"])
            try desk.append("tool_done", to: Self.five, ["id": "c\(index)"])
            try desk.append("text", to: Self.five, ["text": "Step \(index) is done."])
        }
        try desk.append("text", to: Self.five, ["text": "All six steps are done."])
        let last = try desk.append("turn_ended", to: Self.five)
        try #require(await RunnerTabTests.until { view.conversation.model.last == last })
        Self.settle(view)
        let worked = try #require(view.rows.live.sorted { $0.key < $1.key }.compactMap { $0.value as? WorkedRow }.last)
        try ChatCardsTests.click(worked, at: NSPoint(x: worked.bounds.midX, y: ToolRow.height / 2))
        Self.settle(view)
        let step = try #require(view.rows.live.values.compactMap { $0 as? ToolRow }.first { $0.line.words.stringValue == "Run step 5" }, "the turn's last step is not drawn")
        let shown = view.rows.scroll.contentView.bounds
        #expect(Double(step.frame.maxY) <= Double(shown.maxY) - ButtonSize.small.height, "the last step's foot at \(step.frame.maxY), what is shown ends at \(shown.maxY)")
    }

    /// A step still running beside the open one the working line says is said live on its run's
    /// line, with what it acts on and that it is running; once all came back, the run is counted.
    @Test func aStepStillRunningIsSaidLiveOnItsRunsLine() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        defer { view.stopFollowing() }
        try desk.append("message", to: Self.five, ["text": "Run them all"])
        for step in ["a", "b", "c"] {
            try desk.append("tool", to: Self.five, ["id": step, "words": "Run \(step)"])
        }
        try desk.append("tool_done", to: Self.five, ["id": "a"])
        #expect(await RunnerTabTests.until { view.rows.working.words.stringValue == "Run c" })
        Self.settle(view)
        let live = try #require(view.rows.live.values.compactMap { $0 as? RunRow }.last)
        #expect(live.line.words.stringValue == "Run b" && live.line.target.stringValue == "./gradlew test")
        #expect(live.line.meta.stringValue == ChatWords.running)
        try desk.append("tool_done", to: Self.five, ["id": "b"])
        let last = try desk.append("tool_done", to: Self.five, ["id": "c"])
        try #require(await RunnerTabTests.until { view.conversation.model.last == last })
        Self.settle(view)
        let counted = try #require(view.rows.live.values.compactMap { $0 as? RunRow }.last)
        #expect(counted.line.words.stringValue == "Ran 3 commands")
        #expect(counted.line.meta.stringValue.isEmpty && counted.line.target.stringValue.isEmpty)
    }

    /// Antigravity's edit of 6 December: its permission asks on its card while open, the call's
    /// row above it saying no answer; allowed, it is a mark on the call's row, "File hello.md",
    /// the file, then "Allowed", in both looks, and no line of its own.
    @Test(arguments: [Look.light, Look.dark]) func anAnsweredPermissionIsAMarkOnItsCallsRow(look: Look) async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk, look: look)
        view.conversation.person = { "dana" }
        view.follow()
        defer { view.stopFollowing() }
        let path = "/home/dev/workspace/hello.md"
        let detail: [String: any Sendable] = ["type": "edit", "changes": [["kind": "change", "path": path, "after": "my name is gemini", "everywhere": false, "clipped": false] as [String: any Sendable]]]
        try desk.append("message", to: Self.five, ["text": "add my name to hello.md"])
        try desk.append("tool", to: Self.five, ["id": "e0", "kind": "edit", "words": "File hello.md", "detail": detail])
        let asked = try desk.append("permission", to: Self.five, ["id": "p0", "call": "e0", "kind": "edit", "words": "File hello.md", "detail": detail, "always": [[String: any Sendable]]()])
        try #require(await RunnerTabTests.until { view.conversation.model.last == asked })
        Self.settle(view)
        func edit() throws -> ToolRow {
            try #require(view.rows.live.values.compactMap { $0 as? ToolRow }.first { $0.line.words.stringValue == "File hello.md" })
        }
        let asking = try edit()
        #expect(asking.line.target.stringValue == path && asking.line.meta.stringValue.isEmpty)
        #expect(ChatCardsTests.cards(view).count == 1)
        let card = try #require(ChatCardsTests.cards(view).first)
        card.pressed(try #require(card.foot.buttons.first { $0.title == ChatWords.allow }))
        try #require(await RunnerTabTests.until { view.conversation.model.request("p0")?.closed != nil })
        let done = try desk.append("tool_done", to: Self.five, ["id": "e0"])
        try #require(await RunnerTabTests.until { view.conversation.model.last == done })
        Self.settle(view)
        let allowed = try edit()
        #expect(allowed.line.meta.stringValue == "Allowed" && allowed.line.target.stringValue == path)
        #expect(ChatCardsTests.cards(view).isEmpty)
        #expect(ChatCardsTests.lines(view).allSatisfy { !$0.hasPrefix("File hello.md") }, "the answer has a line of its own: \(ChatCardsTests.lines(view))")
    }

    /// The bar says a chat's place and state as one phrase (1a): the line's ink 16 pt in, the
    /// state's glyph 10 pt after the ink of where it runs, its word's ink 6 pt after the glyph, in
    /// both directions and for a word whose first letter is round ("Working") or straight
    /// ("Error"), the word within half a point and the bitmap's one pixel (a W's thin tip is
    /// found a pixel before its outline starts: measured 0.28 pt); short of room, where it runs gives way and the state stays whole, clear of Files
    /// and ⋯, and only then does its tooltip say the line whole.
    @Test(arguments: [1276.0, 420.0, 300.0])
    func theBarSaysAChatsStateAfterWhereItRuns(_ width: Double) async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk, size: NSSize(width: width, height: 600))
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        for type in ["message", "failed", "turn_ended"] {
            try desk.append(type, to: Self.five)
        }
        #expect(await RunnerTabTests.until { view.conversation.model.state == .error })
        Self.settle(view)
        let error = view.barWords, working = BarWords(place: error.place, state: "Working", mark: .working)
        #expect(error.state == "Error" && error.mark == .error, "the failed turn says \(error)")
        for (words, direction) in [(error, NSUserInterfaceLayoutDirection.leftToRight), (error, .rightToLeft), (working, .leftToRight), (working, .rightToLeft)] {
            let rtl = direction == .rightToLeft, said = "\(words.state ?? "") at \(width) \(rtl ? "right to left" : "left to right")"
            let bar = try Self.bar(words, width: width, direction: direction)
            #expect(!bar.state.isHidden && !bar.glyph.isHidden, "no state: \(said)")
            let files = bar.files.alignmentRect(forFrame: bar.files.frame)
            #expect(bar.state.frame.width == bar.state.fittingSize.width && (rtl ? bar.state.frame.minX >= files.maxX : bar.state.frame.maxX <= files.minX), "the state is cut or under Files: \(said): \(bar.state.frame)")
            try #require(!bar.place.isHidden, "no words before the state: \(said)")
            let before = try #require(try Self.ink(in: bar, bar.place.frame), "no ink before the state: \(said)")
            let word = try #require(try Self.ink(in: bar, bar.state.frame), "no state's word: \(said)")
            let glyph = bar.glyph.frame
            let lineIn = rtl ? width - before.upperBound : before.lowerBound
            let glyphGap = rtl ? before.lowerBound - Double(glyph.maxX) : Double(glyph.minX) - before.upperBound
            let wordGap = rtl ? Double(glyph.minX) - word.upperBound : word.lowerBound - Double(glyph.maxX)
            #expect(abs(lineIn - WorkbenchBar.leading) <= 0.5, "the line's ink starts \(lineIn) pt in: \(said)")
            #expect(abs(glyphGap - 10) <= 0.5, "the glyph is \(glyphGap) pt after the words before it: \(said)")
            #expect(abs(wordGap - 6) <= 0.75, "the state's word is \(wordGap) pt after its glyph: \(said)")
            if width > 1000 { #expect(bar.place.frame.width == bar.place.fittingSize.width && (rtl ? Double(glyph.maxX) > width / 2 : Double(glyph.minX) < width / 2)) }
            let cut = Double(bar.place.fittingSize.width) > Double(bar.place.frame.width) + 0.5
            #expect(bar.place.toolTip == nil && bar.place.tip == bar.place.stringValue && bar.place.tooltip?.shows == cut, "cut \(cut), the line's tooltip shows \(bar.place.tooltip?.shows == true): \(said)")
            #expect(width > 1000 ? !cut : width < 400 ? cut : true, "the line is cut \(cut): \(said)")
        }
        view.stopFollowing()
    }

    /// With no room for the line, the state's glyph stands where the line would have started.
    @Test func withTheLineGoneTheStateStartsWhereItWould() throws {
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let bar = try Self.bar(BarWords(place: "dock · harbor", state: "Working", mark: .working), width: 150, direction: direction)
            let glyph = bar.glyph.frame, rtl = direction == .rightToLeft
            #expect(bar.place.isHidden && !bar.glyph.isHidden, "\(direction): the line did not give way at 150 pt: \(bar.place.frame)")
            #expect(abs((rtl ? 150 - Double(glyph.maxX) : Double(glyph.minX)) - WorkbenchBar.leading) <= 0.5, "\(direction): the glyph stands at \(glyph), not \(WorkbenchBar.leading) pt in")
        }
    }

    /// While the files panel shows, the bar's trailing 236 pt over it are its header: the bar's own
    /// colour, never the panel's surface, its separator up the bar's full height, the root's path's ink 15 pt past it and
    /// at least 12 pt before Up One Level, cut in its middle with a tooltip when it is long, Up One
    /// Level, Files and ⋯ at its end, Up Files' gap before it; the line is cut 12 pt before it.
    /// Closed, the line runs to Files and Up is not there. Each tooltip says its words whole only
    /// while they are cut.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theBarHeadsTheFilesPanelUnderIt(_ name: String, _ look: Look) throws {
        let short = try Self.bar(BarWords(place: "dock · harbor"), width: 900, look: look)
        #expect(short.place.toolTip == nil && short.place.tip == "dock · harbor" && short.place.tooltip?.shows != true, "\(name): the whole line's tooltip shows")
        let long = String(repeating: "Claude Code · dock · harbor · started 10:14 AM · ", count: 6)
        let bar = try Self.bar(BarWords(place: long), width: 900, look: look)
        #expect(bar.root.isHidden && bar.up.isHidden && bar.place.frame.maxX <= bar.files.alignmentRect(forFrame: bar.files.frame).minX - 10 + 0.5, "\(name) closed: the line \(bar.place.frame), Files \(bar.files.frame)")
        #expect(bar.place.toolTip == nil && bar.place.tip == long && bar.place.tooltip?.shows == true, "\(name): the cut line's tooltip does not show")
        bar.folder = "~/workspace"
        bar.panel = FilesPanel.width.standard
        bar.layoutSubtreeIfNeeded()
        let segment = 900 - FilesPanel.width.standard, files = bar.files.alignmentRect(forFrame: bar.files.frame), more = bar.more.alignmentRect(forFrame: bar.more.frame)
        let up = bar.up.alignmentRect(forFrame: bar.up.frame)
        #expect(!bar.up.isHidden && abs(Double(files.minX - up.maxX) - WorkbenchBar.filesGap.open) <= 0.5 && Double(up.minX) > Double(bar.root.frame.maxX), "\(name): Up \(up) is not Files' gap before Files \(files)")
        let folder = try #require(try Self.ink(in: bar, bar.root.frame), "\(name): the folder's name draws no ink")
        #expect(!bar.root.isHidden && abs(folder.lowerBound - segment - 15) <= 0.5, "\(name): the folder's name's ink starts \(folder.lowerBound - segment) pt past the separator")
        #expect(bar.root.tooltip?.shows != true && bar.root.tip == "~/workspace", "\(name): the whole folder's name has a tooltip")
        #expect(Double(files.minX) > Double(bar.root.frame.maxX) && Double(more.maxX) <= 900 - 12 + 0.5 && Double(files.minX) > segment, "\(name): Files \(files) and ⋯ \(more) are not in the panel's header")
        #expect(Double(bar.place.frame.maxX) <= segment - 12 + 0.5 && bar.place.frame.width < bar.place.fittingSize.width, "\(name): the line \(bar.place.frame) is not cut before the panel's header")
        let bitmap = try #require(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
        bar.cacheDisplay(in: bar.bounds, to: bitmap)
        let scale = Double(bitmap.pixelsWide) / 900
        func colour(_ x: Double, _ y: Double) -> NSColor? { bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) }
        func near(_ drawn: NSColor?, _ wanted: NSColor, within: Double = 0.06) -> Bool {
            guard let drawn, let wanted = wanted.usingColorSpace(.sRGB) else { return false }
            return abs(drawn.redComponent - wanted.redComponent) + abs(drawn.greenComponent - wanted.greenComponent) + abs(drawn.blueComponent - wanted.blueComponent) < within
        }
        let header = colour(segment + 4, 6), line = colour(segment - 4, 6)
        #expect(near(header, NSColor(look.canvas), within: 0.02) && near(line, NSColor(look.canvas), within: 0.02),
                "\(name): the bar is \(String(describing: line)) and the panel's header \(String(describing: header)), not both the bar's \(look.canvas)")
        for y in [2.0, WorkbenchBar.height / 2, WorkbenchBar.height - 4] {
            #expect(!near(colour(segment, y), NSColor(Tint(look.surface))) && !near(colour(segment, y), NSColor(look.canvas)), "\(name): no separator at \(segment), \(y)")
        }
        bar.folder = "~/workspace/" + String(repeating: "a-long-folder-name/", count: 4)
        bar.layoutSubtreeIfNeeded()
        let cutFolder = try #require(try Self.ink(in: bar, bar.root.frame), "\(name): the cut folder's name draws no ink")
        #expect(bar.root.frame.width < bar.root.fittingSize.width && bar.root.tooltip?.shows == true && bar.root.tip == bar.folder, "\(name): the cut folder's name has no tooltip")
        let room = Double(up.minX) - (Double(bar.root.frame.maxX) - NSTextField.labelPadding)
        #expect(abs(room - 12) <= 1.5 && Double(up.minX) - cutFolder.upperBound >= 12 - 0.5, "\(name): the cut root's path has room to \(room) pt before Up, and ends \(Double(up.minX) - cutFolder.upperBound) pt before it")
        #expect(bar.root.lineBreakMode == .byTruncatingMiddle, "\(name): the root's path is not cut in its middle")
    }

    /// A new chat's workspace on the bar is cut at its end where the room is short, and only then
    /// has a tooltip, saying it whole.
    @Test func aCutWorkspaceNameHasItsTooltipAndAWholeOneNone() throws {
        let long = "the-longest-workspace-name-in-the-harbor"
        let room = Double(ShellApp.leastFrame.width) - Rail.width
        let cut = try Self.bar(BarWords(place: "harbor · Claude Code", workspace: long), width: room)
        #expect(cut.workspace.isCut && cut.workspace.tooltip?.shows == true && cut.workspace.tip == long, "the cut name: cut \(cut.workspace.isCut), tooltip \(cut.workspace.tooltip?.shows == true) “\(cut.workspace.tip ?? "")”")
        let whole = try Self.bar(BarWords(place: "harbor · Claude Code", workspace: "dock"), width: room)
        #expect(!whole.workspace.isCut && whole.workspace.tooltip?.shows != true, "the whole name: cut \(whole.workspace.isCut), tooltip \(whole.workspace.tooltip?.shows == true)")
    }

    /// A bar `width` wide saying `words`, laid out in `direction`.
    static func bar(_ words: BarWords, width: Double, look: Look = .light, direction: NSUserInterfaceLayoutDirection = .leftToRight) throws -> WorkbenchBar {
        let bar = WorkbenchBar(ink: ChatInk(look: look, mono: try LabelFont(directory: LookTests.fonts)))
        bar.frame = NSRect(x: 0, y: 0, width: width, height: WorkbenchBar.height)
        bar.userInterfaceLayoutDirection = direction
        bar.show(words)
        bar.layoutSubtreeIfNeeded()
        return bar
    }

    /// The composer at rest is 100 pt with its 40 pt field; its placeholder's words start where
    /// typed words do and sit on their baseline. Its box is the owner's of 1 Dec in both looks, at
    /// 1x and 2x, focused or not: 16 pt corners, a neutral hairline, no accent edge and no halo.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theComposerRestsAtItsHeightInANeutralBox(_ name: String, _ look: Look) throws {
        let desk = try ChatDesk(), view = try Self.pane(desk, chat: nil, look: look)
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        Self.settle(view)
        let composer = view.composer
        #expect(composer.box.frame.height == 98 && composer.fieldScroll.frame.height == 40, "\(name): at rest the box is \(composer.box.frame.height) pt, the field \(composer.fieldScroll.frame.height)")
        func inkStart() throws -> (x: Int, y: Int) {
            composer.layoutSubtreeIfNeeded()
            let bitmap = try #require(composer.bitmapImageRepForCachingDisplay(in: composer.bounds))
            composer.cacheDisplay(in: composer.bounds, to: bitmap)
            let scale = Double(bitmap.pixelsWide) / Double(composer.bounds.width), band = composer.convert(composer.fieldScroll.frame, from: composer.box)
            let rows = Int(Double(band.minY) * scale) ..< Int((Double(band.minY) + ComposerView.lineHeight) * scale)
            let ground = bitmap.colorAt(x: Int((Double(band.minX) - 6) * scale), y: rows.lowerBound)?.usingColorSpace(.sRGB)
            var first = (x: -1, y: -1)
            for x in Int((Double(band.minX) - 6) * scale) ..< Int(Double(band.midX) * scale) {
                for y in rows {
                    guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), let ground else { continue }
                    guard abs(pixel.redComponent - ground.redComponent) + abs(pixel.greenComponent - ground.greenComponent) + abs(pixel.blueComponent - ground.blueComponent) > 0.3 else { continue }
                    if first.x < 0 { first.x = x }
                    if first.y < 0 || y < first.y { first.y = y }
                }
            }
            return first
        }
        let hinted = try inkStart()
        composer.text = "Ask Claude Code to change, explain or build something in harbor"
        let typed = try inkStart()
        #expect(hinted.x >= 0 && abs(hinted.x - typed.x) <= 1, "\(name): the placeholder starts at \(hinted.x) px, typed words at \(typed.x)")
        #expect(hinted.y >= 0 && abs(hinted.y - typed.y) <= 1, "\(name): the placeholder's words top at \(hinted.y) px, typed words at \(typed.y): not one baseline")
        composer.text = ""
        func outside() throws -> NSColor? {
            composer.layoutSubtreeIfNeeded()
            let bitmap = try #require(composer.bitmapImageRepForCachingDisplay(in: composer.bounds))
            composer.cacheDisplay(in: composer.bounds, to: bitmap)
            let scale = Double(bitmap.pixelsWide) / Double(composer.bounds.width), box = composer.box.frame
            return bitmap.colorAt(x: Int((Double(box.minX) - 1.5) * scale), y: Int(Double(box.midY) * scale))?.usingColorSpace(.sRGB)
        }
        for focused in [false, true] {
            window.makeFirstResponder(focused ? composer.field : nil)
            let beside = try outside()
            #expect((beside?.alphaComponent ?? 0) < 0.1 || (beside?.redComponent ?? 0) - (beside?.blueComponent ?? 0) < 0.1, "\(name) focused \(focused): a halo outside the composer: \(String(describing: beside))")
            #expect(composer.box.layer?.borderColor == NSColor(FieldPaint.quiet(look: look)).cgColor && FieldPaint.quiet(look: look) == look.separatorStrong && composer.box.layer?.cornerRadius == CGFloat(Look.Corner.panel) && Look.Corner.panel == 10, "\(name) focused \(focused): the box's edge or corners are not the neutral hairline's at 10 pt")
            let layer = try #require(composer.box.layer), size = composer.box.bounds.size
            for scale in [1.0, 2.0] {
                let drawn = try JoinedTabTests.Drawn(layer, size: size, shift: 0, scale: scale, ground: look.canvas, row: look.canvas)
                // Halfway along the diagonal from the box's corner to its arc: the page, where a square corner would be the box.
                let into = Look.Corner.panel * (1 - 0.5.squareRoot()) / 2
                let edge = drawn.at(Double(size.width) / 2, 0.25), corner = drawn.at(into, into)
                let channels = [Int(edge.red), Int(edge.green), Int(edge.blue)]
                #expect((channels.max() ?? 0) - (channels.min() ?? 0) <= 10 && edge != look.surface, "\(name) focused \(focused) at \(scale)x: the box's edge is \(edge), not a neutral hairline")
                #expect(Self.apart(corner, look.canvas) < Self.apart(corner, look.surface), "\(name) focused \(focused) at \(scale)x: \(into) pt into the corner is \(corner), the box's, not the page's: its corners are not 10 pt round")
            }
        }
    }

    /// `view` drawn by AppKit at `scale`, on nothing.
    static func drawn(_ view: NSView, scale: Double) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale), pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    /// The middle of `button`'s glyph is its label's ink, and 1 pt inside the glyph's box is not:
    /// a filled glyph, where an outline leaves its middle as its edge does.
    static func fillsItsMiddle(_ button: SailButton, scale: Double) throws -> Bool {
        let bitmap = try drawn(button, scale: scale), mark = try #require(button.arrangement().mark)
        let row = Int(Double(mark.midY) * scale)
        let middle = channels(bitmap.colorAt(x: Int(Double(mark.midX) * scale), y: row)), side = channels(bitmap.colorAt(x: Int((Double(mark.minX) + 1) * scale), y: row))
        let inked = zip(middle, channels(NSColor(button.paint.label))).allSatisfy { abs($0 - $1) < 0.1 }
        return inked && distance(middle, side) > 0.3
    }

    /// How far apart two colours' channels are, summed.
    static func distance(_ one: [Double], _ other: [Double]) -> Double {
        zip(one, other).map { abs($0 - $1) }.reduce(0, +)
    }

    /// `colour`'s sRGB red, green, blue and alpha; none, clear.
    static func channels(_ colour: NSColor?) -> [Double] {
        guard let colour = colour?.usingColorSpace(.sRGB) else { return [0, 0, 0, 0] }
        return [Double(colour.redComponent), Double(colour.greenComponent), Double(colour.blueComponent), Double(colour.alphaComponent)]
    }

    /// Where the first ink of `bitmap` (drawn at `scale`) starts in `band`'s rows, from `from` points
    /// on, in pixels to a fraction: each row's first inked pixel less the share of it its ink
    /// covers, the least of the rows.
    static func inkStart(_ bitmap: NSBitmapImageRep, rows band: NSRect, from: Double, scale: Double) -> Double? {
        func channels(_ x: Int, _ y: Int) -> [Double] {
            Self.channels(bitmap.colorAt(x: x, y: y))
        }
        let start = Int(from * scale), end = Int(Double(band.midX) * scale)
        var least: Double?
        for y in Int(Double(band.minY) * scale) ..< Int(Double(band.maxY) * scale) {
            let ground = channels(start, y)
            let away: [Double] = (start ..< end).map { distance(channels($0, y), ground) }
            guard let most = away.max(), most > 0.3, let first = away.firstIndex(where: { $0 > 0.02 }) else { continue }
            least = min(least ?? .infinity, Double(start + first) + 1 - min(1, away[first] / most))
        }
        return least
    }

    /// The foot's one control at its start, the mode control, starts its words where the field's start: their first
    /// ink at 1x and 2x in both looks, within half a pixel; right to left it ends them at the
    /// column's other edge.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theModesWordsStartWhereTheFieldsDo(_ name: String, _ look: Look) throws {
        let desk = try ChatDesk(), view = try Self.pane(desk, chat: nil, look: look)
        Self.settle(view)
        let composer = view.composer, mode = composer.mode.button
        #expect(!mode.isHidden && mode.title.hasPrefix("A"), "\(name): the foot starts with \(mode.title)")
        composer.text = mode.title
        let column = composer.convert(composer.fieldScroll.frame, from: composer.box), tool = composer.convert(mode.frame, from: composer.box)
        for scale in [1.0, 2.0] {
            let bitmap = try Self.drawn(composer, scale: scale), from = Double(column.minX) - 6
            let words = try #require(Self.inkStart(bitmap, rows: NSRect(x: column.minX, y: column.minY, width: column.width, height: CGFloat(ComposerView.lineHeight)), from: from, scale: scale))
            let modes = try #require(Self.inkStart(bitmap, rows: tool, from: from, scale: scale))
            #expect(abs(words - modes) <= 0.5, "\(name) at \(scale)x: the mode's words start at \(modes) px, the field's at \(words) px")
        }
        let start = composer.box.convert(mode.arrangement().label, from: mode).minX
        #expect(abs(Double(start) - ComposerView.inset.x) < 0.25, "\(name): the mode's words start \(start) pt into the box, the field's \(ComposerView.inset.x)")
        AccountPaneTests.direct(composer)
        view.needsLayout = true
        Self.settle(view)
        let end = composer.box.convert(mode.arrangement().label, from: mode).maxX, edge = Double(composer.box.bounds.width) - ComposerView.inset.x
        #expect(abs(Double(end) - edge) < 0.25, "\(name) right to left: the mode's words end \(end) pt into the box, the field's column \(edge)")
        let send = composer.send.alignmentRect(forFrame: composer.send.frame)
        #expect(abs(Double(send.minX) - ComposerView.edge) < 0.5, "\(name) right to left: Send is at \(send), not \(ComposerView.edge) pt from the box's start")
    }

    static func apart(_ one: RGB, _ other: RGB) -> Int {
        let red = abs(Int(one.red) - Int(other.red)), green = abs(Int(one.green) - Int(other.green))
        return red + green + abs(Int(one.blue) - Int(other.blue))
    }

    /// Send is an arrow up, 26 pt square at the foot's end in every state: the accent's one fill with
    /// the arrow in its ink while there is something to send, neutral and dimmed while there is
    /// not, secondary while a card waits; its tooltip says Send (Queue mid-turn) and ⏎; no key hint
    /// is in the box.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func sendIsAnArrowUpInOnePlace(_ name: String, _ look: Look) throws {
        let desk = try ChatDesk(), view = try Self.pane(desk, chat: nil, look: look)
        Self.settle(view)
        let composer = view.composer, send = composer.send
        #expect(send.icon == .up && send.tooltip?.text == "Send" && send.shortcutWords == "⏎", "\(name): Send is \(String(describing: send.icon)), saying \(send.tooltip?.text ?? "")")
        let chip = try #require(send.tooltip?.chip)
        chip.showsHint = true
        let keyed = chip.chip.width
        chip.showsHint = false
        #expect(keyed > chip.chip.width, "\(name): Send's tooltip does not name ⏎")
        #expect(!composer.box.subviews.contains { ($0 as? NSTextField)?.stringValue.contains("⏎") == true }, "\(name): a key hint is in the box")
        func place() -> NSRect {
            composer.layoutSubtreeIfNeeded()
            return send.alignmentRect(forFrame: send.frame)
        }
        let empty = place()
        #expect(empty.width == ButtonSize.small.height && empty.height == ButtonSize.small.height, "\(name): Send is \(empty)")
        let raised = composer.raised, drawn = raised.cast.map { [-Double($0.shadowOffset.height), 2 * Double($0.shadowRadius)] }
        #expect(raised.depth == .raised && raised.frame == composer.box.frame && raised.radius == Look.Corner.panel && drawn == Look.Shadow.raised.layers(look).map { [$0.y, $0.blur] }, "\(name): the box is not raised on the one shadow: \(drawn)")
        #expect(composer.box.layer?.shadowOpacity == 0 && composer.subviews.firstIndex(of: raised).map { $0 < composer.subviews.firstIndex(of: composer.box) ?? 0 } == true, "\(name): the box casts a shadow of its own, or stands under its shadow")
        #expect(abs(Double(composer.box.bounds.width - empty.maxX) - ComposerView.edge) < 0.5 && abs(Double(composer.box.bounds.height - empty.maxY) - ComposerView.edge) < 0.5, "\(name): Send \(empty) is not \(ComposerView.edge) pt in from the box's end and foot")
        #expect(!send.isEnabled && send.kind == .secondary && send.paint.opacity < 1, "\(name): with nothing to send Send is \(send.kind), enabled \(send.isEnabled)")
        composer.text = "Run the tests"
        #expect(place() == empty, "\(name): Send moved once there was something to send")
        #expect(send.isEnabled && send.kind == .primary && send.paint.fill == Tint(look.accent) && send.paint.label == Tint(look.onAccent), "\(name): Send is not the accent with its ink: \(send.paint)")
        composer.show(view.conversation.composer, placeholder: "", answering: true, queued: [], line: nil, ended: nil)
        #expect(place() == empty && send.kind == .secondary, "\(name): while a card waits Send is \(send.kind) at \(place())")
    }

    /// The line above the composer starts its words at the box's edge and ends as far above the
    /// box as the working line does; once the chat ended its words stand in the eyebrow's mono
    /// capitals, centred between two hairlines in the separator's ink across the column (A7).
    @Test func theLineAboveLeadsAndAnEndedChatIsADivider() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        desk.turnOpen(Self.five, true)
        try desk.append("tool", to: Self.five, ["id": "t9", "words": "Run the tests"])
        #expect(await RunnerTabTests.until { !view.rows.working.isHidden })
        Self.settle(view)
        let composer = view.composer, offered = view.conversation.composer
        let box = { view.convert(composer.box.frame, from: composer.box.superview) }
        let working = Double(box().minY - view.convert(view.rows.working.words.frame, from: view.rows.working).maxY)
        view.stopFollowing()
        composer.show(offered, placeholder: "", answering: false, queued: [], line: ("Reconnecting", Look.light.textTertiary, nil), ended: nil)
        Self.settle(view)
        let notice = Double(box().minY - view.convert(composer.notice.frame, from: composer).maxY)
        #expect(abs(notice - working) <= 1, "the line ends \(notice) pt above the box, the working line \(working) pt")
        let start = try #require(try Self.ink(in: composer, composer.notice.frame))
        #expect(composer.notice.alignment != .center && abs(start.lowerBound - Double(composer.box.frame.minX)) <= 1, "the line's words start at \(start.lowerBound), the box at \(composer.box.frame.minX)")
        composer.show(offered, placeholder: "", answering: false, queued: [], line: nil, ended: ChatWords.ended)
        Self.settle(view)
        let column = composer.box.frame, words = composer.notice.frame
        #expect(abs(words.midX - column.midX) < 0.5 && words.minY >= 12)
        let font = composer.notice.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(composer.notice.stringValue == "CHAT ENDED" && font.map { Double($0.pointSize) } == TextStyle.eyebrow.size && font?.isFixedPitch == true, "“Chat ended” is not in the eyebrow's type: \(String(describing: font))")
        let letters = try #require(try Self.ink(in: composer, words))
        let rule = try #require(try Self.ink(in: composer, NSRect(x: column.minX, y: words.minY, width: CGFloat(letters.lowerBound) - column.minX, height: words.height)))
        #expect(abs(letters.lowerBound - rule.upperBound - 12) <= 1, "the rule ends \(letters.lowerBound - rule.upperBound) pt before “Chat ended”, not A7's 12")
        let bitmap = try #require(composer.bitmapImageRepForCachingDisplay(in: composer.bounds))
        composer.cacheDisplay(in: composer.bounds, to: bitmap)
        let scale = Double(bitmap.pixelsWide) / Double(composer.bounds.width), x = Int((Double(column.minX) + 20) * scale)
        let inked = (0 ..< bitmap.pixelsHigh).compactMap { y in bitmap.colorAt(x: x, y: y).flatMap { $0.alphaComponent > 0.02 ? $0.usingColorSpace(.sRGB) : nil } }
        let separator = try #require(NSColor(Look.light.separator).usingColorSpace(.sRGB))
        #expect(inked.count == Int(scale), "the rule beside “Chat ended” is \(inked.count) px tall at \(scale)x")
        #expect(inked.allSatisfy { abs($0.redComponent - separator.redComponent) + abs($0.greenComponent - separator.greenComponent) + abs($0.blueComponent - separator.blueComponent) + abs($0.alphaComponent - separator.alphaComponent) < 0.06 }, "the rule is \(inked), not the separator's \(separator)")
    }

    /// Rows drawn once from the golden log: a view per row in sight, each made once, a draw with
    /// nothing new making none.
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
        #expect(row.blocks.layouts <= 200 + row.blocks.views.count, "\(row.blocks.views.count) blocks were laid out \(row.blocks.layouts) times over 200 items")
        view.stopFollowing()
    }

    /// Invariant 4: Send between turns, Queue and Stop (⌘.) while a turn is open, Stopping once
    /// asked, and no composer once the chat ended, "Chat ended" in its place. Stop is an icon button
    /// of Send's size and kind at rest, a filled square in its neutral ink, 6 pt before Send, which
    /// stays where it was; it turns in place once asked.
    @Test func theComposerOffersWhatTheTurnAllows() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        Self.settle(view)
        let composer = view.composer, stop = composer.stop
        func place(_ button: SailButton) -> NSRect {
            composer.layoutSubtreeIfNeeded()
            return button.alignmentRect(forFrame: button.frame)
        }
        #expect(composer.send.title == "Send" && !composer.send.isEnabled && composer.stop.isHidden)
        let sent = place(composer.send)
        let field = try #require(composer.field.enclosingScrollView)
        #expect(composer.send.superview === field.superview && composer.send.frame.minY >= field.frame.maxY - 1 && composer.mode.button.frame.minY >= field.frame.maxY - 1, "the bar is not under the field (4b): field \(field.frame), Send \(composer.send.frame)")
        composer.text = "Run the tests"
        #expect(composer.send.isEnabled)
        #expect(composer.mode.button.title == "Asks first" && !composer.mode.button.isHidden && composer.mode.button.icon == nil, "the mode's button is ticked")
        desk.turnOpen(Self.five, true)
        try desk.append("text", to: Self.five)
        #expect(await RunnerTabTests.until { view.conversation.model.turnOpen })
        #expect(composer.send.title == "Queue" && composer.send.tooltip?.text == "Queue" && !composer.stop.isHidden && composer.stop.keyEquivalent == "." && composer.stop.keyEquivalentModifierMask == .command)
        let stopped = place(stop), queued = place(composer.send), side = CGFloat(ButtonSize.small.height), accent = Tint(view.look.accent)
        #expect(stop.icon == .stop && stop.tooltip?.text == "Stop" && stop.shortcutWords == "⌘.", "Stop is \(String(describing: stop.icon)), saying \(stop.tooltip?.text ?? "") \(stop.shortcutWords ?? "")")
        #expect(stop.kind == .secondary && stop.paint.fill != accent && stop.paint.label != accent, "Stop is \(stop.kind), not neutral")
        #expect(stopped.size == NSSize(width: side, height: side) && stopped.minY == queued.minY, "Stop \(stopped) is not Send's size in Send's row: \(queued)")
        #expect(abs(queued.minX - stopped.maxX - 6) < 0.5 && queued == sent, "Stop ends at \(stopped.maxX), not 6 pt before Send at \(queued), which was at \(sent)")
        for scale in [1.0, 2.0] {
            #expect(try Self.fillsItsMiddle(stop, scale: scale), "at \(scale)x Stop's square is not filled in its ink")
        }
        composer.stopPressed()
        #expect(await RunnerTabTests.until { composer.stop.busyWord == "Stopping" })
        #expect(place(stop) == stopped && place(composer.send) == sent, "Stopping moved Stop to \(place(stop)) or Send to \(place(composer.send))")
        try desk.append("interrupted", to: Self.five)
        try desk.append("turn_ended", to: Self.five)
        #expect(await RunnerTabTests.until { composer.stop.isHidden })
        #expect(composer.stop.keyEquivalent.isEmpty, "a hidden Stop holds ⌘.")
        #expect(place(composer.send) == sent, "Send moved to \(place(composer.send)) once the turn ended")
        desk.end(Self.five)
        #expect(await RunnerTabTests.until { composer.closed })
        #expect(composer.notice.stringValue == "CHAT ENDED" && !composer.notice.isHidden)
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
        view.stopFollowing()
    }

    /// The mode control (4g) says the mode in force in the person's words and opens the chat box's
    /// picker over itself, never a system menu: the chat's own modes, each with the harness's name
    /// for it and what it does, the one in force checked; a choice puts the chat in it, closes the
    /// picker and leaves the keys in the field; pressed again it closes; a mode that changes under
    /// the open modes closes them; mid-turn it is dimmed, saying why, its modes gone. The mode keeps clear of the controls, dropped whole where it
    /// does not fit.
    @Test func theModeMenuChangesTheModeBetweenTurns() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        let window = ChatCardsTests.keyWindow(holding: view)
        defer { window.orderOut(nil) }
        let mode = view.composer.mode, picker = view.picker, field = view.composer.field, modes = try #require(Self.modes)
        picker.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        window.makeFirstResponder(field)
        #expect(mode.button.title == "Asks first" && mode.button.menu == nil && mode.button.isEnabled && mode.button.why == nil)
        ChatCardsTests.press(mode.button)
        #expect(picker.isOpen && picker.anchor === mode.button && mode.button.held, "the mode control opened no picker")
        let wanted = modes.map { MenuRow.Content($0.label, detail: $0.mode, about: $0.about, current: $0.mode == "default") }
        #expect(picker.list.rows.map(\.content) == wanted && wanted.map(\.title) == ["Asks first", "Edits freely", "Plans first"], "the modes say \(picker.list.rows.map(\.content))")
        let opener = window.convertToScreen(mode.button.convert(mode.button.alignmentRect(forFrame: mode.button.bounds), to: nil))
        #expect(near(picker.popover.frame.minY, opener.maxY + Picker.gap) && near(picker.popover.frame.minX, opener.minX), "the modes \(picker.popover.frame) do not hang over the control \(opener)")
        try ChatCardsTests.click(picker.list.rows[2], at: NSPoint(x: 5, y: 5))
        #expect(!picker.isOpen && !mode.button.held && KeyHolder.isFirst(field), "a choice left the modes open or the keys elsewhere")
        #expect(await RunnerTabTests.until { mode.button.title == "Plans first" }, "the mode chosen is not said: \(mode.button.title)")
        #expect(desk.requests.last { $0.method == .put }.flatMap { $0.body.map { String(decoding: $0, as: UTF8.self) } } == #"{"mode":"plan"}"#)
        #expect(mode.items.map(\.row.current) == [false, false, true])
        try desk.append("refused", to: Self.five, ["id": "mode-\(view.conversation.model.last)", "words": "That mode is not one this chat has."])
        #expect(await RunnerTabTests.until { mode.button.title == "Asks first" }, "the control says a mode the harness refused: \(mode.button.title)")
        #expect(mode.items.map(\.row.current) == [true, false, false])
        ChatCardsTests.press(mode.button)
        try #require(picker.isOpen)
        ChatCardsTests.press(mode.button)
        #expect(!picker.isOpen && KeyHolder.isFirst(field), "the control pressed again left its modes open")
        ChatCardsTests.press(mode.button)
        try #require(picker.isOpen)
        try desk.append("mode_changed", to: Self.five, ["mode": "acceptEdits"])
        #expect(await RunnerTabTests.until { mode.button.title == "Edits freely" }, "the mode changed under the modes is not said: \(mode.button.title)")
        #expect(!picker.isOpen && KeyHolder.isFirst(field), "the modes stayed open over a mode that changed under them")
        ChatCardsTests.press(mode.button)
        try #require(picker.isOpen && picker.list.rows.map(\.content.current) == [false, true, false])
        try desk.append("text", to: Self.five)
        #expect(await RunnerTabTests.until { !mode.button.isEnabled })
        #expect(mode.button.why == ChatWords.modeWaits && !picker.isOpen && KeyHolder.isFirst(field), "the modes stayed open over a turn")
        view.stopFollowing()
        for width in [160.0, 240.0, 480.0] {
            let composer = try Self.pane(desk, chat: nil, size: NSSize(width: width, height: 500)).composer
            let controls = ([composer.send, composer.stop] as [NSView]).filter { !$0.isHidden }.map { Double($0.frame.minX) }.min() ?? .infinity
            let tools = [composer.mode.button].filter { !$0.isHidden }.map { $0.alignmentRect(forFrame: $0.frame) }
            #expect(tools.allSatisfy { Double($0.maxX) <= controls }, "a tool is under a control at \(width) pt: \(tools)")
            let hint = composer.placeholder, whole = Double(hint.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: hint.frame.width, height: 1000)).height ?? 0)
            #expect(whole <= Double(hint.frame.height) + 0.5, "the placeholder is cut at \(width) pt: \(whole) pt of words in \(hint.frame.height)")
        }
        #expect(try Self.pane(desk, chat: nil, size: NSSize(width: 160, height: 500)).composer.mode.button.isHidden, "the mode was not dropped whole where it cannot fit")
    }

    /// The model control stands before Send once the chat's harness listed its models, and not
    /// before: the model in force by the harness's name for it, on the mode control's baseline and
    /// at its height, the foot's gap from Send. It opens the chat box's picker over itself, all of
    /// it inside the window: the models, each with what the harness says of it, the one in force
    /// checked; a choice asks the chat for it, closes the picker and leaves the keys in the field;
    /// one the harness refuses is said under the box, the one before staying; mid-turn it is
    /// dimmed, saying why, its models gone. In less room than both controls take its name is cut,
    /// said whole by its tooltip, the mode whole beside it; it goes only where a cut name cannot
    /// stand, and before the mode does.
    @Test func theModelMenuChangesTheModelBetweenTurns() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        let window = ChatCardsTests.keyWindow(holding: view)
        defer { window.orderOut(nil) }
        let composer = view.composer, model = composer.model, mode = composer.mode, picker = view.picker, field = composer.field
        picker.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        window.makeFirstResponder(field)
        view.layoutSubtreeIfNeeded()
        #expect(model.button.isHidden, "a chat whose harness listed no models shows a model control")
        try desk.append("models", to: Self.five)
        #expect(await RunnerTabTests.until { model.shows })
        view.layoutSubtreeIfNeeded()
        #expect(!model.button.isHidden && model.button.title == ChatWords.model && model.button.menu == nil && model.button.isEnabled && model.button.why == nil)
        func rect(_ button: NSView) -> NSRect { button.alignmentRect(forFrame: button.frame) }
        #expect(abs(rect(model.button).midY - rect(mode.button).midY) <= 0.5 && abs(rect(model.button).height - rect(mode.button).height) <= 0.5, "the model \(rect(model.button)) is not on the mode's line \(rect(mode.button))")
        #expect(abs(Double(rect(composer.send).minX - rect(model.button).maxX) - ConversationMeasure.composer.buttonGap) <= 0.5, "the model \(rect(model.button)) is not the foot's gap from Send \(rect(composer.send))")
        ChatCardsTests.press(model.button)
        #expect(picker.isOpen && picker.anchor === model.button && model.button.held, "the model control opened no picker")
        let wanted = [MenuRow.Content("Swift 2", detail: nil, about: "Fastest for quick answers", current: false), MenuRow.Content("deep", detail: nil, about: nil, current: false)]
        #expect(picker.list.rows.map(\.content) == wanted, "the models say \(picker.list.rows.map(\.content))")
        let opener = window.convertToScreen(model.button.convert(model.button.alignmentRect(forFrame: model.button.bounds), to: nil))
        #expect(abs(Double(picker.popover.frame.minY - opener.maxY) - Picker.gap) <= 0.5 && abs(picker.popover.frame.maxX - opener.maxX) <= 0.5 && window.convertToScreen(window.contentLayoutRect).contains(picker.popover.frame), "the models \(picker.popover.frame) do not hang whole over the control \(opener)")
        try ChatCardsTests.click(picker.list.rows[0], at: NSPoint(x: 5, y: 5))
        #expect(!picker.isOpen && !model.button.held && KeyHolder.isFirst(field), "a choice left the models open or the keys elsewhere")
        #expect(await RunnerTabTests.until { model.button.title == "Swift 2" }, "the model chosen is not said: \(model.button.title)")
        #expect(desk.requests.last { $0.method == .put }.flatMap { $0.body.map { String(decoding: $0, as: UTF8.self) } } == #"{"model":"swift"}"#)
        try desk.append("model_changed", to: Self.five, ["model": "swift"])
        #expect(await RunnerTabTests.until { view.conversation.model.modelChosen == "swift" })
        ChatCardsTests.press(model.button)
        try #require(picker.isOpen && picker.list.rows.map(\.content.current) == [true, false])
        try ChatCardsTests.click(picker.list.rows[1], at: NSPoint(x: 5, y: 5))
        #expect(await RunnerTabTests.until { model.button.title == "deep" })
        let refused = "The sign-in may not use that model.", rows = view.conversation.model.rows.count
        try desk.append("refused", to: Self.five, ["id": "model-\(view.conversation.model.last)", "words": refused])
        #expect(await RunnerTabTests.until { model.button.title == "Swift 2" }, "the control says a model the harness refused: \(model.button.title)")
        #expect(!composer.notice.isHidden && composer.notice.stringValue == refused && view.conversation.model.rows.count == rows, "the refusal is not said under the box: \(composer.notice.stringValue)")
        ChatCardsTests.press(model.button)
        try #require(picker.isOpen)
        try desk.append("text", to: Self.five)
        #expect(await RunnerTabTests.until { !model.button.isEnabled })
        #expect(model.button.why == ChatWords.modeWaits && !picker.isOpen && KeyHolder.isFirst(field), "the models stayed open over a turn")
        view.stopFollowing()
        let long = "A model with a long name indeed"
        model.show(ModelControl([ChatItem.Model(name: "long", label: long)], model: "long", changes: true))
        #expect(model.button.tooltip?.onlyWhenCut == true && model.button.tip == long, "a cut name is not said whole on hover: \(String(describing: model.button.tip))")
        var alone = false, cut = false
        for width in stride(from: 160.0, through: 480.0, by: 4) {
            view.setFrameSize(NSSize(width: width, height: 500))
            composer.needsLayout = true
            view.layoutSubtreeIfNeeded()
            let shown = [mode.button, model.button].filter { !$0.isHidden }.map(rect), controls = [composer.send, composer.stop].filter { !$0.isHidden }.map(rect)
            #expect(zip(shown, shown.dropFirst()).allSatisfy { Double($0.maxX) + Look.Space.s <= Double($1.minX) + 0.5 } && shown.allSatisfy { tool in controls.allSatisfy { tool.maxX <= $0.minX } }, "the foot's controls meet at \(width) pt: \(shown) \(controls)")
            #expect(!mode.button.isHidden || model.button.isHidden, "the mode gave way before the model at \(width) pt")
            alone = alone || (!mode.button.isHidden && model.button.isHidden)
            cut = cut || (!model.button.isHidden && model.button.isCut && !mode.button.isHidden)
        }
        #expect(cut, "the model's name was never cut to the room beside the mode: it went whole")
        view.setFrameSize(NSSize(width: 900, height: 500))
        view.layoutSubtreeIfNeeded()
        #expect(alone && !mode.button.isHidden && !model.button.isHidden && !model.button.isCut, "the model never gave way alone, or both do not fit whole at 900 pt")
    }

    /// ⏎ sends and clears the field; ⇧⏎ makes a new line and sends nothing; ⏎ while an input method
    /// composes sends nothing.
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
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        window.makeFirstResponder(field)
        view.composer.text = "Which tests cover the berths?"
        field.setSelectedRange(NSRange(location: (view.composer.text as NSString).length, length: 0))
        field.keyDown(with: try NewSessionPanelTests.key(36, "\r", .shift))
        #expect(view.composer.text == "Which tests cover the berths?\n", "⇧⏎ did not make a new line")
        #expect(!desk.requests.contains { $0.path.hasSuffix("/messages") }, "⇧⏎ sent")
        view.composer.text = "Which tests cover the berths?"
        field.keyDown(with: try NewSessionPanelTests.key(36, "\r"))
        #expect(view.composer.text.isEmpty, "⏎ did not send")
        #expect(await RunnerTabTests.until { view.conversation.model.rows.contains { $0.kind == .said("Which tests cover the berths?", attachments: []) } })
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
        #expect(!view.rows.raised.isHidden && view.rows.raised.depth == .raised && view.rows.raised.frame == view.rows.jump.alignmentRect(forFrame: view.rows.jump.frame), "Jump to Latest is not raised off the page on its shadow")
        #expect(view.rows.fade.frame.minY == 0 && view.rows.fade.frame.height == ConversationView.fade && view.rows.fade.frame.width == view.rows.bounds.width)
        let fade = try #require(view.rows.fade.bitmapImageRepForCachingDisplay(in: view.rows.fade.bounds))
        view.rows.fade.cacheDisplay(in: view.rows.fade.bounds, to: fade)
        let edge = fade.colorAt(x: 4, y: 0)?.alphaComponent ?? 0, foot = fade.colorAt(x: 4, y: fade.pixelsHigh - 1)?.alphaComponent ?? 1
        #expect(edge > 0.9 && foot < 0.1, "the rows do not fade under the header: \(edge) at its top, \(foot) at its foot")
        let shown = Double(clip.bounds.minY)
        try desk.append("message", to: Self.five, ["text": "One more"])
        #expect(await RunnerTabTests.until { view.conversation.model.last == 126 })
        Self.settle(view)
        #expect(abs(Double(clip.bounds.minY) - shown) < 1, "a new row moved the person scrolled up")
        view.rows.jumpToLatest()
        #expect(view.rows.pinned && view.rows.jump.isHidden)
        #expect(abs(Double(clip.bounds.maxY) - Double(view.rows.document.frame.height)) < 1)
        let cards = view.rows.live.values.compactMap { ($0 as? SaidRow)?.card }
        #expect(!cards.isEmpty && cards.allSatisfy { $0.box.frame.height > 0 }, "a row made again on the way back down was not laid out")
        view.stopFollowing()
    }

    /// Scrolled up, a pane made narrower or wider, the column rewrapping every row above, keeps the
    /// row at the top of the view where it was.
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
        for width in [420.0, 1900, 700, 1400, 900] {
            let top = Double(clip.bounds.minY) + 1
            let (row, shown) = try #require(view.rows.live.first { Double($0.value.frame.minY) <= top && Double($0.value.frame.maxY) > top })
            let offset = Double(clip.bounds.minY) - Double(shown.frame.minY)
            view.frame.size.width = width
            Self.settle(view)
            let after = try #require(view.rows.live[row], "the row in sight was let go at \(width) pt")
            #expect(abs(Double(clip.bounds.minY) - Double(after.frame.minY) - offset) < 1, "at \(width) pt the row in sight moved by \(Double(clip.bounds.minY) - Double(after.frame.minY) - offset) pt")
        }
        view.stopFollowing()
    }

    /// A change of look paints the same pane: the person stays scrolled up where they were, the
    /// draft and the parts in the new look.
    @Test func aChangeOfLookKeepsThePlaceScrolledTo() async throws {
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
        let above = view.rows.live.filter { Double($0.value.frame.minY) <= Double(clip.bounds.minY) + 1 }
        let (row, shown) = try #require(above.max { $0.value.frame.minY < $1.value.frame.minY }, "no row at the top of what is shown")
        let offset = Double(clip.bounds.minY) - Double(shown.frame.minY)
        view.composer.text = "Half a thought"
        view.paint(.dark)
        Self.settle(view)
        #expect(!view.rows.pinned && !view.rows.jump.isHidden, "the pane painted again is pinned to the bottom")
        let after = try #require(view.rows.live[row], "the row in sight was let go")
        #expect(after !== shown && abs(Double(clip.bounds.minY) - Double(after.frame.minY) - offset) < 1, "the row in sight moved by \(Double(clip.bounds.minY) - Double(after.frame.minY) - offset) pt")
        #expect(view.composer.text == "Half a thought" && view.look == .dark && view.layer?.backgroundColor == NSColor(Look.dark.canvas).cgColor)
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

    /// A long conversation scrolled to its top and back makes fewer row views new than one screen
    /// holds: those let go are made over for the rows that come, each showing its own row, nothing
    /// selected in it; answers let go, which only their own row takes, never crowd them out.
    @Test func aScrolledConversationMakesOverTheViewsItLetsGo() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        for index in 1 ... 300 {
            if index.isMultiple(of: 3) {
                try desk.append("tool", to: Self.five, ["id": "t\(index)", "words": "Run test \(index)"])
                try desk.append("tool_done", to: Self.five, ["id": "t\(index)"])
            } else if index.isMultiple(of: 5) {
                try desk.append("text", to: Self.five, ["text": "Answer \(index)."])
            } else {
                try desk.append("message", to: Self.five, ["text": "Message \(index) of the long conversation."])
            }
        }
        view.follow()
        #expect(await RunnerTabTests.until(30) { view.conversation.model.last == 405 })
        Self.settle(view)
        let saids = view.rows.live.values.compactMap { ($0 as? SaidRow)?.card }
        let selected = try #require(saids.first)
        selected.text.setSelectedRange(NSRange(location: 0, length: 7))
        let made = view.rows.made, scroll = view.rows.scroll, clip = scroll.contentView, step = Double(clip.bounds.height)
        var answers = Set(view.rows.live.values.compactMap { $0 as? TextRow }.map(ObjectIdentifier.init))
        let answersAtStart = answers.count
        func scrolled(to y: Double) {
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            answers.formUnion(view.rows.live.values.compactMap { $0 as? TextRow }.map(ObjectIdentifier.init))
        }
        var y = Double(clip.bounds.minY)
        while y > 0 {
            y = max(0, y - step)
            scrolled(to: y)
        }
        #expect(view.rows.live.keys.contains(0), "never reached the top")
        for _ in 0 ..< 200 where !view.rows.pinned {
            y += step
            scrolled(to: y)
        }
        #expect(view.rows.pinned, "never came back to the bottom")
        let others = view.rows.made - made - (answers.count - answersAtStart)
        #expect(others < made, "scrolling 405 rows made \(others) row views new besides answers, more than the \(made) of the screen it started on")
        let rows = view.conversation.model.rows
        for (index, row) in view.rows.live {
            switch (row, rows[index].kind) {
            case let (said as SaidRow, .said(words, _)):
                #expect(said.card.text.string == words && said.card.text.selectedRange().length == 0, "row \(index) shows \(said.card.text.string), \(said.card.text.selectedRange().length) selected")
            case let (tool as ToolRow, .tool(call)):
                #expect(tool.line.words.stringValue == call.call.words, "row \(index) shows \(tool.line.words.stringValue)")
            case let (text as TextRow, .text(answer)):
                #expect(answer.blocks.blocks == [.paragraph(Self.words(in: text))], "row \(index) shows \(Self.words(in: text))")
            default:
                Issue.record("row \(index) is a \(type(of: row)) for \(rows[index].kind.form)")
            }
        }
        view.stopFollowing()
    }

    /// A long answer scrolled out of sight and back, past a short one each way, comes back in the
    /// view that showed it, its blocks neither made nor laid out again, nothing selected in it; the
    /// short answer never takes that view.
    @Test func aLongAnswerScrolledBackComesBackAsItWasLeft() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        let long = (1 ... 60).map { "Paragraph \($0) of the long answer." }.joined(separator: "\n\n")
        try desk.append("message", to: Self.five, ["text": "Explain the berths at length."])
        try desk.append("text", to: Self.five, ["text": long])
        for index in 1 ... 300 {
            if index == 150 { try desk.append("text", to: Self.five, ["text": "A short answer."]) }
            try desk.append("message", to: Self.five, ["text": "Message \(index) of the long conversation."])
        }
        view.follow()
        #expect(await RunnerTabTests.until(30) { view.conversation.model.last == 308 })
        Self.settle(view)
        let scroll = view.rows.scroll, clip = scroll.contentView, step = Double(clip.bounds.height)
        func answer() -> TextRow? {
            view.rows.live.values.compactMap { $0 as? TextRow }.first { Self.words(in: $0).hasPrefix("Paragraph 1 ") }
        }
        func scrolled(toTop: Bool) {
            for _ in 0 ..< 400 where toTop ? answer() == nil : !view.rows.pinned {
                clip.scroll(to: NSPoint(x: 0, y: max(0, Double(clip.bounds.minY) + (toTop ? -step : step))))
                scroll.reflectScrolledClipView(clip)
            }
        }
        scrolled(toTop: true)
        let first = try #require(answer(), "the long answer never came into sight")
        first.blocks.views.compactMap { $0 as? Paragraph }.first?.text.setSelectedRange(NSRange(location: 0, length: 9))
        let layouts = first.blocks.layouts
        scrolled(toTop: false)
        #expect(answer() == nil && view.rows.pinned, "never came back to the bottom")
        scrolled(toTop: true)
        let again = try #require(answer(), "the long answer never came back into sight")
        let selected = again.blocks.views.compactMap { ($0 as? Paragraph)?.text.selectedRange().length }.reduce(0, +)
        #expect(again === first && again.blocks.layouts == layouts && selected == 0, "the answer came back \(again === first ? "in its view" : "in another view"), laid out \(again.blocks.layouts - layouts) more times, \(selected) selected")
        for (index, row) in view.rows.live {
            guard let text = row as? TextRow, case let .text(shown) = view.conversation.model.rows[index].kind else { continue }
            #expect(text.blocks.views.count == shown.blocks.blocks.count, "row \(index) shows \(text.blocks.views.count) blocks of \(shown.blocks.blocks.count)")
        }
        view.stopFollowing()
    }

    /// A chat waiting on the person in front of it says no state in the bar, neither glyph nor
    /// word; working again, it says so.
    @Test func aChatWaitingOnThePersonSaysNoState() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        try desk.append("turn_ended", to: Self.five)
        #expect(await RunnerTabTests.until { view.conversation.model.state == .yourTurn }, "the turn did not end")
        Self.settle(view)
        let idle = try Self.bar(view.barWords, width: 900)
        #expect(view.barWords.state == nil && view.barWords.mark == .none && idle.glyph.isHidden && idle.state.isHidden, "an idle chat's bar says \(view.barWords)")
        try desk.append("message", to: Self.five)
        #expect(await RunnerTabTests.until { view.conversation.model.state == .working }, "the turn did not open")
        Self.settle(view)
        let working = try Self.bar(view.barWords, width: 900)
        #expect(!working.glyph.isHidden && working.glyph.mark == .working && working.state.stringValue == "Working")
        view.stopFollowing()
    }

    /// The bar over a chat is one quiet line, with what, where and since when, then the state where
    /// there is one: no harness chip and no title, which the tab above already says.
    @Test func theBarIsOneQuietLineOverAChat() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk)
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        Self.settle(view)
        let bar = try Self.bar(view.barWords, width: 900), labels = bar.subviews.compactMap { $0 as? NSTextField }.filter { $0 !== bar.inWords }
        #expect(bar.inWords.isHidden && labels.count == 3 && labels.contains { $0 === bar.place } && labels.contains { $0 === bar.state } && labels.contains { $0 === bar.root }, "the bar's words: \(labels.map(\.stringValue))")
        #expect(bar.place.stringValue.hasPrefix("Claude Code · dock · harbor · started ") && !bar.subviews.contains { $0 is HarnessChip })
        let ink = try #require(try Self.ink(in: bar, bar.place.frame), "the line draws no ink")
        #expect(abs(ink.lowerBound - ChatColumn.narrowMargin) <= 0.5, "the line's ink starts at \(ink.lowerBound)")
        view.stopFollowing()
    }

    /// Invariant 5: a new chat says where it works, the composer below it; nothing in the bar but
    /// where, and the empty chat keeps its chip (1d).
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aNewChatSaysWhereItWillWork(_ name: String, _ look: Look) throws {
        let desk = try ChatDesk(), view = try Self.pane(desk, chat: nil, look: look)
        #expect(!view.empty.isHidden && view.rows.isHidden, "\(name)")
        #expect(view.empty.title.stringValue == "Start a conversation in dock")
        #expect(view.barWords == BarWords(place: "harbor · Claude Code", workspace: "dock"), "the bar says \(view.barWords)")
        #expect(!view.empty.chip.isHidden, "the empty chat's own chip went")
        #expect(view.composer.placeholder.stringValue == "Ask Claude Code to change, explain or build something in harbor")
    }

    /// Where `part` stands across `pane`, its leading and trailing edges.
    static func edges(of part: NSView, in pane: ChatPane) -> ClosedRange<Double> {
        let frame = pane.convert(part.bounds, from: part)
        return Double(frame.minX) ... Double(frame.maxX)
    }

    /// The conversation and the chat box stand in one column: the pane less 24 pt each side (16 at
    /// the least pane), at most 760 pt, centred. Every row, every block of a reply and the chat
    /// box's edges meet the column's to the half pixel.
    @Test(arguments: [(400.0, 368.0), (480, 448), (481, 433), (700, 652), (1000, 760), (1400, 760), (1900, 760)])
    func theConversationAndTheChatBoxShareOneCentredColumn(_ width: Double, _ wide: Double) async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk, size: NSSize(width: width, height: 2400))
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        try desk.append("message", to: Self.five, ["text": "Show the berths"])
        try desk.append("text", to: Self.five, ["text": Self.everyBlock])
        #expect(await RunnerTabTests.until { view.conversation.model.last == 7 })
        Self.settle(view)
        let column = (width - wide) / 2 ... (width + wide) / 2
        let near = { (edges: ClosedRange<Double>) in abs(edges.lowerBound - column.lowerBound) < 0.5 && abs(edges.upperBound - column.upperBound) < 0.5 }
        let box = Self.edges(of: view.composer.box, in: view)
        #expect(near(box), "at \(width) pt the chat box stands at \(box), the column at \(column)")
        for row in view.rows.live.values {
            #expect(near(Self.edges(of: row, in: view)), "at \(width) pt a \(type(of: row)) stands at \(Self.edges(of: row, in: view)), the column at \(column)")
        }
        let reply = try #require(view.rows.live.sorted { $0.key < $1.key }.compactMap { $0.value as? TextRow }.last)
        for block in reply.blocks.views {
            #expect(near(Self.edges(of: block, in: view)), "at \(width) pt a \(type(of: block)) stands at \(Self.edges(of: block, in: view)), the column at \(column)")
        }
        view.stopFollowing()
    }

    /// The room over a message's first line's words and under its last's, inside its card: from
    /// the card's edges to where its font's ascender and descender reach on those lines.
    static func room(around said: SaidCard) throws -> (over: Double, under: Double, lines: Int) {
        let layout = try #require(said.text.layoutManager), glyphs = layout.numberOfGlyphs
        let font = try #require(said.text.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        func line(_ glyph: Int) -> (top: Double, baseline: Double) {
            let top = Double(said.text.frame.minY + layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY)
            return (top, top + Double(layout.location(forGlyphAt: glyph).y))
        }
        let (first, last) = (line(0), line(glyphs - 1))
        let lines = Int(((last.top - first.top) / TextStyle.body.lineHeight).rounded()) + 1
        return (first.baseline - Double(font.ascender), Double(said.box.frame.height) - (last.baseline - Double(font.descender)), lines)
    }

    /// A person's message holds its words in the middle of its card, one line or several, with
    /// files under them or not: as much room over its first line's words as under its last's, the
    /// card's padding and half the line's room around its words each way (the owner's 7 December
    /// screenshot had each one-line message sitting low), and its files under them as before.
    @Test func aPersonsMessageHoldsItsWordsInTheMiddleOfItsCard() throws {
        let ink = try Self.ink, long = String(repeating: "Which berths are free tonight, and which are held? ", count: 8)
        let padding = ConversationMeasure.saidPadding.y + TextSetting.interface(.body).drop
        for words in ["What time is it?", "delete the hello.txt", long] {
            let said = SaidCard(ink: ink)
            said.say(words)
            _ = said.fit(600)
            let room = try Self.room(around: said)
            #expect((room.lines > 1) == (words == long), "“\(words.prefix(20))” takes \(room.lines) lines")
            #expect(abs(room.over - room.under) < 0.5 && abs(room.over - padding) < 0.5, "“\(words.prefix(20))”: \(room.over) pt over its words, \(room.under) under, against \(padding)")
        }
        let plain = SaidCard(ink: ink), carrying = SaidCard(ink: ink)
        plain.say("Check it against this survey.")
        carrying.say("Check it against this survey.", carrying: ["/home/dev/.sail/drops/s7/2-survey.pdf"])
        _ = (plain.fit(600), carrying.fit(600))
        let chip = try #require(carrying.carried.first).frame, under = Double(chip.minY - carrying.text.frame.maxY)
        #expect(try Self.room(around: carrying).over == Self.room(around: plain).over, "the words moved for the file")
        #expect(abs(under - Look.Space.s - TextSetting.interface(.body).drop) < 0.01, "the file stands \(under) pt under the words' line")
        #expect(Double(carrying.box.frame.height - chip.maxY) == ConversationMeasure.saidPadding.y, "the file stands \(carrying.box.frame.height - chip.maxY) pt over the card's foot")
    }

    /// A person's message stands at the column's trailing edge, at most four fifths of it wide; a
    /// short one hugs its words.
    @Test func aPersonsMessageIsAtMostFourFifthsOfTheColumn() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk, size: NSSize(width: 1400, height: 1200))
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        try desk.append("message", to: Self.five, ["text": String(repeating: "Which berths are free tonight, and which are held? ", count: 8)])
        try desk.append("message", to: Self.five, ["text": "Yes"])
        #expect(await RunnerTabTests.until { view.conversation.model.last == 7 })
        Self.settle(view)
        let said = view.rows.live.sorted { $0.key < $1.key }.compactMap { ($0.value as? SaidRow)?.card }.suffix(2)
        let (long, short) = try (#require(said.first), #require(said.last))
        let column = 760.0, trailing = 700 + column / 2
        #expect(abs(Self.edges(of: long.box, in: view).upperBound - trailing) < 0.5 && abs(Self.edges(of: short.box, in: view).upperBound - trailing) < 0.5)
        #expect(long.box.frame.width == 608, "a long message is \(long.box.frame.width) pt wide in a \(column) pt column")
        #expect(short.box.frame.width < 100, "a short message is \(short.box.frame.width) pt wide")
        #expect(long.box.layer?.backgroundColor == NSColor(Look.light.fillHover).cgColor && long.box.alphaValue == 1, "a person's message is not on the hover fill")
        long.pending = true
        #expect(abs(Double(long.box.alphaValue) - Look.dim) < 0.001, "a message not yet in the log is drawn at \(long.box.alphaValue)")
        view.stopFollowing()
    }

    /// A pane whose width changes wraps each block of a reply once at its new column, and not at all
    /// when the column stays as it was.
    @Test func aWiderOrNarrowerPaneWrapsEachBlockOnce() async throws {
        let desk = try ChatDesk("chat-items"), view = try Self.pane(desk, size: NSSize(width: 1000, height: 2400))
        view.follow()
        #expect(await RunnerTabTests.until { view.conversation.model.last == 5 })
        try desk.append("text", to: Self.five, ["text": Self.everyBlock])
        #expect(await RunnerTabTests.until { view.conversation.model.last == 6 })
        Self.settle(view)
        let reply = try #require(view.rows.live.sorted { $0.key < $1.key }.compactMap { $0.value as? TextRow }.last), blocks = reply.blocks.views.count
        for (width, wraps) in [(700.0, blocks), (1400, blocks), (1900, 0), (1600, 0), (440, blocks), (1000, blocks)] {
            let before = reply.blocks.layouts
            view.frame.size.width = width
            Self.settle(view)
            #expect(view.rows.live.values.contains { $0 === reply }, "the reply was made again at \(width) pt")
            #expect(reply.blocks.layouts - before == wraps, "at \(width) pt the reply's \(blocks) blocks were laid out \(reply.blocks.layouts - before) times")
        }
        view.stopFollowing()
    }

    /// A new chat's words and its chat box stand in the conversation's column.
    @Test(arguments: [(438.0, 406.0), (1000, 760), (1728, 760)])
    func aNewChatStandsInTheColumn(_ width: Double, _ wide: Double) throws {
        let desk = try ChatDesk(), view = try Self.pane(desk, chat: nil, size: NSSize(width: width, height: 900))
        Self.settle(view)
        let column = (width - wide) / 2 ... (width + wide) / 2
        for (name, part) in [("the words", view.empty.title), ("the chat box", view.composer.box)] as [(String, NSView)] {
            let edges = Self.edges(of: part, in: view)
            #expect(abs(edges.lowerBound - column.lowerBound) < 0.5 && abs(edges.upperBound - column.upperBound) < 0.5, "at \(width) pt \(name) stand at \(edges), the column at \(column)")
        }
    }
}
