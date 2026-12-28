import AppKit
import SailAPI
@testable import SailControls
import SailKitTestSupport
import SailLook
import SailVT
import Testing

/// The thread row, the inbox row, the board card and the ask card, each drawn offscreen (no window
/// ordered in) and put in its states through what it takes: the pointer put over it, a choice, a
/// press's highlight, a click's action, its width.
@MainActor @Suite struct WorkComponentsTests {
    init() {
        ExitWatch.install()
    }

    static let row = TwoLineRow(
        title: "Quarterly numbers for Acme", time: "30 min", detail: "Grace: Can you check the revenue line?", new: true, status: Status(.working, said: "Working"), keepsGlyphSlot: true
    )
    static let read = TwoLineRow(title: row.title, time: row.time, detail: row.detail, status: row.status, keepsGlyphSlot: true)

    /// A list of one two-line row, `width` wide, its actions over the row's end on the surface,
    /// read `direction`: the list made so, and its row's views turned too once made, as a whole
    /// app read right to left has them. Its glyph follows `motion`, never this machine's setting.
    static func listed(
        _ row: TwoLineRow, width: Double, look: Look = .light, actions: [SailList.Action] = [], direction: NSUserInterfaceLayoutDirection = .leftToRight,
        motion: Motion = Motion(reduced: true)
    ) throws -> (SailList, TwoLineRowCell) {
        let list = SailList(rowStyle: .list, look: look, mono: try ControlsTests.mono())
        list.actionsOver = \.surface
        list.userInterfaceLayoutDirection = direction
        list.entries = [.item(TwoLineRowCell.item(id: "row", row, look: look, actions: actions, motion: motion))]
        list.frame = NSRect(x: 0, y: 0, width: width, height: Double(list.rect(ofRow: 0).maxY))
        list.layoutSubtreeIfNeeded()
        let view = try #require(list.rowView(atRow: 0, makeIfNecessary: true))
        for each in Self.views(in: view) {
            each.userInterfaceLayoutDirection = direction
            each.needsLayout = true
        }
        view.layoutSubtreeIfNeeded()
        let cell = try #require(Self.views(in: view).compactMap { $0 as? TwoLineRowCell }.first)
        return (list, cell)
    }

    static func views(in view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { views(in: $0) }
    }

