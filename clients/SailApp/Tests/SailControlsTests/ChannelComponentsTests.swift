import AppKit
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
    /// agents are said at the row's end and nothing is said of one whose are not.
    @Test func aPlaceIsLedByItsSignAndSaysItsAgentsPaused() throws {
        let (_, _, _, channel) = try Self.listed(ChannelRow(name: "finance", agentsPaused: true))
        let tile = try #require(channel.tile)
        #expect(tile.bare && tile.icon == nil && near(tile.frame.minX, 0), "the sign at \(tile.frame)")
        #expect(near(Self.box(channel.label).minX, Double(tile.frame.maxX) + RowStyle.gap), "the name at \(Self.box(channel.label))")
        let note = try #require(channel.note)
        #expect(!note.isHidden && note.stringValue == "Agents paused" && near(Self.box(note).maxX, channel.bounds.width), "the note at \(Self.box(note))")
        let (_, _, _, quiet) = try Self.listed(ChannelRow(name: "app"))
        #expect(quiet.note == nil)
        let (_, _, _, mac) = try Self.listed(.thisMac())
        #expect(mac.tile?.bare == true && mac.tile?.icon == .laptop && mac.label.stringValue == "This Mac")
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

    /// A name too long for its row is cut at its end and said whole on hover; the note stays whole.
    @Test func aLongNameIsCutAndSaidOnHover() throws {
        let long = String(repeating: "billing-and-invoicing-", count: 4)
        let (_, _, _, cell) = try Self.listed(ChannelRow(name: long, agentsPaused: true), width: 200)
        #expect(cell.label.tip == long && Double(cell.label.frame.width) < Double(cell.label.intrinsicContentSize.width))
        let note = try #require(cell.note)
        #expect(near(Self.box(note).width, note.intrinsicContentSize.width) && Self.box(note).minX >= Self.box(cell.label).maxX, "the note at \(Self.box(note)), \(note.intrinsicContentSize)")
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
