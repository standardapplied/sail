import AppKit
import SailAPI
import SailChat
@testable import SailControls
import SailKitTestSupport
import SailLook
import Testing

/// A thread's header line, its drawers' headers, its controls in the band, its conversation's rows and an ask's questions, each laid
/// out offscreen (no window ordered in) and put in its states through what it takes: its facts, its width, its direction, a choice
/// made, a button's click.
@MainActor @Suite struct ThreadComponentsTests {
    init() {
        ExitWatch.install()
    }

    static let long = String(repeating: "Move the billing consumers to the event stream ", count: 3)
    static let owner = ThreadHeaderFacts(title: long, restricted: true, parts: ThreadPart.offered(owner: true))
    static let ada = ThreadTask(said: "In progress · Ada", offers: [.moveToReview, .moveToDone, .release])

    static func header(
        _ facts: ThreadHeaderFacts = owner, status: Status? = nil, said: String = "Working · In progress · Ada", width: Double = 640, direction: NSUserInterfaceLayoutDirection = .leftToRight
    ) throws -> ThreadHeader {
        let header = ThreadHeader(facts, status: status, look: .light, mono: try ControlsTests.mono())
        header.said = said
        header.userInterfaceLayoutDirection = direction
        header.frame = NSRect(x: 0, y: 0, width: width, height: ThreadHeaderMeasure.height)
        header.layoutSubtreeIfNeeded()
        return header
    }

    /// The header line is one quiet row of words, in the small style and the secondary ink, after the glyph's place; it holds no
    /// button but its channel's, which shows only where it is given a channel, `# app`, before the title. A restricted thread's lock follows the words and says on hover who reads the thread; an open thread has none. Made for
    /// a new thread it says its facts' title until it is told otherwise.
    @Test func theHeaderLineSaysWhatTheThreadIsDoingAndHoldsNoButton() throws {
        let header = try Self.header()
        #expect(header.words.stringValue == "Working · In progress · Ada" && header.subviews.allSatisfy { !($0 is NSButton) || $0 === header.crumb } && header.crumb.isHidden)
        header.channel = "# app"
        header.layoutSubtreeIfNeeded()
        #expect(!header.crumb.isHidden && header.crumb.title == "# app" && header.crumb.frame.maxX < header.name.frame.minX, "the channel does not lead the title")
        let ink = header.words.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let font = header.words.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(ink == NSColor(Look.light.textSecondary) && font?.pointSize == CGFloat(TextStyle<TextFace.Sans>.small.size))
        let lock = try #require(header.lock)
        #expect(lock.tip == "Only its participants can read this thread" && lock.icon == .lock)
        #expect(near(lock.frame.minX - header.words.frame.maxX, ThreadHeaderMeasure.lockGap), "the lock stands \(lock.frame) after the words \(header.words.frame)")
        let member = try Self.header(ThreadHeaderFacts(title: "Fix the flaky upload test"))
        #expect(member.lock == nil)
        let composing = ThreadHeader(ThreadHeaderFacts(title: "New thread"), look: .light, mono: try ControlsTests.mono())
        #expect(composing.name.stringValue == "New thread" && composing.words.isHidden && composing.glyph.isHidden)
        header.said = "Needs you"
        #expect(header.words.stringValue == "Needs you")
    }

    /// The glyph leads, saying its state's word on hover and to VoiceOver as the value of an image named Status; with no state it
    /// shows nothing, and its place is kept, so the words stand where they always do; a new state is said in place.
    @Test func theGlyphSaysTheStateAndKeepsItsPlace() throws {
        let working = try Self.header(status: Status(.working, stage: .inProgress))
        let glyph = working.glyph
        #expect(!glyph.isHidden && glyph.status?.glyph == .working && glyph.tip == "Working")
        #expect(glyph.accessibilityRole() == .image && glyph.accessibilityLabel() == "Status" && glyph.accessibilityValue() as? String == "Working")
        #expect(near(glyph.frame.minX, ThreadHeaderMeasure.leading) && near(glyph.frame.width, StatusGlyph.side) && near(glyph.frame.midY, ThreadHeaderMeasure.height / 2))
        let off = try Self.header()
        #expect(off.glyph.isHidden && off.glyph.tip == nil && off.glyph.accessibilityValue() == nil)
        #expect(near(off.name.frame.minX, working.name.frame.minX) && near(working.name.frame.minX, ThreadHeaderMeasure.leading + ThreadHeaderMeasure.glyph + ThreadHeaderMeasure.glyphGap))
        working.status = Status(.waiting(on: "Grace"), stage: .inReview)
        #expect(glyph.status?.glyph == .waiting && glyph.tip == "Waits on Grace" && glyph.accessibilityValue() as? String == "Waits on Grace")
        working.status = Status(.quiet, stage: .inReview)
        #expect(glyph.status == Status(.inReview, said: "In review") && glyph.tip == "In review")
        working.status = Status(.paused, stage: .inProgress)
        #expect(glyph.status?.glyph == .paused && glyph.tip == "Paused" && glyph.accessibilityValue() as? String == "Paused")
        working.status = nil
        #expect(glyph.isHidden)
    }

    /// At every width, in both directions, restricted or not: nothing leaves the row or overlaps; the words are cut at their end and
    /// said whole on hover where the row is short, and the lock follows them inside the trailing edge.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aShortRowCutsTheWordsAndKeepsTheLock(_ direction: NSUserInterfaceLayoutDirection) throws {
        let said = "Waiting on Maximiliana · " + Self.long
        for facts in [Self.owner, ThreadHeaderFacts(title: "t")] {
            for width in stride(from: 120.0, through: 900, by: 9) {
                let header = try Self.header(facts, status: Status(.working, stage: .inProgress), said: said, width: width, direction: direction)
                let shown = [("glyph", header.glyph), ("words", header.words), ("lock", header.lock)].compactMap { name, view in view.map { (name, $0.frame) } }
                for (index, (name, frame)) in shown.enumerated() {
                    #expect(header.bounds.contains(frame), "\(width) pt \(direction): \(name) \(frame) leaves the row")
                    for (other, beside) in shown.dropFirst(index + 1) {
                        #expect(frame.intersection(beside).width < 0.5, "\(width) pt: \(name) \(frame) overlaps \(other) \(beside)")
                    }
                }
                let whole = Double(header.words.cell?.cellSize.width ?? 0).rounded(.up)
                if Double(header.words.frame.width) < whole - 0.5 { #expect(header.words.tip == said, "\(width) pt: the cut words are not said on hover") }
                let end = direction == .rightToLeft ? Double((header.lock?.frame ?? header.words.frame).minX) : width - Double((header.lock?.frame ?? header.words.frame).maxX)
                #expect(end >= ThreadHeaderMeasure.trailing - 0.5, "\(width) pt: it ends \(end) pt from the edge")
            }
        }
    }

    static func actions() throws -> ThreadActions {
        let made = ThreadActions(look: .light, mono: try ControlsTests.mono())
        made.drawers = [.terminal, .files]
        made.task = Self.ada
        return made
    }

    /// The band's controls: the owner's Files and Terminal, quiet small icon buttons saying on hover what they open and the key that
    /// does (⌥⌘F, ⌥⌘T), a press of each passed on; then ⋯; anyone else's thread ⋯ alone, a thread not read none.
    @Test func theBandsControlsAreTheOwnersFilesAndTerminalThenMore() throws {
        var opened: [ThreadPart] = []
        let actions = try Self.actions()
        actions.onOpen = { opened.append($0) }
        #expect(actions.buttons.map(\.title) == ["Files", "Terminal", "More"])
        let files = actions.files, terminal = actions.terminal
        #expect(terminal.icon == .terminal && files.icon == .folder && actions.more.icon == .more && terminal.kind == .quiet && terminal.size == ButtonSize.small)
        #expect(terminal.tip == "Terminal" && files.tip == "Files" && terminal.accessibilityLabel() == "Terminal" && actions.more.tip == "More")
        #expect(terminal.shortcutWords == "⌥⌘T" && files.shortcutWords == "⌥⌘F")
        #expect(ThreadPart.terminal.keys?.key == "t" && ThreadPart.files.keys?.key == "f" && ThreadPart.terminal.keys?.modifiers == [.option, .command] && ThreadPart.conversation.keys == nil)
        terminal.performClick(nil)
        files.performClick(nil)
        #expect(opened == [.terminal, .files])
        actions.drawers = []
        #expect(actions.buttons == [actions.more] && files.isHidden && terminal.isHidden)
        actions.task = nil
        #expect(actions.buttons.isEmpty && actions.more.isHidden)
    }