    /// The weight of the first character of `words`.
    static func weight(_ words: NSAttributedString) -> NSFont.Weight? {
        (words.attribute(.font, at: 0, effectiveRange: nil) as? NSFont).flatMap { ($0.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat }.map { NSFont.Weight($0) }
    }

    /// Under the pointer or chosen, the title is semibold; at rest, regular; new, semibold at rest, as the new mark it replaces
    /// said.
    @Test func aRowsTitleIsStrongUnderThePointerChosenAndNew() throws {
        let (list, cell) = try Self.listed(Self.read, width: 440)
        let view = try #require(list.rowView(atRow: 0, makeIfNecessary: false))
        func weight() -> NSFont.Weight? {
            Self.weight(cell.fittedTitle)
        }
        #expect(weight() == .medium)
        #expect(Self.weight(try Self.listed(Self.row, width: 440).1.fittedTitle) == .semibold, "new at rest")
        Hover.put(over: view, true)
        #expect(weight() == .semibold, "under the pointer")
        Hover.put(over: view, false)
        #expect(weight() == .medium)
        list.choose("row")
        #expect(weight() == .semibold, "chosen")
    }

    /// Wide, every word is whole and nothing is said on hover; narrow, the title and the detail are
    /// cut at their ends, the title said whole on hover, the time and the glyph kept whole; the
    /// detail runs to the row's end, as the state's word is the glyph's, however long, said on hover;
    /// the pair of lines centred in the row.
    @Test func aNarrowRowCutsItsTitleAndDetailAndKeepsItsTime() throws {
        let (_, wide) = try Self.listed(Self.row, width: 440)
        #expect(wide.fittedTitle.string == Self.row.title && wide.fittedDetail.string == Self.row.detail && wide.tip == nil)
        #expect(wide.glyph.frame.size == NSSize(width: StatusGlyph.side, height: StatusGlyph.side))
        let (_, narrow) = try Self.listed(Self.row, width: 240)
        #expect(narrow.fittedTitle.string.hasSuffix("\u{2026}") && narrow.fittedDetail.string.hasSuffix("\u{2026}"), "\(narrow.fittedTitle.string) / \(narrow.fittedDetail.string)")
        #expect(narrow.tip == Self.row.title && narrow.glyph.frame.size == NSSize(width: StatusGlyph.side, height: StatusGlyph.side))
        let name = String(repeating: "Maximiliana ", count: 20)
        let long = TwoLineRow(title: "t", time: "now", detail: "d", status: Status(.waiting, said: "Waits on \(name)"))
        let (_, waits) = try Self.listed(long, width: 440)
        #expect(near(waits.detailEnd, waits.bounds.width) && waits.fittedDetail.string == "d" && waits.glyph.tip == "Waits on \(name)")
        let top = ((Double(wide.bounds.height) - TwoLineRowMeasure.title.lineHeight - TwoLineRowMeasure.detail.lineHeight) / 2).rounded(.down)
        #expect(wide.lineTops == (top, top + TwoLineRowMeasure.title.lineHeight) && top > 0, "\(wide.bounds.height): \(wide.lineTops)")
    }

    /// The glyph leads, in its slot at the leading edge, on the title's line, the title a slot after it; its word said on hover, to
    /// VoiceOver as its value and with the row's title as the row's; drawn there in its ink (needs you in the accent). A row with
    /// no state shows no glyph and keeps its slot where it is asked to, so the titles of a list stand on one line; one not asked
    /// keeps none. Right to left, mirrored.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func theGlyphLeadsOnTheTitlesLine(_ direction: NSUserInterfaceLayoutDirection) throws {
        let needs = TwoLineRow(title: "Deploy the docs site", time: "30 s", detail: "Grace: Claude wants to run a command.", status: Status(.needsYou, said: "Needs you"), keepsGlyphSlot: true)
        let cell = TwoLineRowCell(needs, look: .light, motion: Motion(reduced: true))
        cell.userInterfaceLayoutDirection = direction
        cell.frame = NSRect(x: 0, y: 0, width: 400, height: Look.Size.rowTwoLine - Look.hairline)
        cell.layoutSubtreeIfNeeded()
        let rightToLeft = direction == .rightToLeft, side = StatusGlyph.side
        let top = cell.lineTops.title + ((TwoLineRowMeasure.title.lineHeight - side) / 2).rounded(.down)
        #expect(cell.glyph.frame == NSRect(x: rightToLeft ? 400 - side : 0, y: top, width: side, height: side), "\(direction): the glyph at \(cell.glyph.frame)")
        #expect(cell.start == TwoLineRowMeasure.glyphSlot && TwoLineRowMeasure.glyphSlot == side + RowStyle.gap)
        #expect(!cell.glyph.isHidden && cell.glyph.tip == "Needs you" && cell.glyph.accessibilityValue() as? String == "Needs you")
        #expect(TwoLineRowCell.item(id: "row", needs, look: .light).voice == "Deploy the docs site, Needs you")
        let canvas = NSColor(Tint(Look.light.surface)), middle = top + side / 2
        let left = ControlsTests.colour(cell, on: canvas, at: NSPoint(x: rightToLeft ? 400 - side / 2 - 3.5 : side / 2 - 3.5, y: middle), scale: 2)
        let accent = ControlsTests.swatch(canvas, [NSColor(Tint(Look.light.accent))], scale: 2)
        #expect(ControlsTests.tells(left, accent, from: ControlsTests.swatch(canvas, [], scale: 2)), "\(direction): the glyph's disc is \(left)")
        let quiet = TwoLineRowCell(TwoLineRow(title: "t", time: "now", detail: "d", keepsGlyphSlot: true), look: .light)
        #expect(quiet.glyph.isHidden && quiet.start == TwoLineRowMeasure.glyphSlot, "a quiet row shows no glyph and keeps its place")
        #expect(TwoLineRowCell.item(id: "row", quiet.row, look: .light).voice == "t")
        #expect(TwoLineRowCell(TwoLineRow(title: "t", time: "now", detail: "d"), look: .light).start == 0, "a row not asked keeps no slot")
    }

    static let overflowing = TwoLineRow(
        title: "Codex, for Maximiliana Featherstonehaugh-Okonkwo, wants to merge the billing migration to main tonight", time: "4 min",
        detail: "# billing-and-invoicing-platform-team · Approval waiting on the release owner"
    )

