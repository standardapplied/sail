import AppKit
import SailAPI
@testable import SailControls
import SailKitTestSupport
import SailLook
import Testing

/// A channel's sidebar row and its sheets, each laid out offscreen (no window ordered in) and put in its states through what it
/// takes: the pointer put over it, a choice, its width, a click's action.
@MainActor @Suite struct ChannelComponentsTests {
    init() {
        ExitWatch.install()
    }

    /// A sidebar list of one place's row, `width` wide, in a window never ordered in, which lays
    /// out its row's constraints; the window, the list, its row and the row's cell.
    static func listed(_ row: ChannelRow, width: Double = 236) throws -> (NSWindow, SailList, NSView, SidebarRowCell) {
        let list = SailList(rowStyle: .sidebar, look: .light, mono: try ControlsTests.mono())
        list.entries = [.item(SidebarRowCell.item(id: "row", row, look: .light, mono: try ControlsTests.mono()))]
        list.frame = NSRect(x: 0, y: 0, width: width, height: Double(list.rect(ofRow: 0).maxY))
        let window = TestWindow(contentRect: list.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = Backdrop(NSColor(Tint(Look.light.surface)), holding: list)
        list.layoutSubtreeIfNeeded()
        let view = try #require(list.rowView(atRow: 0, makeIfNecessary: true))
        view.layoutSubtreeIfNeeded()
        let cell = try #require(WorkComponentsTests.views(in: view).compactMap { $0 as? SidebarRowCell }.first)
        return (window, list, view, cell)
    }

    /// Where a label's words stand, its frame less AppKit's own room round them.
    static func box(_ view: NSView) -> NSRect {
        view.alignmentRect(forFrame: view.frame)
    }

    /// The name's weight and ink as drawn.
    static func drawn(_ cell: SidebarRowCell) -> (weight: NSFont.Weight?, ink: NSColor?) {
        let words = cell.label.attributedStringValue
        let font = words.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        let weight = (font?.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat
        return (weight.map { NSFont.Weight($0) }, words.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
    }

    /// A read channel's name is regular in the secondary ink, and semibold in full ink under the
    /// pointer and chosen; an unread one's is semibold in full ink at rest.
    @Test func aChannelsNameIsStrongWhileUnreadHoveredOrChosen() throws {
        let (_, list, view, cell) = try Self.listed(ChannelRow(name: "app"))
        #expect(Self.drawn(cell).weight == .medium && Self.drawn(cell).ink == NSColor(Look.light.textSecondary))
        Hover.put(over: view, true)
        #expect(Self.drawn(cell).weight == .semibold && Self.drawn(cell).ink == NSColor(Look.light.text), "under the pointer")
        Hover.put(over: view, false)
        #expect(Self.drawn(cell).weight == .medium)
        list.choose("row")
        #expect(Self.drawn(cell).weight == .semibold && Self.drawn(cell).ink == NSColor(Look.light.text), "chosen")
        let (_, _, _, unread) = try Self.listed(ChannelRow(name: "acme", unread: true))
        #expect(Self.drawn(unread).weight == .semibold && Self.drawn(unread).ink == NSColor(Look.light.text), "unread")
    }

    /// A channel is led by its `#`, a bare tile at the row's own
    /// start (a place keeps no disclosure slot), the name a row's gap after it; a channel's paused
    /// agents are its quiet paused glyph at the row's end, "Agents paused" its word on hover, to
    /// VoiceOver as its value and with the row's name as the row's, and nothing is said of one whose
    /// are not.
    @Test func aPlaceIsLedByItsSignAndSaysItsAgentsPaused() throws {
        let (_, _, _, channel) = try Self.listed(ChannelRow(name: "finance", agentsPaused: true))
        let tile = try #require(channel.tile)
        #expect(tile.bare && near(tile.frame.minX, 0), "the sign at \(tile.frame)")
        #expect(near(Self.box(channel.label).minX, Double(tile.frame.maxX) + RowStyle.gap), "the name at \(Self.box(channel.label))")
        let glyph = try #require(channel.glyph)
        #expect(channel.note == nil && !glyph.isHidden && glyph.status == Status(.paused, said: "Agents paused") && glyph.tip == "Agents paused")
        #expect(glyph.accessibilityValue() as? String == "Agents paused" && near(glyph.frame.maxX, channel.bounds.width), "the glyph at \(glyph.frame)")
        #expect(glyph.frame.size == NSSize(width: StatusGlyph.side, height: StatusGlyph.side) && near(glyph.frame.midY, channel.bounds.midY))
        #expect(SidebarRowCell.item(id: "row", ChannelRow(name: "finance", agentsPaused: true), look: .light, mono: try ControlsTests.mono()).voice == "finance, Agents paused")
        let (_, _, _, quiet) = try Self.listed(ChannelRow(name: "app"))
        #expect(quiet.note == nil && quiet.glyph == nil)
        let (_, _, _, unconfirmed) = try Self.listed(ChannelRow(name: "design", pending: true, unconfirmed: true))
        #expect(unconfirmed.note?.stringValue == "Not confirmed" && unconfirmed.glyph == nil)
    }

    /// A channel being created is dimmed and cannot be chosen, and its name stays quiet under the pointer.
    @Test func aChannelBeingCreatedIsDimmedAndOpensNothing() throws {
        let (_, list, view, cell) = try Self.listed(ChannelRow(name: "design", pending: true))
        #expect(cell.alphaValue == Look.dim && !list.tableView(list, shouldSelectRow: 0))
        Hover.put(over: view, true)
        #expect(Self.drawn(cell).weight == .medium)
        let (_, _, _, made) = try Self.listed(ChannelRow(name: "design"))
        #expect(made.alphaValue == 1)
    }

    /// New Channel keeps the same room under its name whatever it says there, so nothing moves: a name too long says so with no
    /// name offered, and a refusal longer than the room is cut to it, said whole on hover.
    @Test func newChannelSaysWhatIsWrongInTheRoomItKeeps() throws {
        let sheet = Sheet.newChannel(look: .light, titleFont: try TitleFont(directory: ControlsTests.fonts), mono: try ControlsTests.mono())
        let field = try #require(sheet.field)
        sheet.show(NewChannelFacts(name: ""))
        let rested = sheet.window.frame.height
        sheet.show(NewChannelFacts(name: String(repeating: "design-", count: 10)))
        #expect(field.error == "At most 64 characters." && field.remedy == nil && sheet.window.frame.height == rested)
        let long = String(repeating: "Channel name 'app' is already taken by a channel you cannot see. ", count: 3)
        sheet.show(NewChannelFacts(name: "app", stage: .refused(long)))
        let said = try #require(field.error)
        #expect(said.hasSuffix("\u{2026}") && said.count < long.count && field.tip == long && sheet.window.frame.height == rested)
        #expect(field.height(forWidth: Sheet.fieldWidth) <= Sheet.room(of: field))
        sheet.show(NewChannelFacts(name: "app", stage: .refused("Channel name 'app' is already taken.")))
        #expect(field.error == "Channel name 'app' is already taken." && field.tip == nil && sheet.window.frame.height == rested)
    }

    /// A name too long for its row is cut at its end and said whole on hover; the glyph at its end stays whole.
    @Test func aLongNameIsCutAndSaidOnHover() throws {
        let long = String(repeating: "billing-and-invoicing-", count: 4)
        let (_, _, _, cell) = try Self.listed(ChannelRow(name: long, agentsPaused: true), width: 200)
        #expect(cell.label.tip == long && Double(cell.label.frame.width) < Double(cell.label.intrinsicContentSize.width))
        let glyph = try #require(cell.glyph)
        #expect(near(glyph.frame.width, StatusGlyph.side) && glyph.frame.minX >= Self.box(cell.label).maxX, "the glyph at \(glyph.frame), the name at \(Self.box(cell.label))")
        let (_, _, _, unconfirmed) = try Self.listed(ChannelRow(name: long, pending: true, unconfirmed: true), width: 200)
        let note = try #require(unconfirmed.note)
        #expect(unconfirmed.label.tip == long && near(Self.box(note).width, note.intrinsicContentSize.width) && Self.box(note).minX >= Self.box(unconfirmed.label).maxX, "the note at \(Self.box(note)), \(note.intrinsicContentSize)")
    }

    static let members = ChannelMembers(people: [.init(name: "Ada", you: true), .init(name: "Grace")], agents: ["Claude, for Ada"])

    /// Add People keeps its list where it is whatever is said: the list runs from edge to edge straight under the filter, with no
    /// room kept between them, the footer under it, its rows' words on the sheet's column; what is said of an add (a refusal, an
    /// outcome not known, the connection's word) is said in the footer before the buttons, cut to its room and whole on hover, in
    /// both reading directions.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func addPeopleKeepsItsListWhereItIsWhateverItSays(_ direction: NSUserInterfaceLayoutDirection) throws {
        let titleFont = try TitleFont(directory: ControlsTests.fonts), mono = try ControlsTests.mono()
        let list = PeopleList(look: .light, mono: mono, titleFont: titleFont)
        let sheet = Sheet.addPeople(list: list.listed, look: .light, titleFont: titleFont, mono: mono)
        let field = try #require(sheet.field), note = try #require(sheet.note), content = sheet.laidOut()
        content.userInterfaceLayoutDirection = direction
        let people = AddPeopleFacts.People.read((0 ..< 9).map { Candidate(id: "p\($0)", name: "Person \($0)", handle: "p\($0)") })
        func shown(_ facts: AddPeopleFacts) -> NSRect {
            list.show(facts)
            sheet.show(facts)
            content.layoutSubtreeIfNeeded()
            return list.frame
        }
        let rested = shown(AddPeopleFacts(people: .reading)), tall = sheet.window.frame.height
        #expect(rested.minX == 0 && Double(rested.width) == Sheet.width && Double(rested.height) == PeopleList.tall && PeopleList.tall == 5 * RowStyle.list.height)
        let under = Double(rested.minY) - Double(field.frame.maxY) + Look.controlRoom
        #expect(under == SheetMeasure.gap, "the list stands a gap under the filter's box, no room kept between them")
        #expect(Double(sheet.confirm.frame.minY) > Double(rested.maxY) && !list.spinner.isHidden && list.state == nil && list.list.numberOfRows == 0)
        #expect(note.stringValue.isEmpty && sheet.said == Sheet.Said())
        let long = String(repeating: "Channel members must not exceed 1000 active members. ", count: 4)
        let facts = [
            AddPeopleFacts(people: people), AddPeopleFacts(people: people, filter: "zz"), AddPeopleFacts(people: .read([])),
            AddPeopleFacts(people: .failed("Sail could not reach the control plane: gone", again: "Try again")),
            AddPeopleFacts(people: people, chosen: "p1", stage: .refused(long)), AddPeopleFacts(people: people, chosen: "p1", stage: .unconfirmed),
        ]
        for fact in facts {
            let said = String(describing: fact.place) + ", " + String(describing: fact.stage)
            #expect(shown(fact) == rested && sheet.window.frame.height == tall, Comment(rawValue: said))
            if let state = list.state { #expect(list.bounds.contains(state.frame), Comment(rawValue: said + ": " + String(describing: state.frame))) }
        }
        #expect(sheet.said == Sheet.Said(error: "Not known whether they were added.", remedy: "Add asks again.") && field.error == nil && field.remedy == nil)
        #expect(note.stringValue == "Not known whether they were added.\nAdd asks again." && !field.isEnabled && !list.list.isEnabled && list.chosen == "p1")
        let buttons = [sheet.cancel.frame, sheet.confirm.frame], row = buttons[0].union(buttons[1])
        #expect(note.frame.minY >= row.minY - 1 && note.frame.maxY <= row.maxY + 1 && !note.frame.intersects(buttons[0]) && content.bounds.contains(note.frame), "the note stands in the footer beside the buttons")
        #expect(direction == .rightToLeft ? note.frame.minX > buttons[0].maxX : note.frame.maxX < buttons[0].minX)
        let start = direction == .rightToLeft ? Sheet.width - Double(note.frame.maxX) : Double(note.frame.minX)
        #expect(start + NSTextField.labelPadding == SheetMeasure.padding, "its words start on the sheet's column, as the filter's and the rows' do")
        #expect(direction == .rightToLeft ? buttons[1].maxX < buttons[0].minX + 1 && buttons[1].minX < Sheet.width / 2 : buttons[0].maxX < buttons[1].minX + 1 && buttons[1].maxX > Sheet.width / 2)
        _ = shown(facts[4])
        #expect(sheet.said.error == long && note.tip == long.trimmingCharacters(in: .whitespaces) && note.tooltip?.onlyWhenCut == true && note.maximumNumberOfLines == 2)
        _ = shown(AddPeopleFacts(people: people, chosen: "p1", stage: .adding))
        #expect(sheet.confirm.busyWord == "Adding" && !sheet.cancel.isEnabled && !field.isEnabled && sheet.said == Sheet.Said() && note.stringValue.isEmpty && note.tip == nil)
        _ = shown(AddPeopleFacts(people: people, chosen: "p1"))
        #expect(list.list.numberOfRows == 9 && list.chosen == "p1" && sheet.confirm.isEnabled && sheet.cancel.isEnabled && list.spinner.isHidden)
        #expect(Double(list.scroll.frame.minX) == SheetMeasure.padding - RowStyle.list.leading && Double(list.scroll.frame.maxX) == Sheet.width - SheetMeasure.padding + RowStyle.list.leading)
        list.move(1)
        list.move(1)
        #expect(list.chosen == "p3")
        _ = shown(AddPeopleFacts(people: people, filter: "8", chosen: "p3"))
        #expect(list.list.numberOfRows == 1 && list.chosen == nil, "one the filter hides is chosen no more")
        _ = shown(AddPeopleFacts(people: people, closed: "Signed out"))
        #expect(sheet.said == Sheet.Said(help: "Signed out") && note.stringValue == "Signed out" && !field.isEnabled && !sheet.confirm.isEnabled && sheet.cancel.isEnabled)
    }

    /// The list says what it is to VoiceOver and takes the keys after the filter, before the buttons; a hairline runs over its
    /// first row only while rows are scrolled under it.
    @Test func thePeopleListIsNamedReachedByTabAndRuledWhileScrolled() throws {
        let titleFont = try TitleFont(directory: ControlsTests.fonts), mono = try ControlsTests.mono()
        let list = PeopleList(look: .light, mono: mono, titleFont: titleFont)
        let sheet = Sheet.addPeople(list: list.listed, look: .light, titleFont: titleFont, mono: mono)
        let content = sheet.laidOut()
        #expect(list.list.accessibilityLabel() == "People who can be added")
        #expect(sheet.field?.field.nextKeyView === list.list && list.list.nextKeyView === sheet.cancel && sheet.cancel.nextKeyView === sheet.confirm && sheet.confirm.nextKeyView === sheet.field?.field)
        let facts = AddPeopleFacts(people: .read((0 ..< 9).map { Candidate(id: "p\($0)", name: "Person \($0)", handle: "p\($0)") }))
        list.show(facts)
        sheet.show(facts)
        content.layoutSubtreeIfNeeded()
        #expect(list.edge.isHidden && Double(list.edge.frame.height) == Look.hairline && list.edge.frame.minY == 0 && list.edge.frame.width == list.bounds.width)
        list.scroll.contentView.scroll(to: NSPoint(x: 0, y: RowStyle.list.height))
        list.scrolled()
        #expect(!list.edge.isHidden)
        list.scroll.contentView.scroll(to: .zero)
        list.scrolled()
        #expect(list.edge.isHidden)
    }

    /// New Channel, which holds no list, still says what is wrong under its name, and nothing in its footer.
    @Test func aSheetWithNoListSaysWhatIsWrongUnderItsField() throws {
        let sheet = Sheet.newChannel(look: .light, titleFont: try TitleFont(directory: ControlsTests.fonts), mono: try ControlsTests.mono())
        sheet.show(NewChannelFacts(name: "app", stage: .refused("Channel name 'app' is already taken.")))
        #expect(sheet.note == nil && sheet.field?.error == "Channel name 'app' is already taken." && sheet.said == Sheet.Said(error: "Channel name 'app' is already taken."))
    }
}