    /// While Sail does not ask the server, Files and Terminal are off, each saying why on hover and to VoiceOver; one that shows is
    /// held, on to VoiceOver, and stays pressable, to close it; both may show at once. A thread with no computer yet is no reason:
    /// its buttons stay on.
    @Test func notConnectedTurnsTheButtonsOffAndTheShownOnesAreHeld() throws {
        let actions = try Self.actions(), terminal = actions.terminal, files = actions.files
        #expect(terminal.isEnabled && terminal.why == nil && !terminal.held && terminal.accessibilitySubrole() == .toggle && terminal.accessibilityValue() as? Int == 0)
        actions.off = .notConnected(nil)
        #expect(!terminal.isEnabled && !files.isEnabled && terminal.why == "Terminal: not connected" && files.why == "Files: not connected")
        #expect(terminal.tip == "Terminal: not connected" && terminal.accessibilityHelp() == "Terminal: not connected")
        actions.shown = [.files]
        #expect(files.held && files.isEnabled && files.why == nil && files.accessibilityValue() as? Int == 1 && !terminal.isEnabled && !terminal.held)
        actions.off = .notConnected("Signed out")
        #expect(!terminal.isEnabled && terminal.why == "Terminal: signed out" && files.isEnabled && files.held)
        actions.off = nil
        actions.shown = [.terminal, .files]
        #expect(terminal.held && files.held && terminal.accessibilityValue() as? Int == 1 && files.accessibilityValue() as? Int == 1)
        actions.shown = []
        #expect(!terminal.held && !files.held)
    }

    /// ⋯ is what the person may do with the task, its menu in groups, those taking it away apart, each choice passed on: Add to Board
    /// off the board; off where it offers nothing; in flight under the write's word with no menu while a write of the task is under
    /// way; hung from its trailing corner, as it stands at the window's end.
    @Test func moreIsWhatThePersonMayDoWithTheTask() throws {
        var chose: [TaskOffer] = []
        let actions = try Self.actions(), more = actions.more
        actions.task = ThreadTask(said: nil, offers: [.addToBoard])
        actions.onTask = { chose.append($0) }
        #expect(!more.isHidden && more.isEnabled && more.menu?.items.map(\.title) == ["Add to Board"])
        more.menu?.performActionForItem(at: 0)
        actions.task = ThreadTask(said: "In progress · Grace", offers: [.moveToReview, .release, .drop])
        let menu = try #require(more.menu)
        #expect(menu.items.map { $0.isSeparatorItem ? "|" : $0.title } == ["Move to In review", "|", "Release", "|", "Drop"])
        menu.performActionForItem(at: 2)
        #expect(chose == [.addToBoard, .release])
        actions.task = ThreadTask(said: "Done", offers: [])
        #expect(!more.isEnabled && more.menu == nil && !more.isHidden)
        actions.task = ThreadTask(said: "Ready", offers: [.claim], busy: TaskOffer.claim.busy)
        #expect(more.busyWord == "Claiming" && more.menu == nil && more.accessibilityLabel() == "Claiming, busy")
        #expect(ThreadTask(said: "Ready", offers: [], busy: "Claiming").words == "Claiming" && ThreadTask(said: "Ready", offers: []).words == "Ready")
        actions.task = ThreadTask(said: "In progress · Ada", offers: [.release])
        #expect(more.busyWord == nil && more.menu?.items.map(\.title) == ["Release"])
        #expect(more.target === actions && more.action != #selector(MenuOpener.open(_:)), "⋯ hangs its menu from its trailing corner")
    }

    /// The owner's ⋯ holds the computer's items in a group of their own after the task's: Stop computer while it runs and Delete
    /// computer, in the error's ink, while it is stopped, each passed on; alone off the board; while one is under way it alone, off,
    /// saying so, and passing nothing on; nothing while the computer has none, starts or failed, or while Sail may not ask for it.
    @Test func theOwnersMoreHoldsTheComputersItemsAfterTheTasks() throws {
        var chose: [ComputerOffer] = []
        let actions = try Self.actions()
        actions.onComputer = { chose.append($0) }
        actions.computer = [ComputerItem(.stop)]
        let menu = try #require(actions.more.menu)
        #expect(menu.items.map { $0.isSeparatorItem ? "|" : $0.title } == ["Move to In review", "Move to Done", "|", "Release", "|", "Stop computer"])
        menu.performActionForItem(at: 5)
        actions.computer = [ComputerItem(.delete)]
        let deleting = try #require(actions.more.menu), delete = try #require(deleting.items.last)
        #expect(delete.title == "Delete computer" && delete.attributedTitle != nil, "Delete is in the error's ink")
        deleting.performActionForItem(at: deleting.items.count - 1)
        #expect(chose == [.stop, .delete])
        actions.task = ThreadTask(said: nil, offers: [])
        #expect(actions.more.menu?.items.map(\.title) == ["Delete computer"] && actions.more.isEnabled, "off the board ⋯ holds the computer's alone")
        actions.computer = [ComputerItem(.stop, enabled: false)]
        let stopping = try #require(actions.more.menu)
        #expect(stopping.items.map(\.title) == ["Stopping computer"] && (stopping.items[0].target as? any NSMenuItemValidation)?.validateMenuItem(stopping.items[0]) == false)
        stopping.performActionForItem(at: 0)
        #expect(chose == [.stop, .delete], "an item off passes nothing on")
        actions.computer = []
        #expect(actions.more.menu == nil && !actions.more.isEnabled)
    }

    /// What the owner is offered of the computer, for every state it may be in, every stop or delete under way and whether Sail may
    /// ask for it.
    @Test func theComputersItemsFollowItsStateWhatIsUnderWayAndWhetherSailMayAsk() {
        for running in [false, true] {
            for stopped in [false, true] where !(running && stopped) {
                for ending in [ComputerOffer?.none, .stop, .delete] {
                    for free in [false, true] {
                        let offered = ComputerItem.offered(running: running, stopped: stopped, ending: ending, free: free)
                        let wanted: [ComputerItem] = if let ending { [ComputerItem(ending, enabled: false)] } else if !free { [] } else if running { [ComputerItem(.stop)] } else if stopped { [ComputerItem(.delete)] } else { [] }
                        #expect(offered == wanted, "running \(running) stopped \(stopped) ending \(String(describing: ending)) free \(free)")
                    }
                }
            }
        }
        #expect(ComputerOffer.allCases.map(\.title) == ["Stop computer", "Delete computer"] && ComputerOffer.allCases.map(\.busy) == ["Stopping computer", "Deleting computer"])
        #expect(ComputerItem(.stop).title == "Stop computer" && ComputerItem(.delete, enabled: false).title == "Deleting computer")
    }

    /// The glyph is drawn in its inks at its 16 pt: needs-you's disc in the accent with its bar cut out, through which what it stands
    /// on shows; a ring's middle bare; a stage under way filled on its right half.
    @Test func theGlyphIsDrawnInItsInksWithItsCutsOpen() throws {
        let base = NSColor.white, look = Look.light, middle = StatusGlyph.side / 2
        func colour(_ glyph: StatusGlyph, at point: NSPoint) -> [Double] {
            let view = StatusGlyphView(Status(glyph, said: "x"), look: look, motion: Motion(reduced: true))
            view.frame = NSRect(x: 0, y: 0, width: StatusGlyph.side, height: StatusGlyph.side)
            return ControlsTests.colour(view, on: base, at: point, scale: 2)
        }
        let white = [255.0, 255, 255], accent = ControlsTests.swatch(base, [NSColor(Tint(look.accent))], scale: 2), ink = ControlsTests.swatch(base, [NSColor(look.textSecondary)], scale: 2)
        #expect(ControlsTests.tells(colour(.needsYou, at: NSPoint(x: middle, y: 5.8)), white, from: accent), "the bar is not cut out")
        #expect(ControlsTests.tells(colour(.needsYou, at: NSPoint(x: middle - 3.5, y: middle)), accent, from: white), "the disc is not the accent")
        #expect(colour(.ready, at: NSPoint(x: middle, y: middle)).near(white), "a ring's middle is filled")
        #expect(ControlsTests.tells(colour(.inProgress, at: NSPoint(x: middle + 1.5, y: middle + 0.5)), ink, from: white), "in progress is not filled on its right")
        #expect(colour(.inProgress, at: NSPoint(x: middle - 1.5, y: middle + 0.5)).near(white), "in progress is filled on its left")
    }