    static var answered: [SailList.Action] {
        ["Allow", "Don’t allow", "Snooze for an hour", "Snooze until tomorrow", "Snooze until the next reply", "Mark done"].enumerated().map { at, title in
            SailList.Action(title, onRow: at == 0, startsGroup: at == 2 || at == 5) {}
        }
    }

    /// An overflowing inbox row 440 pt wide in a window never ordered in, on `ground`, read
    /// `direction`; its row and the row's cell.
    static func overflowing(_ direction: NSUserInterfaceLayoutDirection, look: Look = .light, on ground: RGB? = nil) throws -> (TestWindow, Backdrop, SailList, SailRowView, RowCell) {
        let (list, cell) = try listed(overflowing, width: 440, look: look, actions: answered, direction: direction)
        let window = TestWindow(contentRect: list.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        let backdrop = Backdrop(NSColor(Tint(ground ?? look.surface)), holding: list)
        window.contentView = backdrop
        list.layoutSubtreeIfNeeded()
        let row = try #require(list.rowView(atRow: 0, makeIfNecessary: false) as? SailRowView)
        return (window, backdrop, list, row, try #require(cell.superview as? RowCell))
    }

    /// The 0–255 sRGB channels of every pixel of `backdrop` drawn at 2x inside `rect` (points from
    /// the top left).
    static func pixels(_ backdrop: Backdrop, in rect: NSRect) throws -> [[Double]] {
        let image = try #require(backdrop.drawn(scale: 2))
        let rows = Int((rect.minY * 2).rounded(.up)) ..< Int((rect.maxY * 2).rounded(.down)), columns = Int((rect.minX * 2).rounded(.up)) ..< Int((rect.maxX * 2).rounded(.down))
        var found: [[Double]] = []
        for y in rows {
            for x in columns {
                guard let colour = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                found.append([colour.redComponent, colour.greenComponent, colour.blueComponent].map { Double(($0 * 255).rounded()) })
            }
        }
        return found
    }

    /// At rest a row's words run to its trailing inset and its actions are away: the title's line
    /// ends before its time, at that inset, and the detail's at the inset. Under the pointer, chosen,
    /// and chosen with the keys (its primary then naming ⏎), its actions lie over its end at that
    /// inset, on a backing the row's height under its hairline that starts a row's inner gap before
    /// them, and both lines end a row's inner gap before the backing, cut with an ellipsis. Right to
    /// left, all of it mirrored.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aRowsActionsLieOverItsEndAndItsWordsEndBeforeThem(_ direction: NSUserInterfaceLayoutDirection) throws {
        let (window, _, list, row, cell) = try Self.overflowing(direction)
        let words = try #require(cell.content as? TwoLineRowCell)
        let rightToLeft = direction == .rightToLeft, width = 440.0, inset = RowStyle.list.trailing, gap = RowStyle.gap
        func inList(_ view: NSView) -> NSRect {
            view.convert(view.bounds, to: list)
        }
        func ends() -> (title: Double, detail: Double) {
            let content = inList(words)
            func at(_ end: Double) -> Double {
                rightToLeft ? Double(content.maxX) - end : Double(content.minX) + end
            }
            return (at(words.titleEnd), at(words.detailEnd))
        }
        let time = Double(NSAttributedString(string: Self.overflowing.time, attributes: [.font: NSFont.digits(TwoLineRowMeasure.time)]).size().width) + gap
        let rest = ends(), toInset = rightToLeft ? inset : width - inset
        #expect(near(rest.detail, toInset) && near(rest.title, rightToLeft ? toInset + time : toInset - time), "\(direction): at rest the lines end at \(rest)")
        #expect(cell.actions.isHidden, "\(direction): the actions show at rest")
        let states: [(String, () -> Void)] = [
            ("under the pointer", { Hover.put(over: row, true) }),
            ("chosen", {
                Hover.put(over: row, false)
                list.choose("row")
            }),
            ("chosen with the keys", { window.makeFirstResponder(list) }),
        ]
        for (state, put) in states {
            put()
            list.layoutSubtreeIfNeeded()
            let actions = inList(cell.actions), first = try #require(cell.actions.views.first as? SailButton)
            let start = first.alignmentRect(forFrame: first.frame)
            #expect(!cell.actions.isHidden && actions.intersects(inList(words)), "\(direction), \(state): the actions at \(actions) are not over the words")
            #expect(near(rightToLeft ? actions.minX : actions.maxX, toInset), "\(direction), \(state): the actions end at \(actions)")
            #expect(near(actions.minY, Look.hairline) && near(actions.maxY, row.bounds.maxY), "\(direction), \(state): the backing stands \(actions) in a row of \(row.bounds)")
            #expect(near(rightToLeft ? cell.actions.bounds.maxX - start.maxX : start.minX, RowActions.backingRoom), "\(direction), \(state): the first action at \(start) in \(cell.actions.bounds)")
            let shown = ends(), edge = rightToLeft ? Double(actions.maxX) + gap : Double(actions.minX) - gap
            #expect(near(shown.title, edge) && near(shown.detail, edge), "\(direction), \(state): the lines end at \(shown), the backing's gap at \(edge)")
            #expect(words.fittedTitle.string.hasSuffix("\u{2026}") && words.fittedDetail.string.hasSuffix("\u{2026}"), "\(direction), \(state): \(words.fittedTitle.string) / \(words.fittedDetail.string)")
        }
        #expect((cell.actions.views.first as? SailButton)?.keyEquivalent == "\r", "\(direction): the chosen row's primary has no ⏎ with the keys")
    }

    /// A title whole at rest but cut before its row's actions under the pointer is said whole on
    /// hover then, as any cut title is, and not once the pointer leaves.
    @Test func aTitleCutByItsRowsActionsIsSaidOnHover() throws {
        let shows = TwoLineRow(title: "Claude, for Ada, wants to run npm run deploy in docs", time: "4 min", detail: "# app · Question")
        let (list, words) = try Self.listed(shows, width: 440, actions: Self.answered)
        let row = try #require(list.rowView(atRow: 0, makeIfNecessary: false))
        try #require(words.tip == nil && words.fittedTitle.string == shows.title, "the title is cut at rest: \(words.fittedTitle.string)")
        Hover.put(over: row, true)
        list.layoutSubtreeIfNeeded()
        #expect(words.fittedTitle.string.hasSuffix("\u{2026}") && words.tip == shows.title, "under the pointer: \(words.fittedTitle.string), said \(words.tip ?? "nothing")")
        Hover.put(over: row, false)
        list.layoutSubtreeIfNeeded()
        #expect(words.tip == nil && words.fittedTitle.string == shows.title, "the pointer gone: \(words.fittedTitle.string)")
    }

    /// Under the pointer, a row's actions' backing covers its trailing column, its time, whole, never
    /// cutting it mid-word: it starts at or before it, the gap before it, for a row with a time alone
    /// (its ⋯ far narrower) and for one with a glyph whose word is long (said on hover, so it takes
    /// no column), and a row's inner gap before a cluster wider than that column (Allow and ⋯).
    /// Right to left, mirrored.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aRowsActionsCoverItsTrailingColumnWhole(_ direction: NSUserInterfaceLayoutDirection) throws {
        let menu = [SailList.Action("Copy Link", onRow: false) {}, SailList.Action("Mark as Unread", onRow: false) {}]
        let timeOnly = TwoLineRow(title: String(repeating: "Ship the onboarding checklist ", count: 3), time: "59 min", detail: "Grace: Pushed the copy changes.")
        let stated = TwoLineRow(
            title: "Deploy the docs site", time: "45 min", detail: "Grace: Claude wants to run a command.", status: Status(.waiting, said: "Waits on Maximiliana Featherstonehaugh-Okonkwo")
        )
        let rightToLeft = direction == .rightToLeft
        for (name, shows, actions, clusterWider) in [("a time alone", timeOnly, menu, false), ("a glyph with a long word", stated, menu, false), ("a wider cluster", Self.overflowing, Self.answered, true)] {
            let (list, content) = try Self.listed(shows, width: 440, actions: actions, direction: direction)
            let row = try #require(list.rowView(atRow: 0, makeIfNecessary: false))
            let cell = try #require(content.superview as? RowCell)
            Hover.put(over: row, true)
            list.layoutSubtreeIfNeeded()
            let words = content.convert(content.bounds, to: list), backing = cell.actions.convert(cell.actions.bounds, to: list)
            let time = Double(NSAttributedString(string: shows.time, attributes: [.font: NSFont.digits(TwoLineRowMeasure.time)]).size().width)
            let column = time + TwoLineRowMeasure.gap
            #expect(near(content.trailingColumn, column), "\(direction), \(name): the column is \(content.trailingColumn)")
            let cluster = cell.actions.fittingWidth + RowActions.backingRoom
            let reach = rightToLeft ? Double(backing.maxX - words.minX) : Double(words.maxX - backing.minX)
            #expect(!cell.actions.isHidden && reach >= column - 0.5, "\(direction), \(name): the backing reaches \(reach) pt in, the column is \(column) pt")
            #expect(near(reach, clusterWider ? cluster : column) && (cluster > column) == clusterWider, "\(direction), \(name): the backing reaches \(reach) pt in, the column \(column), the cluster \(cluster)")
        }
    }

