import AppKit
import SailAPI
@testable import SailControls
import SailKitTestSupport
import SailLook
import Testing

/// A channel's sidebar row, its members button and its header, each laid out offscreen (no window
/// ordered in, no list of members opened) and put in its states through what it takes: the
/// pointer put over it, a choice, its width, its connection, a click's action.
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
        #expect(Self.drawn(cell).weight == .regular && Self.drawn(cell).ink == NSColor(Look.light.textSecondary))
        Hover.put(over: view, true)
        #expect(Self.drawn(cell).weight == .semibold && Self.drawn(cell).ink == NSColor(Look.light.text), "under the pointer")
        Hover.put(over: view, false)
        #expect(Self.drawn(cell).weight == .regular)
        list.choose("row")
        #expect(Self.drawn(cell).weight == .semibold && Self.drawn(cell).ink == NSColor(Look.light.text), "chosen")
        let (_, _, _, unread) = try Self.listed(ChannelRow(name: "acme", unread: true))
        #expect(Self.drawn(unread).weight == .semibold && Self.drawn(unread).ink == NSColor(Look.light.text), "unread")
    }

    /// A channel is led by its `#` and This Mac by its laptop, each a bare tile at the row's own
    /// start (a place keeps no disclosure slot), the name a row's gap after it; a channel's paused
    /// agents are its quiet paused glyph at the row's end, "Agents paused" its word on hover, to
    /// VoiceOver as its value and with the row's name as the row's, and nothing is said of one whose
    /// are not.
    @Test func aPlaceIsLedByItsSignAndSaysItsAgentsPaused() throws {
        let (_, _, _, channel) = try Self.listed(ChannelRow(name: "finance", agentsPaused: true))
        let tile = try #require(channel.tile)
        #expect(tile.bare && tile.icon == nil && near(tile.frame.minX, 0), "the sign at \(tile.frame)")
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
        let (_, _, _, mac) = try Self.listed(.thisMac())
        #expect(mac.tile?.bare == true && mac.tile?.icon == .laptop && mac.label.stringValue == "This Mac")
    }

    /// The Inbox is led by its icon as This Mac is by its laptop; with open items its name is strong in full ink and their count is
    /// said at its end, and VoiceOver hears it; with none, it is quiet as a read channel and says no count.
    @Test func theInboxCountsItsOpenItemsAndSaysNoneAtNone() throws {
        func listed(_ open: Int) throws -> (SailList, SidebarRowCell) {
            let list = SailList(rowStyle: .sidebar, look: .light, mono: try ControlsTests.mono())
            list.entries = [.item(SidebarRowCell.inbox(id: "inbox", open: open, look: .light, mono: try ControlsTests.mono()))]
            list.frame = NSRect(x: 0, y: 0, width: 236, height: Double(list.rect(ofRow: 0).maxY))
            let view = try #require(list.rowView(atRow: 0, makeIfNecessary: true))
            view.layoutSubtreeIfNeeded()
            return (list, try #require(WorkComponentsTests.views(in: view).compactMap { $0 as? SidebarRowCell }.first))
        }
        let (list, three) = try listed(3)
        #expect(three.tile?.bare == true && three.tile?.icon == InboxWords.icon && three.label.stringValue == InboxWords.inbox)
        #expect(three.note?.stringValue == "3" && three.note?.isHidden == false)
        #expect(Self.drawn(three).weight == .semibold && Self.drawn(three).ink == NSColor(Look.light.text))
        #expect(list.entries.first.map { if case let .item(item) = $0 { item.voice } else { "" } } == "Inbox, 3 open")
        let (quietList, none) = try listed(0)
        #expect(none.note == nil && Self.drawn(none).weight == .regular && Self.drawn(none).ink == NSColor(Look.light.textSecondary))
        #expect(quietList.entries.first.map { if case let .item(item) = $0 { item.voice } else { "" } } == "Inbox")
    }

    /// A channel being created is dimmed and cannot be chosen, and its name stays quiet under the pointer.
    @Test func aChannelBeingCreatedIsDimmedAndOpensNothing() throws {
        let (_, list, view, cell) = try Self.listed(ChannelRow(name: "design", pending: true))
        #expect(cell.alphaValue == Look.dim && !list.tableView(list, shouldSelectRow: 0))
        Hover.put(over: view, true)
        #expect(Self.drawn(cell).weight == .regular)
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

    /// The button is quiet and small, the people icon and the count, named Members on hover; its
    /// list's rows are the people under their eyebrow, the person marked You, then the agents
    /// under theirs; the count follows the members.
    @Test func theMembersButtonCountsAndListsThePeopleThenTheAgents() throws {
        let members = MembersButton(Self.members, look: .light, mono: try ControlsTests.mono())
        #expect(members.button.title == "2" && members.button.icon == .people && members.button.kind == .quiet && members.button.size == .small)
        #expect(members.button.tip == "Members" && members.picker.side == .under)
        let items = MembersButton.items(Self.members)
        #expect(items.map(\.row.title) == ["Ada", "Grace", "Claude, for Ada"] && items.map(\.head) == ["People", "People", "Agents"])
        #expect(items.map(\.row.detail) == ["You", nil, nil])
        members.members = ChannelMembers(people: [.init(name: "Ada", you: true)])
        #expect(members.button.title == "1" && MembersButton.items(members.members).map(\.head) == ["People"])
    }

    /// While people can be added, the list ends with Add People, apart under a divider, and choosing it tells; else it has no such row.
    @Test func theMembersListEndsWithAddPeopleOnlyWhilePeopleCanBeAdded() throws {
        let members = MembersButton(Self.members, look: .light, mono: try ControlsTests.mono())
        #expect(!members.adds && MembersButton.items(Self.members, adds: false) == MembersButton.items(Self.members))
        let items = MembersButton.items(Self.members, adds: true)
        #expect(items.map(\.row.title) == ["Ada", "Grace", "Claude, for Ada", "Add People"] && items.map(\.divided) == [false, false, false, true])
        #expect(items.last?.row.lead == .icon(.plus) && items.last?.head == nil && items.last == MembersButton.addPeople)
    }

    /// The list is said again while it is open, as someone joins or the store stops asking: what a choice tells is decided by the row
    /// chosen among the rows it holds then, never by where Add People stood when it opened.
    @Test func addPeopleIsToldByTheRowChosenAmongTheRowsHeldNow() throws {
        let members = MembersButton(Self.members, look: .light, mono: try ControlsTests.mono())
        var told = 0
        members.onAddPeople = { told += 1 }
        members.adds = true
        members.picker.list.show(MembersButton.items(Self.members, adds: true), highlightingOne: false)
        members.chose(2)
        #expect(told == 0)
        members.chose(3)
        #expect(told == 1)
        let joined = ChannelMembers(people: [.init(name: "Ada", you: true), .init(name: "Grace"), .init(name: "Add People")], agents: ["Claude, for Ada"])
        members.picker.list.relist(MembersButton.items(joined, adds: true))
        members.chose(3)
        members.chose(2)
        #expect(told == 1, "where it stood when the list opened, and a person of its name, tell nothing")
        members.chose(4)
        #expect(told == 2)
        members.picker.list.relist(MembersButton.items(joined, adds: false))
        members.chose(3)
        members.chose(4)
        #expect(told == 2)
    }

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
            AddPeopleFacts(people: .failed("Sail could not reach the control plane: gone", again: "Try Again")),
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

    static func header(_ name: String = "app", width: Double = 640, connection: ChannelConnection = .live, direction: NSUserInterfaceLayoutDirection = .leftToRight, made: @escaping @MainActor () -> Void = {}) throws -> ChannelHeader {
        let header = ChannelHeader(name: name, members: members, connection: connection, look: .light, mono: try ControlsTests.mono(), onNewThread: made)
        header.userInterfaceLayoutDirection = direction
        header.frame = NSRect(x: 0, y: 0, width: width, height: ChannelHeaderMeasure.height)
        header.layoutSubtreeIfNeeded()
        return header
    }

    /// The name ends where it ends whatever the connection says: the room for the widest word is
    /// kept while live too, where nothing is said; Reconnecting alone shows the working mark, before
    /// its word, at the room's end.
    @Test func theConnectionsRoomIsKeptWhetherOrNotItSaysAWord() throws {
        let long = String(repeating: "billing-and-invoicing-", count: 6)
        let header = try Self.header(long)
        let live = header.title.frame
        #expect(header.word.isHidden && header.spinner.isHidden)
        for connection in ChannelConnection.allCases {
            header.connection = connection
            header.layoutSubtreeIfNeeded()
            #expect(header.title.frame == live, "\(connection): the name stands at \(header.title.frame), live at \(live)")
            #expect(header.word.isHidden == (connection == .live) && header.word.stringValue == connection.said ?? "" && header.spinner.isHidden == !connection.working)
            if let said = connection.said {
                let room = header.arrangement.room
                #expect(near(header.word.frame.maxX, room.maxX) && header.word.frame.minX >= room.minX - 0.5, "\(said) at \(header.word.frame) in \(room)")
            }
        }
        header.connection = .reconnecting
        header.layoutSubtreeIfNeeded()
        #expect(header.spinner.frame.maxX <= header.word.frame.minX - ChannelHeaderMeasure.gap + 0.5 && header.spinner.frame.minX >= header.arrangement.room.minX - 0.5)
        #expect(header.arrangement.room.width == ChannelHeader.connectionRoom && ChannelHeader.connectionRoom > 0)
    }

    /// At its end New Thread, the trailing inset from the edge, the members button a gap before it;
    /// narrow, the name is cut and said whole on hover while the count and New Thread stay whole;
    /// right to left, all of it mirrored.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aNarrowHeaderCutsTheNameAndKeepsItsControls(_ direction: NSUserInterfaceLayoutDirection) throws {
        let rightToLeft = direction == .rightToLeft
        func box(_ button: SailButton) -> NSRect {
            button.alignmentRect(forFrame: button.frame)
        }
        let wide = try Self.header(width: 640, direction: direction)
        #expect(wide.title.stringValue == "app" && near(wide.title.frame.width, wide.title.cell?.cellSize.width.rounded(.up) ?? 0), "\(direction): \(wide.title.frame)")
        let made = box(wide.newThread), counted = box(wide.members.button)
        #expect(near(rightToLeft ? made.minX : made.maxX, rightToLeft ? ChannelHeaderMeasure.trailing : 640 - ChannelHeaderMeasure.trailing), "\(direction): New Thread at \(made)")
        #expect(near(rightToLeft ? counted.minX - made.maxX : made.minX - counted.maxX, ChannelHeaderMeasure.gap), "\(direction): members at \(counted)")
        #expect(near(made.height, ChannelHeaderMeasure.control.height) && near(made.midY, ChannelHeaderMeasure.height / 2))
        #expect(near(rightToLeft ? wide.sign.frame.maxX : wide.sign.frame.minX, rightToLeft ? 640 - ChannelHeaderMeasure.leading : ChannelHeaderMeasure.leading), "\(direction): the sign at \(wide.sign.frame)")
        let long = String(repeating: "billing-and-invoicing-", count: 6)
        let narrow = try Self.header(long, width: 360, direction: direction)
        let room = narrow.arrangement.room
        #expect(narrow.title.tip == long && Double(narrow.title.frame.width) < Double(narrow.title.cell?.cellSize.width ?? 0), "\(direction): the name is whole in \(narrow.title.frame)")
        let members = box(narrow.members.button)
        #expect(narrow.arrangement.fit == .kept && room.width == 0, "\(direction): live at 360 pt, the name takes the room")
        #expect(rightToLeft ? narrow.title.frame.minX >= members.maxX + ChannelHeaderMeasure.gap - 0.5 : narrow.title.frame.maxX <= members.minX - ChannelHeaderMeasure.gap + 0.5, "\(direction): the name runs into the members")
        for button in [narrow.members.button, narrow.newThread] {
            #expect(near(box(button).width, button.intrinsicContentSize.width), "\(direction): \(button.title) is cut")
        }
    }

    /// From the threads column's least width up, in both directions and whatever the connection
    /// says, nothing in the bar overlaps or leaves it, the name keeps its least, and the members and
    /// New Thread stand where they stand live; where the room for the widest word is kept, the name
    /// does too.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func nothingInANarrowHeaderOverlaps(_ direction: NSUserInterfaceLayoutDirection) throws {
        let long = String(repeating: "billing-and-invoicing-", count: 6)
        for width in stride(from: 260.0, through: 700, by: 4) {
            let header = try Self.header(long, width: width, direction: direction)
            let live = (header.title.frame, header.members.button.frame, header.newThread.frame), kept = header.arrangement.room.width == ChannelHeader.connectionRoom
            for connection in ChannelConnection.allCases {
                header.connection = connection
                header.layoutSubtreeIfNeeded()
                let parts: [(String, NSView)] = [("sign", header.sign), ("name", header.title), ("word", header.word), ("mark", header.spinner), ("members", header.members.button), ("New Thread", header.newThread)]
                let shown = parts.filter { !$0.1.isHidden }
                for (index, (name, view)) in shown.enumerated() {
                    #expect(header.bounds.contains(view.frame), "\(width) pt \(direction) \(connection): \(name) \(view.frame) leaves the bar")
                    for (other, beside) in shown.dropFirst(index + 1) {
                        #expect(view.frame.intersection(beside.frame).width < 0.5, "\(width) pt \(direction) \(connection): \(name) \(view.frame) overlaps \(other) \(beside.frame)")
                    }
                }
                #expect(Double(header.title.frame.width) >= ChannelHeaderMeasure.nameLeast - 0.5, "\(width) pt \(direction) \(connection): the name is \(header.title.frame.width) pt")
                #expect(header.members.button.frame == live.1 && header.newThread.frame == live.2, "\(width) pt \(direction) \(connection): the controls moved")
                if kept { #expect(header.title.frame == live.0, "\(width) pt \(direction) \(connection): the name moved in the kept room") }
            }
        }
    }

    /// Narrow, the connection is said in what is left beside the name's least: Signed out in words,
    /// Reconnecting by its mark alone with its word on hover, and with no room at all, on hover
    /// over the name. At the threads column's least width every word is said on hover.
    @Test func aNarrowHeaderSaysTheConnectionInWhatIsLeft() throws {
        let fits = { (width: Double, connection: ChannelConnection) throws -> ChannelHeader in
            let header = try Self.header("app", width: width, connection: connection)
            return header
        }
        let widths = stride(from: 260.0, through: 640, by: 1)
        let worded = try widths.first { try fits($0, .signedOut).arrangement.fit == .word }
        let marked = try widths.first { try fits($0, .reconnecting).arrangement.fit == .mark }
        let signedOut = try fits(try #require(worded), .signedOut), reconnecting = try fits(try #require(marked), .reconnecting)
        #expect(!signedOut.word.isHidden && signedOut.title.tip == "app" && signedOut.title.tooltip?.onlyWhenCut == true)
        #expect(reconnecting.word.isHidden && !reconnecting.spinner.isHidden && reconnecting.spinner.tip == "Reconnecting")
        for connection in [ChannelConnection.reconnecting, .signedOut, .needsUpdate] {
            let least = try fits(260, connection)
            #expect(least.arrangement.fit == .onHover && least.word.isHidden && least.spinner.isHidden, "\(connection) at 260 pt")
            #expect(least.title.tip == "app · " + (connection.said ?? "") && least.title.tooltip?.onlyWhenCut == false)
        }
        #expect(try fits(640, .reconnecting).arrangement.fit == .kept && fits(640, .reconnecting).spinner.tip == nil)
    }

    /// New Thread's press is the header's; disabled, it is pressed no more.
    @Test func newThreadsPressIsTheHeaders() throws {
        var made = 0
        let header = try Self.header { made += 1 }
        #expect(header.newThread.title == "New Thread" && header.newThread.kind == .primary && header.newThread.size == .small)
        header.newThread.performClick(nil)
        #expect(made == 1)
        header.newThread.isEnabled = false
        header.newThread.performClick(nil)
        #expect(made == 1, "a disabled New Thread made a thread")
    }
}