    /// A spinner turns only while it can be seen: in a window, neither it nor what holds it hidden.
    @Test func theSpinnerTurnsOnlyWhileItCanBeSeen() {
        let motion = Motion.shared, was = motion.reduced
        defer { motion.reduced = was }
        motion.reduced = false
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: true)
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 40)), spinner = Spinner(look: .light)
        holder.addSubview(spinner)
        #expect(!spinner.ring.isTurning, "it turns in no window")
        window.contentView?.addSubview(holder)
        #expect(spinner.ring.isTurning)
        holder.isHidden = true
        #expect(!spinner.ring.isTurning, "what holds it hidden, as a page is")
        holder.isHidden = false
        #expect(spinner.ring.isTurning)
        spinner.isHidden = true
        #expect(!spinner.ring.isTurning, "hidden itself")
        spinner.isHidden = false
        #expect(spinner.ring.isTurning)
    }

    /// Working turns its arc on a layer of its own only while it can be seen: in a window on screen, neither it nor what holds it
    /// hidden, and motion not reduced; else it holds it still, drawn with the rest, its layer gone. No other glyph turns.
    @Test func workingTurnsOnlyWhileItCanBeSeen() throws {
        let moving = Motion(reduced: false), window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: true)
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        let view = StatusGlyphView(Status(.working, said: "Working"), look: .light, motion: moving)
        var shows = true
        view.windowShows = { _ in shows }
        view.frame = NSRect(x: 0, y: 0, width: 20, height: 20)
        holder.addSubview(view)
        #expect(!view.isTurning && !view.turning && !view.wantsLayer, "it turns in no window")
        window.contentView?.addSubview(holder)
        #expect(view.isTurning && view.wantsLayer && view.arc.superlayer === view.layer && view.arc.frame == view.face)
        moving.reduced = true
        #expect(!view.isTurning && view.arc.superlayer == nil && !view.wantsLayer, "motion reduced")
        moving.reduced = false
        #expect(view.isTurning)
        holder.isHidden = true
        #expect(!view.isTurning, "what holds it hidden, as a tab is")
        holder.isHidden = false
        #expect(view.isTurning)
        shows = false
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(!view.isTurning, "its window out of sight")
        shows = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(view.isTurning)
        holder.removeFromSuperview()
        #expect(!view.isTurning, "out of its window, as a row scrolled away is")
        window.contentView?.addSubview(holder)
        #expect(view.isTurning)
        view.status = Status(.ready, said: "Ready")
        #expect(!view.isTurning && view.arc.superlayer == nil, "made over for another state")
        view.status = Status(.working, said: "Working")
        #expect(view.isTurning)
        view.status = nil
        #expect(!view.isTurning && view.isHidden)
    }

    /// The state glyphs are drawn through `Draw.status` alone, which only the glyph's view, a board column's head and the gallery
    /// call: no other source draws one by hand. A glyph inside a row or a card is no accessibility element of its own, as its host
    /// speaks its word; the header's is, named Status.
    @Test func theStateGlyphsAreDrawnInOnePlace() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
        let callers = ["SailControls/StatusGlyphView.swift", "SailControls/BoardView.swift", "SailGallery/Entries/StatusGlyphsEntry.swift"]
        var found: [String] = []
        for target in ["SailControls", "SailShell", "SailGallery", "SailGallery/Entries", "Sail", "SailDrive"] {
            let directory = sources.appending(path: target)
            for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) where name.hasSuffix(".swift") {
                let text = try String(contentsOf: directory.appending(path: name), encoding: .utf8)
                if text.contains("Draw.status(") { found.append("\(target)/\(name)") }
                if "\(target)/\(name)" != "SailControls/StatusGlyphView.swift" {
                    #expect(!text.contains("glyph.parts"), "\(target)/\(name) draws a glyph's parts by hand")
                }
            }
        }
        #expect(found.sorted() == callers.sorted(), "Draw.status is called from \(found)")
        #expect(StatusGlyphView(Status(.working, said: "Working"), look: .light).isAccessibilityElement())
        #expect(!StatusGlyphView(Status(.working, said: "Working"), named: nil, look: .light).isAccessibilityElement())
        let row = TwoLineRowCell(TwoLineRow(title: "t", time: "now", detail: "d", status: Status(.working, said: "Working")), look: .light)
        let card = BoardCard(BoardCardFacts(title: "t", claimant: nil, state: .working), look: .light, target: nil, action: nil)
        let place = SidebarRowCell.channel(ChannelRow(name: "finance", agentsPaused: true), look: .light, mono: try ControlsTests.mono())
        #expect(!row.glyph.isAccessibilityElement() && !card.glyph.isAccessibilityElement() && place.glyph?.isAccessibilityElement() == false)
    }

    /// A window's own occlusion is what says whether it shows: a window never ordered in is not on screen, so nothing in it turns.
    @Test func aWindowNeverOrderedInTurnsNothing() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: true)
        let view = StatusGlyphView(Status(.working, said: "Working"), look: .light, motion: Motion(reduced: false))
        window.contentView?.addSubview(view)
        #expect(!window.occlusionState.contains(.visible) && !view.isTurning && !view.wantsLayer)
    }

    /// Every arc turns in step: one started at any time begins where the one clock's turn is, so a list of working rows turns as one.
    @Test func everyArcTurnsInStep() {
        let turn = StatusGlyph.turn
        #expect(StatusGlyphView.phase(at: 0) == 0 && abs(StatusGlyphView.phase(at: turn * 3 + 0.5) - 0.5) < 1e-9)
        #expect(abs(StatusGlyphView.phase(at: 1000.25) - 1000.25.truncatingRemainder(dividingBy: turn)) < 1e-9)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: true)
        let view = StatusGlyphView(Status(.working, said: "Working"), look: .light, motion: Motion(reduced: false))
        view.windowShows = { _ in true }
        window.contentView?.addSubview(view)
        let animation = view.arc.animation(forKey: StatusGlyphView.turnKey) as? CABasicAnimation
        #expect(animation?.duration == turn && animation?.repeatCount == .infinity && (animation?.timeOffset ?? -1) >= 0 && (animation?.timeOffset ?? turn) < turn)
    }

    /// Its parts drawn in their inks: failed's ring and cross in the error's ink; a wait on the person's dot in the accent inside a
    /// dashed ring; running's dot in the line's ink, its middle filled where a ring's is bare.
    @Test func theNewGlyphsAreDrawnInTheirInks() {
        let base = NSColor.white, look = Look.light, middle = StatusGlyph.side / 2
        func colour(_ glyph: StatusGlyph, at point: NSPoint) -> [Double] {
            let view = StatusGlyphView(Status(glyph, said: "x"), look: look, motion: Motion(reduced: true))
            view.frame = NSRect(x: 0, y: 0, width: StatusGlyph.side, height: StatusGlyph.side)
            return ControlsTests.colour(view, on: base, at: point, scale: 2)
        }
        let white = [255.0, 255, 255], error = ControlsTests.swatch(base, [NSColor(Tint(look.error))], scale: 2)
        let full = ControlsTests.swatch(base, [NSColor(look.text)], scale: 2), ink = ControlsTests.swatch(base, [NSColor(look.textSecondary)], scale: 2)
        #expect(ControlsTests.tells(colour(.failed, at: NSPoint(x: middle, y: middle)), error, from: white), "the cross is not the error's")
        #expect(ControlsTests.tells(colour(.failed, at: NSPoint(x: middle, y: 1.25)), error, from: white), "the ring is not the error's")
        #expect(ControlsTests.tells(colour(.waitsOnYou, at: NSPoint(x: middle, y: middle)), full, from: white), "the dot is not the full ink")
        #expect(ControlsTests.tells(colour(.running, at: NSPoint(x: middle, y: middle)), ink, from: white), "running's dot")
        #expect(colour(.stopped, at: NSPoint(x: middle, y: middle - 3.5)).near(white) && ControlsTests.tells(colour(.stopped, at: NSPoint(x: middle, y: middle)), ink, from: white))
    }

    static func drawer(_ part: ThreadPart, width: Double = 360, direction: NSUserInterfaceLayoutDirection = .leftToRight) -> DrawerHeader {
        let header = DrawerHeader(part, look: .light)
        header.userInterfaceLayoutDirection = direction
        header.frame = NSRect(x: 0, y: 0, width: width, height: ThreadHeaderMeasure.height)
        header.layoutSubtreeIfNeeded()
        return header
    }

    /// A drawer's header: its name leading, Close at its end while it stands beside the conversation, and Back leading, in Close's
    /// stead, while it stands in the conversation's place, each closing it; Terminal's Expand before Close, saying Collapse and held
    /// while it fills the canvas, its press passed on; laid a group's gap in from its edges, mirrored right to left.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aDrawersHeaderHasItsNameItsCloseOrBackAndTerminalsExpand(_ direction: NSUserInterfaceLayoutDirection) throws {
        var closed = 0, expanded = 0
        let header = Self.drawer(.terminal, direction: direction), rightToLeft = direction == .rightToLeft, inset = ThreadHeaderMeasure.sideInset
        header.onClose = { closed += 1 }
        header.onExpand = { expanded += 1 }
        let expand = try #require(header.expand)
        #expect(header.name.stringValue == "Terminal" && !header.close.isHidden && header.back.isHidden && Self.drawer(.files).expand == nil && Self.drawer(.files).name.stringValue == "Files")
        #expect(header.close.tip == "Close" && header.close.icon == .close && header.back.tip == "Back to the conversation" && header.back.icon == .back)
        #expect(expand.tip == "Expand terminal" && expand.icon == .expand && !expand.held && expand.accessibilitySubrole() == .toggle && expand.accessibilityValue() as? Int == 0)
        #expect(near(rightToLeft ? header.name.frame.maxX : header.name.frame.minX, rightToLeft ? 360 - inset : inset), "the name at \(header.name.frame)")
        let close = header.close.alignmentRect(forFrame: header.close.frame), expandBox = expand.alignmentRect(forFrame: expand.frame)
        #expect(near(rightToLeft ? close.minX : close.maxX, rightToLeft ? inset : 360 - inset), "Close at \(close)")
        #expect(near(rightToLeft ? expandBox.minX - close.maxX : close.minX - expandBox.maxX, ThreadHeaderMeasure.controlGap), "Expand at \(expandBox), Close at \(close)")
        expand.performClick(nil)
        header.close.performClick(nil)
        #expect(expanded == 1 && closed == 1)
        header.expanded = true
        #expect(expand.title == "Collapse terminal" && expand.tip == "Collapse terminal" && expand.icon == .collapse && expand.held && expand.accessibilityValue() as? Int == 1)
        header.expanded = false
        #expect(expand.title == "Expand terminal" && expand.icon == .expand && !expand.held)
        header.inPlace = true
        header.layoutSubtreeIfNeeded()
        let back = header.back.alignmentRect(forFrame: header.back.frame), inPlaceExpand = expand.alignmentRect(forFrame: expand.frame)
        #expect(header.close.isHidden && !header.back.isHidden && near(rightToLeft ? back.maxX : back.minX, rightToLeft ? 360 - inset : inset), "Back at \(back)")
        #expect(near(rightToLeft ? inPlaceExpand.minX : inPlaceExpand.maxX, rightToLeft ? inset : 360 - inset), "Expand ends the row in place: \(inPlaceExpand)")
        #expect(rightToLeft ? header.name.frame.maxX <= back.minX : header.name.frame.minX >= back.maxX, "the name \(header.name.frame) runs into Back \(back)")
        header.back.performClick(nil)
        #expect(closed == 2)
    }

    /// Terminal's header shows the session it shows a group's gap after its name, as a quiet menu button VoiceOver reads as a terminal
    /// session, its name on hover alone and never in its words; the standing's words after it; cut to the room before Expand where the drawer is narrow; none
    /// with no session, and none on Files; its press passed on; mirrored right to left.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func terminalsHeaderShowsItsSessionAsAMenuButton(_ direction: NSUserInterfaceLayoutDirection) throws {
        var pressed: [SailButton] = []
        let header = Self.drawer(.terminal, direction: direction), rightToLeft = direction == .rightToLeft
        header.onSessions = { pressed.append($0) }
        let button = try #require(header.sessions)
        #expect(button.isHidden && Self.drawer(.files).sessions == nil && button.accessibilityRole() == .menuButton)
        header.session = ("Claude Code", "app-90ee3572")
        header.standing = .behind(own: "v4", current: "v5")
        header.layoutSubtreeIfNeeded()
        let box = button.alignmentRect(forFrame: button.frame), name = header.name.frame, words = header.standingWords.frame
        #expect(!button.isHidden && button.title == "Claude Code" && button.tip == "app-90ee3572" && button.accessibilityHelp() == nil)
        #expect(button.accessibilityLabel() == "Terminal session" && button.accessibilityValue() as? String == "Claude Code")
        #expect(near(rightToLeft ? name.minX - box.maxX : box.minX - name.maxX, ThreadHeaderMeasure.gap), "the session at \(box), the name at \(name)")
        #expect(near(box.width, Double(button.intrinsicContentSize.width)), "the session \(box.width) wide")
        #expect(header.standingWords.isHidden || (rightToLeft ? words.maxX <= box.minX : words.minX >= box.maxX), "the standing \(words) runs into the session \(box)")
        button.performClick(nil)
        #expect(pressed.count == 1 && pressed.first === button)
        let narrow = Self.drawer(.terminal, width: 220, direction: direction), narrowButton = try #require(narrow.sessions)
        narrow.session = ("Claude Code", "app-90ee3572")
        narrow.layoutSubtreeIfNeeded()
        let cut = narrowButton.alignmentRect(forFrame: narrowButton.frame), expand = try #require(narrow.expand).alignmentRect(forFrame: try #require(narrow.expand).frame)
        #expect(!narrowButton.isHidden && narrowButton.isCut && !button.isCut, "cut, the session at \(cut)")
        #expect(rightToLeft ? cut.minX >= expand.maxX + ThreadHeaderMeasure.gap - 0.5 : cut.maxX <= expand.minX - ThreadHeaderMeasure.gap + 0.5, "the session at \(cut), Expand at \(expand)")
        let none = Self.drawer(.terminal, width: 160, direction: direction)
        none.session = ("Claude Code", "app-90ee3572")
        none.layoutSubtreeIfNeeded()
        #expect(none.sessions?.isHidden == true, "no room, and the session still shows")
        header.session = nil
        header.layoutSubtreeIfNeeded()
        #expect(button.isHidden)
    }

    /// A drawer's header says, a group's gap after its name in quiet words, the template version its thread's computer was made from
    /// while a newer one is current, what that means on hover; nothing on the current version or with none known; and gives the words
    /// way whole where they do not fit before its buttons, mirrored right to left.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aDrawersHeaderSaysAComputerMadeFromAnOlderVersion(_ direction: NSUserInterfaceLayoutDirection) throws {
        for part in [ThreadPart.files, .terminal] {
            let header = Self.drawer(part, direction: direction)
            let words = header.standingWords, rightToLeft = direction == .rightToLeft
            #expect(words.isHidden && words.stringValue.isEmpty && words.tip == nil, "a header told nothing says \(words.stringValue)")
            header.standing = .behind(own: "v4", current: "v5")
            header.layoutSubtreeIfNeeded()
            #expect(!words.isHidden && words.stringValue == "v4 · v5 is current" && words.tip == "This thread’s computer was made from v4. New threads start from v5.")
            #expect(words.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor(Look.light.textSecondary))
            let gap = rightToLeft ? header.name.frame.minX - words.frame.maxX : words.frame.minX - header.name.frame.maxX
            #expect(near(gap, ThreadHeaderMeasure.gap) && near(words.frame.midY, ThreadHeaderMeasure.height / 2), "the words at \(words.frame), the name at \(header.name.frame)")
            let first = (header.expand ?? header.close).alignmentRect(forFrame: (header.expand ?? header.close).frame)
            #expect(rightToLeft ? words.frame.minX >= first.maxX + ThreadHeaderMeasure.gap - 0.5 : words.frame.maxX <= first.minX - ThreadHeaderMeasure.gap + 0.5, "the words \(words.frame) run into \(first)")
            for standing: TemplateStanding? in [.current("v5"), nil] {
                header.standing = standing
                header.layoutSubtreeIfNeeded()
                #expect(words.isHidden && words.tip == nil, "\(String(describing: standing)) says \(words.stringValue)")
            }
            header.standing = .behind(own: "v4", current: "v5")
            header.setFrameSize(NSSize(width: 360 - (rightToLeft ? Double(words.frame.minX) - Double(first.maxX) : Double(first.minX) - Double(words.frame.maxX)) + ThreadHeaderMeasure.gap - 1, height: ThreadHeaderMeasure.height))
            header.layoutSubtreeIfNeeded()
            #expect(words.isHidden, "\(part): the words stand at \(words.frame) where they do not fit before the buttons")
        }
    }

    static func divider(edge: PaneWidth.Edge = .leading) throws -> (divider: PaneDivider, defaults: UserDefaults, suite: String) {
        let suite = "ThreadComponentsTests.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        let divider = PaneDivider(RememberedWidth(key: "pane.width", span: PaneWidth(least: 280, standard: 360, most: 720), defaults: defaults), edge: edge, label: "Files width", look: .light)
        return (divider, defaults, suite)
    }

    /// The divider is a splitter to VoiceOver, named, its value the pane's width; its increment and decrement nudge the pane a step,
    /// clamped, keeping the width for this person; a double-click's reset forgets it and hands back the standard. Its line is 1 pt in
    /// the separator ink down the middle of its 6 pt strip, or none where the pane draws its own; a new look paints it.
    @Test func theDividerIsASplitterThatNudgesAndResets() throws {
        let (divider, defaults, suite) = try Self.divider()
        defer { defaults.removePersistentDomain(forName: suite) }
        var width = 400.0, told: [Double] = []
        divider.width = { width }
        divider.onResize = {
            told.append($0)
            width = $0
        }
        #expect(divider.accessibilityRole() == .splitter && divider.accessibilityLabel() == "Files width" && divider.accessibilityValue() as? NSNumber == 400)
        #expect(divider.accessibilityPerformIncrement() && told == [416] && defaults.double(forKey: "pane.width") == 416)
        width = 715
        #expect(divider.accessibilityPerformIncrement() && told.last == 720 && defaults.double(forKey: "pane.width") == 720)
        width = 290
        #expect(divider.accessibilityPerformDecrement() && told.last == 280)
        divider.reset()
        #expect(told.last == 360 && defaults.object(forKey: "pane.width") == nil)
        divider.frame = PaneDivider.strip(at: 100.5, height: 300)
        divider.layoutSubtreeIfNeeded()
        let line = try #require(divider.subviews.first)
        #expect(divider.frame == NSRect(x: 97.5, y: 0, width: 6, height: 300) && line.frame == NSRect(x: 2.5, y: 0, width: 1, height: 300) && !line.isHidden)
        #expect(line.layer?.backgroundColor == NSColor(Look.light.separator).cgColor)
        divider.look = .dark
        #expect(line.layer?.backgroundColor == NSColor(Look.dark.separator).cgColor)
        let strip = PaneDivider(RememberedWidth(key: "x", span: PaneWidth(least: 1, standard: 2, most: 3), defaults: defaults), edge: .trailing, lined: false, label: "Sidebar width", look: .light)
        #expect(strip.subviews.first?.isHidden == true && !strip.acceptsFirstResponder && !strip.mouseDownCanMoveWindow)
    }

    /// Delete computer's sheet: destructive, Cancel the default, Delete computer off until Sail looked whatever it found, the look's
    /// word what it confirms; its list says that Sail looks, why it could not with Look again, or what it found line by line in each
    /// line's style; a new look paints it.
    @Test func theDeleteSheetConfirmsOnlyOnceSailLookedAndSaysWhatItFound() throws {
        let asked = DeleteComputerSheet(look: .light, titleFont: try TitleFont(directory: ControlsTests.fonts), mono: try ControlsTests.mono())
        var again = 0
        asked.onLookAgain = { again += 1 }
        #expect(asked.sheet.title.stringValue == "Delete this thread’s computer?" && asked.sheet.confirm.title == "Delete computer")
        #expect(asked.sheet.cancel.isDefault && !asked.sheet.confirm.isDefault && asked.sheet.confirm.kind == .destructivePrimary)
        #expect(!asked.sheet.confirm.isEnabled && asked.confirms == nil && asked.list.words.stringValue == "Looking at what it holds" && asked.list.again.isHidden)
        let computer = ChannelThread.Computer(kind: .known(.workspace), state: .known(.stopped))
        let holdings = ComputerHoldings(
            threadID: "t", computer: computer, shared: true,
            repositories: [.init(path: "workspace/app", uncommitted: .init(shown: ["src/a.ts"], count: 3)), .init(path: "workspace/docs", missing: true)], unread: nil, confirm: "word"
        )
        asked.show(.looked(holdings))
        #expect(asked.sheet.confirm.isEnabled && asked.confirms == "word" && asked.list.again.isHidden)
        #expect(asked.list.words.stringValue == [
            ComputerWords.shared, "", "Deleting it loses this work:", "", "workspace/app", "3 uncommitted changes", "src/a.ts", "and 2 more", "", "workspace/docs is not in it.", "",
            ComputerWords.notSeen,
        ].joined(separator: "\n"))
        let said = asked.list.said(.looked(holdings)), path = (said.string as NSString).range(of: "workspace/app"), name = (said.string as NSString).range(of: "src/a.ts")
        #expect((said.attribute(.font, at: path.location, effectiveRange: nil) as? NSFont) == NSFont.interface(.labelStrong))
        #expect((said.attribute(.foregroundColor, at: name.location, effectiveRange: nil) as? NSColor) == NSColor(Look.light.textSecondary))
        asked.show(.failed("This thread's computer is busy: look again in a moment."))
        #expect(!asked.sheet.confirm.isEnabled && asked.confirms == nil && !asked.list.again.isHidden && asked.list.again.title == "Look again")
        #expect(asked.list.words.stringValue == "Sail could not look at what it holds. This thread's computer is busy: look again in a moment.")
        asked.list.again.performClick(nil)
        #expect(again == 1)
        asked.look = .dark
        #expect(asked.list.scroll.look == .dark && asked.sheet.look == .dark && asked.list.again.look == .dark)
    }

    static func row(_ facts: MessageFacts, width: Double = 520, direction: NSUserInterfaceLayoutDirection = .leftToRight) throws -> MessageRow {
        let row = MessageRow(facts, look: .light, mono: try ControlsTests.mono())
        row.userInterfaceLayoutDirection = direction
        Reading.turn(row, direction)
        row.frame = NSRect(x: 0, y: 0, width: width, height: row.fit(width))
        return row
    }

    static let grace = MessageFacts.Author("Grace"), claude = MessageFacts.Author("Claude, for Ada", agent: true)

    /// Someone's message stands under its author's line, a cluster's gap down; one that follows its
    /// author's has no line, its words at its top; a person's words are as typed and an agent's
    /// Markdown.
    @Test func aGroupedMessageHasNoAuthorsLine() throws {
        let first = try Self.row(.said(by: Self.grace, at: "10:42", text: "The **test** failed.", grouped: false))
        let next = try Self.row(.said(by: Self.grace, at: "10:42", text: "Again.", grouped: true))
        let words = try #require(first.words as? MessageText), more = try #require(next.words)
        #expect(words.string == "The **test** failed." && near(words.frame.minY, MessageRowMeasure.author.lineHeight + MessageRowMeasure.under) && near(more.frame.minY, 0))
        #expect(near(first.frame.height - next.frame.height, MessageRowMeasure.author.lineHeight + MessageRowMeasure.under))
        let agent = try Self.row(.said(by: Self.claude, at: "10:44", text: "The **test** failed.", grouped: false))
        #expect(agent.words is BlockStack)
    }

    /// The person's own message stands under their name and its time as anyone's does, a cluster's gap down; one that follows
    /// one of theirs has no line, its words at its top.
    @Test func theirOwnMessageStandsUnderTheirNameAsAnyonesDoes() throws {
        let first = try Self.row(.mine(by: "Ada", at: "10:45", text: "On it.", sending: .sent, grouped: false))
        let next = try Self.row(.mine(by: "Ada", at: "10:45", text: "Again.", sending: .sent, grouped: true))
        let card = try #require(first.mine), more = try #require(next.mine)
        #expect(near(card.frame.minY, MessageRowMeasure.author.lineHeight + MessageRowMeasure.under) && near(more.frame.minY, 0))
        #expect(near(first.frame.height - next.frame.height, MessageRowMeasure.author.lineHeight + MessageRowMeasure.under))
    }

    /// An agent speaking says so in the time's place, its working state after its name.
    @Test func anAgentSpeakingIsMarkedWorking() throws {
        let row = try Self.row(.speaking(by: "Claude, for Ada", text: "Looking", grouped: false))
        let working = try #require(row.working)
        #expect(working.state == .working && working.frame.minX > 0 && working.frame.maxX < 200 && row.words is BlockStack)
        #expect(try Self.row(.said(by: Self.claude, at: "10:44", text: "Done", grouped: false)).working == nil)
    }

    /// An agent speaking under its own message before shows its working mark at the trailing end of
    /// its first line, its word on hover; its words keep that room, as the message that lands in its
    /// place does, so the row is as tall before and after; right to left, at the left.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aGroupedAgentSpeakingIsMarkedWorking(_ direction: NSUserInterfaceLayoutDirection) throws {
        let text = String(repeating: "The upload test fails when the second chunk lands first. ", count: 4)
        let speaking = try Self.row(.speaking(by: "Claude, for Ada", text: text, grouped: true), direction: direction)
        let landed = try Self.row(.said(by: Self.claude, at: "10:44", text: text, grouped: true), direction: direction)
        let working = try #require(speaking.working), words = try #require(speaking.words), said = try #require(landed.words)
        #expect(!working.isHidden && working.state == .working && working.tip == "Working")
        let end = direction == .rightToLeft ? Double(working.frame.minX) : 520 - Double(working.frame.maxX)
        #expect(near(end, 0) && working.frame.minY >= 0 && working.frame.maxY <= MessageRowMeasure.author.lineHeight + 4, "the mark stands at \(working.frame)")
        #expect(!working.frame.intersects(NSRect(x: words.frame.minX, y: words.frame.minY, width: words.frame.width, height: words.frame.height)) || words.frame.width < 520, "the mark lies over the words")
        #expect(near(speaking.frame.height, landed.frame.height) && near(words.frame, said.frame), "the row is \(speaking.frame.height) pt speaking and \(landed.frame.height) pt once its message lands")
    }

    /// The person's own message is plain text across the column, dimmed until the server has it;
    /// refused, its reason and Try Again stand under it, at the trailing side, and Try Again is the
    /// row's to pass on; right to left, all of it at the left.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func theirOwnMessageIsDimmedUntilSentAndOffersTryAgain(_ direction: NSUserInterfaceLayoutDirection) throws {
        let rightToLeft = direction == .rightToLeft
        let sent = try Self.row(.mine(by: "Ada", at: "10:45", text: "On it.", sending: .sent, grouped: false), direction: direction), card = try #require(sent.mine)
        #expect(card.box.alphaValue == 1 && sent.again == nil && near(rightToLeft ? card.box.frame.minX : card.box.frame.maxX, rightToLeft ? 0 : 520))
        let pending = try #require(Self.row(.mine(by: "Ada", at: "10:45", text: "On it.", sending: .pending, grouped: false)).mine)
        #expect(abs(Double(pending.box.alphaValue) - Look.dim) < 0.001)
        let failed = try Self.row(.mine(by: "Ada", at: "10:45", text: "On it.", sending: .failed("Not sent: the connection dropped."), grouped: false), direction: direction)
        let again = try #require(failed.again), reason = try #require(failed.reason), mine = try #require(failed.mine), box = again.alignmentRect(forFrame: again.frame)
        #expect(abs(Double(mine.box.alphaValue) - Look.dim) < 0.001 && reason.string == "Not sent: the connection dropped." && again.title == "Try again")
        #expect(near(rightToLeft ? box.minX : box.maxX, rightToLeft ? 0 : 520) && box.minY >= mine.frame.maxY + MessageRowMeasure.failedGap - 0.5)
        let between = rightToLeft ? reason.frame.minX - box.maxX : box.minX - reason.frame.maxX
        #expect(near(between, MessageRowMeasure.againGap), "the reason stands \(between) pt from Try Again")
        let unconfirmed = try Self.row(.mine(by: "Ada", at: "10:45", text: "On it.", sending: .unconfirmed, grouped: false), direction: direction)
        #expect(unconfirmed.reason?.string == "Not known whether it was sent." && unconfirmed.again?.title == "Try again")
        #expect(abs(Double(try #require(unconfirmed.mine).box.alphaValue) - Look.dim) < 0.001)
        var tried = 0
        failed.onTryAgain = { tried += 1 }
        again.performClick(nil)
        #expect(tried == 1)
    }

    /// Folded work is one line that opens in place (``FoldLine``) saying it, its chevron shut; open,
    /// its steps' lines under it, indented. The line answers the pointer: one step brighter under
    /// it, one more while a press is held, and a release over it is the row's to pass on; one
    /// dragged off, or under it, is not.
    @Test func foldedWorkOpensToItsSteps() throws {
        let shut = try Self.row(.steps(MessageFacts.Steps(count: 14, worked: 372)))
        let line = try #require(shut.fold)
        #expect(line.words.string == "Worked for 6 min, 14 steps" && !line.open && shut.steps.isEmpty && near(shut.frame.height, line.frame.height))
        let open = try Self.row(.steps(MessageFacts.Steps(count: 2, worked: 40, open: true, lines: [.init("Read", target: "A.swift"), .init("Ran", target: "swift test", meta: "failed", failed: true)])))
        let opened = try #require(open.fold)
        #expect(opened.words.string == "Worked for 40 s, 2 steps" && opened.open && open.steps.map(\.words.stringValue) == ["Read", "Ran"] && open.steps[1].meta.stringValue == "failed")
        #expect(open.steps.allSatisfy { near($0.frame.minX, ConversationMeasure.listIndent) })
        #expect(near(open.frame.height, Double(opened.frame.height) + 2 * (ConversationMeasure.listedGap + ConversationMeasure.listedRow)))
        let window = TestWindow(contentRect: open.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = open
        var toggled = 0
        open.onSteps = { toggled += 1 }
        let look = Look.light
        #expect(opened.wordsInk == look.textTertiary)
        Hover.put(over: opened, true)
        #expect(opened.wordsInk == look.textSecondary, "the line under the pointer is not one step brighter")
        let middle = NSPoint(x: opened.bounds.midX, y: opened.bounds.midY), off = NSPoint(x: opened.bounds.midX, y: Double(opened.bounds.maxY) + 20)
        opened.mouseDown(with: try Self.mouse(.leftMouseDown, at: middle, in: opened))
        #expect(opened.wordsInk == look.text && toggled == 0, "a press held is not drawn, or opened the work")
        opened.mouseDragged(with: try Self.mouse(.leftMouseDragged, at: off, in: opened))
        opened.mouseUp(with: try Self.mouse(.leftMouseUp, at: off, in: opened))
        #expect(toggled == 0 && opened.wordsInk == look.textSecondary, "a press let go off the line opened the work")
        opened.mouseDown(with: try Self.mouse(.leftMouseDown, at: middle, in: opened))
        opened.mouseUp(with: try Self.mouse(.leftMouseUp, at: middle, in: opened))
        #expect(toggled == 1)
        #expect(open.hitTest(NSPoint(x: 100, y: Double(open.steps[0].frame.midY))) !== opened, "a step's line under the work's takes its click")
    }

    /// A line hidden takes no click: a press where it stood reaches what is under it.
    @Test func aHiddenFoldLineTakesNoClick() throws {
        let row = try Self.row(.steps(MessageFacts.Steps(count: 14, worked: 372)))
        let line = try #require(row.fold), at = NSPoint(x: line.frame.midX, y: line.frame.midY)
        #expect(line.hitTest(at) === line)
        line.isHidden = true
        #expect(line.hitTest(at) == nil)
    }

    /// Right to left, folded work's line has its chevron at the right and its words end before it,
    /// aligned right; its steps stand from the right, indented.
    @Test func foldedWorkIsMirroredRightToLeft() throws {
        let row = try Self.row(.steps(MessageFacts.Steps(count: 2, worked: 40, open: true, lines: [.init("Read", target: "A.swift")])), direction: .rightToLeft)
        let fold = try #require(row.fold), side = ConversationMeasure.fold.chevron, width = 520.0
        let backdrop = Backdrop(NSColor(Tint(Look.light.surface)), holding: row)
        let tall = Double(fold.frame.height)
        #expect(backdrop.ink(in: NSRect(x: width - side, y: 0, width: side, height: tall), darkerThan: 700) != nil, "no chevron at the right")
        #expect(backdrop.ink(in: NSRect(x: 0, y: 0, width: side, height: tall), darkerThan: 700) == nil, "ink at the left of the line")
        let paragraph = fold.words.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(paragraph?.alignment == .right && near(Double(row.steps[0].frame.maxX), width - ConversationMeasure.listIndent))
    }

    static func stepLine(_ direction: NSUserInterfaceLayoutDirection, icon: Bool = false, width: Double = 300) throws -> StepLine {
        let line = StepLine(ink: ChatInk(look: .light, mono: try ControlsTests.mono()))
        line.show(icon: icon ? NSImage(size: NSSize(width: ConversationMeasure.stepIcon, height: ConversationMeasure.stepIcon)) : nil, words: "Ran", target: "swift test", meta: "failed", failed: true)
        line.chevron = false
        line.userInterfaceLayoutDirection = direction
        line.frame = NSRect(x: 0, y: 0, width: width, height: ConversationMeasure.listedRow)
        return line
    }

    /// A step's line laid out at its width sets its parts' frames and nothing else a layout pass
    /// must not change: its words' alignment follows its direction when that is set, never in `fit`.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aStepLinesFitWritesOnlyFrames(_ direction: NSUserInterfaceLayoutDirection) throws {
        let line = try Self.stepLine(direction)
        let said = { [line.words, line.target, line.meta].map { "\($0.alignment.rawValue) \($0.stringValue) \(String(describing: $0.font)) \(String(describing: $0.textColor)) \($0.lineBreakMode.rawValue)" } }
        let before = said()
        _ = line.fit(300)
        #expect(said() == before, "fit wrote a label's text, font, ink or alignment")
        #expect([line.words, line.target, line.meta].allSatisfy { $0.alignment == (direction == .rightToLeft ? .right : .left) })
    }

    /// A step's words start where the column, or its icon's gap, does, and its target a group's gap
    /// after them: the label's own padding is taken off its frame; right to left, they end there.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft], [false, true])
    func aStepsWordsStartAtTheColumn(_ direction: NSUserInterfaceLayoutDirection, icon: Bool) throws {
        let line = try Self.stepLine(direction, icon: icon)
        _ = line.fit(300)
        let lead = icon ? ConversationMeasure.stepIcon + Look.Space.s : 0, padding = NSTextField.labelPadding
        let start = direction == .rightToLeft ? 300 - Double(line.words.frame.maxX) + padding : Double(line.words.frame.minX) + padding
        #expect(near(start, lead), "the words start \(start) pt in, not \(lead)")
        let said = { (label: NSTextField) in Double(label.fittingSize.width) - 2 * padding }
        let rightToLeft = direction == .rightToLeft
        let wordsEnd = rightToLeft ? Double(line.words.frame.maxX) - padding - said(line.words) : Double(line.words.frame.minX) + padding + said(line.words)
        let targetStart = rightToLeft ? Double(line.target.frame.maxX) - padding : Double(line.target.frame.minX) + padding
        let gap = rightToLeft ? wordsEnd - targetStart : targetStart - wordsEnd
        #expect(abs(gap - Look.Space.s) < 0.5, "its target stands \(gap) pt after its words")
    }

    /// Right to left, a step's line that opens has its chevron at the left and its words, target
    /// and meta mirrored: the words at the right, the meta before the chevron's room.
    @Test func aStepLineIsMirroredRightToLeft() throws {
        let line = try Self.stepLine(.rightToLeft)
        _ = line.fit(300)
        let backdrop = Backdrop(NSColor(Tint(Look.light.surface)), holding: line)
        let room = ConversationMeasure.fold.chevron + Look.Space.s
        let side = ConversationMeasure.fold.chevron, tall = ConversationMeasure.listedRow
        #expect(backdrop.ink(in: NSRect(x: 0, y: 0, width: side, height: tall), darkerThan: 700) != nil, "no chevron at the left")
        let end = Double(line.words.frame.maxX)
        let ends = near(end, 300 + NSTextField.labelPadding)
        #expect(ends, "the words end at \(end)")
        #expect(line.meta.frame.minX >= room - NSTextField.labelPadding - 0.5 && line.target.frame.maxX <= line.words.frame.minX + 2 * NSTextField.labelPadding + 0.5)
    }

    /// A step's line that opens draws its chevron one step darker on paper under the pointer and
    /// one more while pressed: the tertiary ink, the secondary, the text's.
    @Test func aStepLinesChevronStepsUpUnderThePointerAndThePress() throws {
        let side = ConversationMeasure.fold.chevron, look = Look.light
        func chevron(_ lit: StepLine.Lit) throws -> [Double] {
            let line = try Self.stepLine(.leftToRight)
            line.lit = lit
            _ = line.fit(300)
            let backdrop = Backdrop(NSColor(Tint(look.surface)), holding: line)
            return try ControlsTests.peak(try WorkComponentsTests.pixels(backdrop, in: NSRect(x: 300 - side, y: 0, width: side, height: ConversationMeasure.listedRow)), dark: false)
        }
        let rest = try chevron(.rest), hovered = try chevron(.hovered), pressed = try chevron(.pressed)
        let sum = { (pixel: [Double]) in pixel.reduce(0, +) }
        #expect(sum(rest) > sum(hovered) + 30 && sum(hovered) > sum(pressed) + 30, "the chevron is \(rest) at rest, \(hovered) under the pointer, \(pressed) pressed")
    }

    static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in view: NSView) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 0
        ))
    }

    /// Where the unread begins is one eyebrow line tall; a quiet line is its words in the small style.
    @Test func theNewBoundaryAndAQuietLine() throws {
        #expect(near(try Self.row(.new).frame.height, TextStyle.eyebrow.lineHeight))
        let line = try Self.row(.line("Ada allowed it."))
        #expect((line.words as? MessageText)?.string == "Ada allowed it." && near(line.frame.height, MessageRowMeasure.line.lineHeight))
    }

    static let region = ChatItem.Asked(question: "Which region?", choices: [.init(label: "eu-west-1"), .init(label: "us-east-1")])
    static let checks = ChatItem.Asked(question: "Which checks?", header: "Checks", choices: [.init(label: "Unit"), .init(label: "Lint")], multiSelect: true)
    static let own = ChatItem.Asked(question: "What name?", choices: [])

    static func asking(_ questions: [ChatItem.Asked], answered: @escaping @MainActor (ChatAnswer) -> Void = { _ in }) throws -> AskCard {
        let card = AskCard(AskFacts(about: "Claude, for Ada · has a question", body: .questions(questions), buttons: CardButton.offered(.question, always: false), state: .open), look: .light, mono: try ControlsTests.mono(), onAnswer: answered)
        card.frame = NSRect(x: 0, y: 0, width: 420, height: card.height(at: 420))
        card.layoutSubtreeIfNeeded()
        return card
    }

    /// Each question offers its choices and Other; Answer takes a press only once every question
    /// has an answer, and gives the labels chosen, several where it takes several, and Other's
    /// words as the person's own.
    @Test func aQuestionIsAnsweredFromItsChoices() throws {
        var answers: [ChatAnswer] = []
        let card = try Self.asking([Self.region, Self.checks]) { answers.append($0) }
        #expect(card.choices.map(\.label) == ["eu-west-1", "us-east-1", nil, "Unit", "Lint", nil] && card.question.isHidden)
        #expect(card.asked.map(\.string) == ["Which region?", "Checks", "Which checks?"])
        let answer = try #require(card.buttons.first)
        #expect(answer.title == "Answer" && !answer.isEnabled)
        card.choices[1].onChoose()
        #expect(card.choices[1].chosen && !answer.isEnabled, "Answer took a press with a question unanswered")
        card.choices[3].onChoose()
        card.choices[4].onChoose()
        #expect(card.choices[3].chosen && card.choices[4].chosen && answer.isEnabled)
        answer.performClick(nil)
        #expect(answers == [.answer(["Which region?": .chosen(["us-east-1"]), "Which checks?": .chosen(["Unit", "Lint"])])])
        card.choices[2].onWords("eu-north-1")
        #expect(card.choices[2].chosen && !card.choices[1].chosen && card.choices[2].field?.stringValue == "eu-north-1")
        answer.performClick(nil)
        #expect(answers.last == .answer(["Which region?": .own("eu-north-1"), "Which checks?": .chosen(["Unit", "Lint"])]))
    }

    /// Made again in another look, its choices stand in the direction of the card.
    @Test func aCardMadeAgainInAnotherLookKeepsItsChoicesMirrored() throws {
        let card = try Self.asking([Self.region])
        card.userInterfaceLayoutDirection = .rightToLeft
        #expect(card.choices.allSatisfy { $0.userInterfaceLayoutDirection == .rightToLeft })
        card.look = .dark
        #expect(card.choices.count == 3 && card.choices.allSatisfy { $0.userInterfaceLayoutDirection == .rightToLeft })
    }

    /// A question with no choices is the person's own words alone: no mark, no name, never on the
    /// chosen tile.
    @Test func aQuestionWithNoChoicesTakesOwnWordsAlone() throws {
        let card = try Self.asking([Self.own])
        let row = try #require(card.choices.first)
        #expect(card.choices.count == 1 && row.alone && row.name.isHidden && row.field != nil)
        row.onWords("staging-assets")
        #expect(row.chosen && row.fill == nil && card.buttons[0].isEnabled)
    }

    /// While its answer is on its way, Answer stays down and no choice takes a press, each dimmed; once
    /// answered, the choices and the buttons go and its sentence says what came of it.
    @Test func aSendingQuestionIsStillAndAnAnsweredOneIsItsSentence() throws {
        let card = try Self.asking([Self.region])
        card.choices[0].onChoose()
        card.show(.sending(.answer))
        #expect(card.buttons[0].held && card.choices.allSatisfy { !$0.isEnabled && !$0.isHidden } && card.choices[0].chosen)
        let dimmed = card.choices.allSatisfy { row in [row.name, row.about].compactMap(\.self).allSatisfy { abs(Double($0.alphaValue) - Look.dim) < 0.001 } && row.ownWords.map { !$0.isEnabled } ?? true }
        #expect(dimmed, "a sending card's choices are not dimmed")
        let open = card.height(at: 420)
        card.show(.answered("Ada answered: eu-west-1."))
        #expect(card.choices.allSatisfy(\.isHidden) && card.buttons.allSatisfy(\.isHidden) && card.sentence.string == "Ada answered: eu-west-1." && card.height(at: 420) < open)
    }

    /// Two questions worded the same cannot both be answered: Answer stays off with each chosen, and
    /// the card says why where a refusal would; a refusal of the server's is said over it.
    @Test func twoQuestionsWordedTheSameAreSaidUnanswerable() throws {
        let card = try Self.asking([Self.region, Self.region])
        card.choices[0].onChoose()
        card.choices[3].onChoose()
        #expect(!card.buttons[0].isEnabled && !card.refusal.isHidden && card.refusal.string == ChatWords.repeatedQuestions)
        card.show(.open, refused: "Claude no longer waits for this.")
        #expect(card.refusal.string == "Claude no longer waits for this.")
    }

    /// Other's words are typed in the kit's own field, its placeholder in the tertiary ink: its box
    /// drawn pixel for pixel as any other field of the app with the same placeholder at its size.
    @Test(arguments: [Look.light, Look.dark])
    func theOwnWordsAreTheKitsFieldWithATertiaryPlaceholder(_ look: Look) throws {
        let mono = try ControlsTests.mono()
        let row = ChoiceRow(label: nil, about: nil, multiple: false, ink: ChatInk(look: look, mono: mono))
        row.frame = NSRect(x: 0, y: 0, width: 320, height: row.fit(320))
        let own = try #require(row.ownWords), placeholder = try #require(own.field.placeholderAttributedString)
        #expect(own.field === row.field && placeholder.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor(look.textTertiary))
        let ground = NSColor(Tint(look.surface)), backdrop = Backdrop(ground, holding: row)
        backdrop.layoutSubtreeIfNeeded()
        let ordinary = SailTextField(label: nil, placeholder: ChatWords.ownAnswer, size: .small, look: look, mono: mono)
        ordinary.frame = NSRect(origin: .zero, size: own.frame.size)
        let alone = Backdrop(ground, holding: ordinary)
        alone.layoutSubtreeIfNeeded()
        var area = own.convert(own.box, to: backdrop)
        if !backdrop.isFlipped { area.origin.y = backdrop.bounds.height - area.maxY }
        let drawn = try WorkComponentsTests.pixels(backdrop, in: area), plain = try WorkComponentsTests.pixels(alone, in: ordinary.box)
        #expect(!drawn.isEmpty && drawn == plain, "Other's field draws unlike the app's other fields: \(zip(drawn, plain).count { $0 != $1 }) of \(drawn.count) pixels differ")
    }

    /// The field Other's words are typed in.
    static func typing(_ row: ChoiceRow) -> NSTextField? {
        row.field
    }

    /// Right to left, a choice's mark stands at its right and its words end there.
    @Test func aChoiceIsMirroredRightToLeft() throws {
        let meant = ChatItem.Asked(question: "Which region?", choices: [.init(label: "eu-west-1", about: "Nearest the team")])
        let card = try Self.asking([meant])
        card.userInterfaceLayoutDirection = .rightToLeft
        Reading.turn(card, .rightToLeft)
        card.layoutSubtreeIfNeeded()
        let row = card.choices[0], other = card.choices[1], width = Double(row.bounds.width), start = width - ChoiceRow.pad - ChoiceRow.mark - Look.Space.s
        let about = try #require(row.about), field = try #require(other.ownWords), placeholder = try #require(other.field?.placeholderAttributedString)
        #expect(near(row.name.frame.maxX, start) && near(row.name.frame.minX, ChoiceRow.pad))
        #expect(near(about.frame.maxX, start) && near(about.frame.minX, ChoiceRow.pad) && about.alignment == .right)
        #expect(near(field.frame.maxX, start + Look.controlRoom) && near(field.frame.minX, ChoiceRow.pad - Look.controlRoom), "Other's field at \(field.frame)")
        #expect((placeholder.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.alignment == .right, "Other's placeholder is not aligned right")
        let backdrop = Backdrop(NSColor(Tint(Look.light.surface)), holding: row)
        let mark = NSRect(x: width - ChoiceRow.pad - ChoiceRow.mark, y: ChoiceRow.pad, width: ChoiceRow.mark, height: ChoiceRow.mark + ConversationMeasure.choice.drop)
        #expect(backdrop.ink(in: mark, darkerThan: 700) != nil && backdrop.ink(in: NSRect(x: 0, y: ChoiceRow.pad, width: ChoiceRow.pad + ChoiceRow.mark, height: ChoiceRow.mark), darkerThan: 700) == nil, "the mark is not at the right")
    }
}

/// Every view under a root turned to read in a direction, as a window's would be.
@MainActor
enum Reading {
    static func turn(_ view: NSView, _ direction: NSUserInterfaceLayoutDirection) {
        view.userInterfaceLayoutDirection = direction
        view.subviews.forEach { turn($0, direction) }
    }
}

/// Words drawn once, at the start of a box `size` big, on `ground`.
final class Words: NSView {
    private let words: NSAttributedString

    init(_ words: NSAttributedString, ground _: NSColor, size: NSSize) {
        self.words = words
        super.init(frame: NSRect(origin: .zero, size: size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_: NSRect) {
        words.draw(at: NSPoint(x: NSTextField.labelPadding, y: 0))
    }
}

extension ControlsTests {
    /// The brightest pixel of `pixels` (the most ink on a dark ground), or the darkest on a light one.
    static func peak(_ pixels: [[Double]], dark: Bool) throws -> [Double] {
        let sum = { (pixel: [Double]) in pixel.reduce(0, +) }
        return try #require(dark ? pixels.max { sum($0) < sum($1) } : pixels.min { sum($0) < sum($1) })
    }
}