    /// Where the actions lie over the row, every pixel between the row's words and the first action
    /// is the row's own colour, the hover fill or the chosen tile on the surface, and the words under
    /// it never show; with the list on another ground (the panel) it is still that colour: opaque.
    /// At rest the words are there.
    @Test(arguments: ["light", "dark"], [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aRowsActionsAreBackedInTheRowsOwnColour(_ name: String, _ direction: NSUserInterfaceLayoutDirection) throws {
        let look = name == "dark" ? Look.dark : .light
        for (groundName, ground) in [("the surface", look.surface), ("the panel", look.panel), ("the chrome", look.chrome)] {
            let (_, backdrop, list, row, cell) = try Self.overflowing(direction, look: look, on: ground)
            func gap() -> NSRect {
                list.layoutSubtreeIfNeeded()
                let actions = cell.actions.convert(cell.actions.bounds, to: list), room = RowActions.backingRoom
                return NSRect(x: direction == .rightToLeft ? actions.maxX - room : actions.minX, y: Look.hairline, width: room, height: Double(row.bounds.height) - Look.hairline)
            }
            let bare = ControlsTests.swatch(NSColor(Tint(ground)), [], scale: 2)
            #expect(try Self.pixels(backdrop, in: gap()).contains { !$0.near(bare) }, "\(name), \(direction), on \(groundName): no words under the actions' place at rest")
            for (state, fill, put) in [("under the pointer", look.fillHover, { Hover.put(over: row, true) }), ("chosen", look.fillChosen, { list.choose("row") })] as [(String, Tint, () -> Void)] {
                put()
                let gap = gap(), solid = ControlsTests.swatch(NSColor(Tint(look.surface)), [NSColor(fill)], scale: 2), seen = try Self.pixels(backdrop, in: gap)
                #expect(
                    !seen.isEmpty && seen.allSatisfy { $0.near(solid) },
                    "\(name), \(direction), on \(groundName), \(state): \(seen.filter { !$0.near(solid) }.count) of \(seen.count) pixels in \(gap) are not the row's \(solid)"
                )
            }
        }
    }

    /// A working row in a list in a window turns its glyph's arc while it shows; a row made over for another thread lets the row
    /// it was go out of the window, which stops it, and the new row's glyph says its own state, still; a working row scrolled
    /// out of the list's rows, the list let go, turns no more.
    @Test func aListsWorkingRowTurnsOnlyWhileItIsThere() throws {
        let working = TwoLineRow(title: "Fix the flaky upload test", time: "1 min", detail: "Ada: on it", status: Status(.working, said: "Working"), keepsGlyphSlot: true)
        let moving = Motion(reduced: false), (list, cell) = try Self.listed(working, width: 440, motion: moving)
        let window = TestWindow(contentRect: list.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = Backdrop(NSColor(Tint(Look.light.surface)), holding: list)
        cell.glyph.windowShows = { _ in true }
        #expect(cell.glyph.isTurning && cell.glyph.window === window)
        let quiet = TwoLineRow(title: "Write the release notes", time: "2 d", detail: "Grace: Merged.", status: Status(.done, said: "Done"), keepsGlyphSlot: true)
        list.apply([.item(TwoLineRowCell.item(id: "row", quiet, look: .light, motion: moving))], changed: ["row"])
        list.layoutSubtreeIfNeeded()
        let view = try #require(list.rowView(atRow: 0, makeIfNecessary: true))
        view.layoutSubtreeIfNeeded()
        let now = try #require(Self.views(in: view).compactMap { $0 as? TwoLineRowCell }.first)
        #expect(now !== cell && now.glyph.status == Status(.done, said: "Done") && !now.glyph.isTurning)
        #expect(cell.window == nil && !cell.glyph.isTurning, "the row it was turns on out of sight")
        list.apply([], changed: [])
        list.layoutSubtreeIfNeeded()
        #expect(now.window == nil)
    }

    final class Presses: NSObject {
        var count = 0

        @objc func press(_: Any?) {
            count += 1
        }
    }

    static let facts = BoardCardFacts(title: "Fix the flaky sign-in test", claimant: "Claude, for Ada", state: .working)

    /// A card answers the pointer and a press as a pointer button does, and its click; disabled, it
    /// is dimmed and answers neither; chosen, on the chosen tile. Each drawn so.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aBoardCardIsFilledAsItsStateSays(_ name: String, _ look: Look) throws {
        let presses = Presses()
        let card = BoardCard(Self.facts, look: look, target: presses, action: #selector(Presses.press(_:)))
        card.frame = NSRect(x: 0, y: 0, width: 260, height: card.height(at: 260))
        let canvas = NSColor(Tint(look.surface)), middle = NSPoint(x: 130, y: 6)
        func fill() -> [Double] {
            ControlsTests.colour(card, on: canvas, at: middle, scale: 2)
        }
        let bare = ControlsTests.swatch(canvas, [], scale: 2)
        #expect(fill().near(bare), "\(name): a card is filled at rest")
        Hover.put(over: card, true)
        #expect(card.drawnState == BoardCardState(hovered: true) && ControlsTests.tells(fill(), ControlsTests.swatch(canvas, [NSColor(look.fillHover)], scale: 2), from: bare), "\(name): hover")
        card.highlight(true)
        #expect(card.drawnState.pressed && ControlsTests.tells(fill(), ControlsTests.swatch(canvas, [NSColor(look.fillPressed)], scale: 2), from: bare), "\(name): pressed")
        card.highlight(false)
        Hover.put(over: card, false)
        card.chosen = true
        #expect(ControlsTests.tells(fill(), ControlsTests.swatch(canvas, [NSColor(look.fillChosen)], scale: 2), from: bare), "\(name): chosen")
        ControlsTests.press(card)
        #expect(presses.count == 1)
        card.chosen = false
        card.isEnabled = false
        Hover.put(over: card, true)
        #expect(card.drawnState.pending && fill().near(bare) && card.glyph.alphaValue == CGFloat(Look.dim), "\(name): disabled")
        ControlsTests.press(card)
        #expect(presses.count == 1, "a disabled card was pressed")
    }

    /// A title takes one line or two, never more: cut at the end of its second, said whole on hover.
    @Test func aBoardCardsTitleTakesAtMostTwoLines() {
        let short = BoardCard(Self.facts, look: .light, target: nil, action: nil)
        let long = BoardCard(BoardCardFacts(title: String(repeating: "Migrate the billing service ", count: 6), claimant: nil, state: .quiet), look: .light, target: nil, action: nil)
        let line = BoardCardMeasure.title.lineHeight
        #expect(near(long.height(at: 260) - short.height(at: 260), line), "\(long.height(at: 260)) against \(short.height(at: 260))")
        #expect(short.height(at: 260) == 2 * (BoardCardMeasure.padding + Look.hairline) + line + BoardCardMeasure.between + BoardCardMeasure.foot.lineHeight)
        long.frame = NSRect(x: 0, y: 0, width: 260, height: long.height(at: 260))
        short.frame = NSRect(x: 0, y: 0, width: 260, height: short.height(at: 260))
        #expect(long.titleCut && long.tip == long.facts.title && !short.titleCut && short.tip == nil)
        #expect(long.fittedClaim.string == "Unclaimed")
    }

    /// A card carries its agent's glyph at its trailing top, centred on its title's first line, its word on hover and as the card's
    /// value to VoiceOver, its title's lines ending a row's gap before it; a card whose agent is at rest carries none and its title
    /// runs to its padding; its claim runs to its padding either way. Right to left, mirrored.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aBoardCardCarriesItsAgentsGlyphAtItsTrailingTop(_ direction: NSUserInterfaceLayoutDirection) {
        let inset = BoardCardMeasure.padding + Look.hairline, side = StatusGlyph.side, rightToLeft = direction == .rightToLeft
        let needs = BoardCardFacts(title: "Deploy the docs site", claimant: "In progress · Grace", state: .needsYou)
        let card = BoardCard(needs, look: .light, motion: Motion(reduced: true), target: nil, action: nil)
        card.userInterfaceLayoutDirection = direction
        card.frame = NSRect(x: 0, y: 0, width: 260, height: card.height(at: 260))
        card.layoutSubtreeIfNeeded()
        let top = inset + ((BoardCardMeasure.title.lineHeight - side) / 2).rounded(.down)
        #expect(card.glyph.frame == NSRect(x: rightToLeft ? inset : 260 - inset - side, y: top, width: side, height: side), "\(direction): the glyph at \(card.glyph.frame)")
        #expect(!card.glyph.isHidden && card.glyph.status == Status(.needsYou, said: "Needs you") && card.glyph.tip == "Needs you")
        #expect(card.accessibilityValue() as? String == "Needs you")
        #expect(card.titleWidth(260) == 260 - 2 * inset - side - BoardCardMeasure.glyphGap && BoardCardMeasure.glyphGap == RowStyle.gap)
        let states: [ThreadState] = [.working, .needsYou, .waiting(on: "Grace"), .paused, .quiet, .done]
        #expect(states.map { BoardCard(BoardCardFacts(title: "t", claimant: nil, state: $0), look: .light, target: nil, action: nil).glyph.status?.glyph } == [.working, .needsYou, .waiting, .paused, nil, nil])
        let quiet = BoardCard(BoardCardFacts(title: "Ship the onboarding checklist", claimant: nil, state: .done), look: .light, target: nil, action: nil)
        quiet.frame = NSRect(x: 0, y: 0, width: 260, height: quiet.height(at: 260))
        #expect(quiet.glyph.isHidden && quiet.titleWidth(260) == 260 - 2 * inset && quiet.accessibilityValue() == nil, "its column says done; its card says nothing more")
        let claimed = BoardCard(BoardCardFacts(title: "t", claimant: String(repeating: "Codex, for Maximiliana ", count: 4), state: .working), look: .light, target: nil, action: nil)
        claimed.frame = NSRect(x: 0, y: 0, width: 260, height: claimed.height(at: 260))
        #expect(claimed.fittedClaim.string.hasSuffix("\u{2026}") && Double(claimed.fittedClaim.size().width) <= 260 - 2 * inset + 0.5 && Double(claimed.fittedClaim.size().width) > 260 / 2)
    }

    static let ask = AskFacts(about: "Claude, for Ada · wants to run a command", body: .words("Run npm run deploy in docs?"), buttons: [
        CardButton(title: "Allow", kind: .primary, decision: .allow, trailing: false), CardButton(title: "Always Allow", kind: .secondary, decision: .allowAlways, trailing: false),
        CardButton(title: "Don’t allow", kind: .quiet, decision: .deny, trailing: true),
    ], state: .open)

    /// A press on a button gives its answer; while this Mac's answer is on its way, its button
    /// stays down and the others take no press, and no second answer goes; answered, the buttons go
    /// and its sentence says what came of it.
    @Test func anAsksButtonsGiveTheirDecisions() throws {
        var answered: [ChatAnswer] = []
        let card = AskCard(Self.ask, look: .light, mono: try ControlsTests.mono()) { answered.append($0) }
        card.frame = NSRect(x: 0, y: 0, width: 420, height: card.height(at: 420))
        card.layoutSubtreeIfNeeded()
        #expect(card.buttons.map(\.title) == ["Allow", "Always Allow", "Don’t allow"] && card.sentence.isHidden)
        ControlsTests.press(card.buttons[2])
        #expect(answered == [.deny(nil)])
        card.show(.sending(.allow))
        #expect(card.buttons.map(\.held) == [true, false, false] && card.buttons.map(\.isEnabled) == [true, false, false])
        ControlsTests.press(card.buttons[0])
        #expect(answered == [.deny(nil)], "a second answer went while the first was on its way")
        card.show(.answered("Ada allowed it."))
        #expect(card.buttons.allSatisfy(\.isHidden) && !card.sentence.isHidden)
        #expect(card.height(at: 420) < AskCard(Self.ask, look: .light, mono: try ControlsTests.mono()) { _ in }.height(at: 420), "the buttons' line is still counted")
    }

    /// Each ask's lead answer is the primary, ink, in both looks: `inverse` under `on-inverse` at rest, no flare anywhere on the card;
    /// a question's Answer, off until every question has an answer, on `well-2` in `ink-3` as the primary's off state, never a
    /// dimmed ink.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func anAsksLeadAnswerIsThePrimaryInInk(_ name: String, _ look: Look) throws {
        let mono = try ControlsTests.mono()
        let asked = ChatItem.Asked(question: "Which region?", choices: [.init(label: "eu-west-1")])
        let asks: [AskFacts] = [
            AskFacts(about: "Claude · wants to run a command", body: .words("Run it?"), buttons: CardButton.offered(.permission, always: true), state: .open),
            AskFacts(about: "Codex · has a plan", body: .words("Move it."), buttons: CardButton.offered(.plan, always: false), state: .open),
        ]
        for facts in asks {
            let card = AskCard(facts, look: look, mono: mono) { _ in }
            let lead = try #require(card.buttons.first)
            #expect(lead.kind == .primary && lead.paint.fill == Tint(look.inverse) && lead.paint.label == Tint(look.onInverse), "\(name) \(lead.title): \(lead.paint)")
            let drawn = marks(in: card)
            #expect(!drawn.contains(.accentFill) && drawn.filter { $0 == .inverseFill }.count == 1, "\(name) \(lead.title): \(drawn)")
        }
        let question = AskCard(AskFacts(about: "Claude · has a question", body: .questions([asked]), buttons: CardButton.offered(.question, always: false), state: .open), look: look, mono: mono) { _ in }
        let answer = try #require(question.buttons.first)
        #expect(answer.kind == .primary && !answer.isEnabled, "\(name): Answer is on before the question has an answer")
        #expect(answer.paint.fill == look.fillWellStrong && answer.paint.label == look.textTertiary && answer.paint.opacity == 1, "\(name): \(answer.paint)")
        #expect(!marks(in: question).contains(.accentFill) && marks(in: question).contains(.offPrimary), "\(name): \(marks(in: question))")
    }

    /// Wide, its buttons stand on one line, the trailing one at the end; narrow, the trailing one on
    /// a line of its own and its head wrapping whole, never cut; right to left, the leading ones from the right.
    @Test func anAskCardsButtonsWrapWhereItIsNarrow() throws {
        let card = AskCard(Self.ask, look: .light, mono: try ControlsTests.mono()) { _ in }
        func laid(_ width: Double) -> [NSRect] {
            card.frame = NSRect(x: 0, y: 0, width: width, height: card.height(at: width))
            card.layoutSubtreeIfNeeded()
            return card.buttons.map { $0.alignmentRect(forFrame: $0.frame) }
        }
        let wide = laid(420), inset = AskCardMeasure.padding + Look.hairline
        #expect(Set(wide.map(\.minY)).count == 1 && near(wide[0].minX, inset) && near(wide[2].maxX, 420 - inset), "\(wide)")
        #expect(card.tip == nil)
        let narrow = laid(260)
        #expect(near(narrow[0].minY, narrow[1].minY) && narrow[2].minY > narrow[0].minY && near(narrow[2].maxX, 260 - inset), "\(narrow)")
        #expect(card.head.string == Self.ask.about && card.head.frame.height > AskCardMeasure.head.lineHeight)
        card.userInterfaceLayoutDirection = .rightToLeft
        let mirrored = laid(420)
        #expect(near(mirrored[0].maxX, 420 - inset) && near(mirrored[2].minX, inset), "\(mirrored)")
        #expect(near(card.question.frame.minX, inset))
    }

    /// A row's time is set in digits of one width (`NSFont.digits`), as every count and time is: a two-line row's time column is as
    /// wide for "11 min" as for "88 min", so a time that changes in place keeps its column.
    @Test func aRowsTimeIsSetInDigitsOfOneWidth() {
        let thread = ["11 min", "88 min"].map { TwoLineRowCell(TwoLineRow(title: "t", time: $0, detail: "d"), look: .light).trailingColumn }
        #expect(thread[0] == thread[1], "the time's column is \(thread) in a two-line row")
    }
}
