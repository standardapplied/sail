import SailControls
import SailLook

/// The sidebar's place row: a channel in each state, one being created, This Mac, and the Inbox with
/// open items and with none, at the left panel's standard width and at its least.
@MainActor
extension GalleryEntry {
    static let channelRow = GalleryEntry(name: "channel-row", title: "Channel row", columns: 3, specimens: channelRows)

    /// The left panel's standard and least widths.
    static let sidebar = 236.0, sidebarLeast = 200.0

    static func channelRows(look: Look, mono: LabelFont) -> [Specimen] {
        let read = ChannelRow(name: "app"), unread = ChannelRow(name: "acme", unread: true)
        let paused = ChannelRow(name: "finance", agentsPaused: true), pausedUnread = ChannelRow(name: "finance", unread: true, agentsPaused: true)
        let long = ChannelRow(name: "billing-and-invoicing-platform-reliability", unread: true)
        let longPaused = ChannelRow(name: "billing-and-invoicing-platform-reliability", agentsPaused: true)
        func place(_ label: String, _ row: ChannelRow, _ pose: Pose = Pose()) -> Specimen {
            listed(label, SidebarRowCell.item(id: "row", row, look: look, mono: mono), style: .sidebar, width: sidebar, look: look, mono: mono, pose: pose)
        }
        func inbox(_ label: String, open: Int, _ pose: Pose = Pose()) -> Specimen {
            listed(label, SidebarRowCell.inbox(id: "row", open: open, look: look, mono: mono), style: .sidebar, width: sidebar, look: look, mono: mono, pose: pose)
        }
        return [
            place("rest, read", read),
            place("hover", read, Pose(hovered: true)),
            place("chosen, the keys", read, Pose(chosen: true, keys: true)),
            place("unread", unread),
            place("unread, hover", unread, Pose(hovered: true)),
            place("unread and chosen", unread, Pose(chosen: true)),
            place("agents paused", paused),
            place("agents paused, unread", pausedUnread),
            place("agents paused, chosen", paused, Pose(chosen: true)),
            place("overflow", long),
            place("overflow, agents paused", longPaused),
            place("narrow, agents paused", longPaused, Pose(width: sidebarLeast)),
            place("being created", ChannelRow(name: "design", pending: true)),
            place("being created, hover", ChannelRow(name: "design", pending: true), Pose(hovered: true)),
            place("being created, narrow", ChannelRow(name: "billing-and-invoicing-platform-reliability", pending: true), Pose(width: sidebarLeast)),
            place("This Mac", .thisMac()),
            place("This Mac, unread", .thisMac(unread: true)),
            place("This Mac, chosen", .thisMac(), Pose(chosen: true)),
            inbox("Inbox, 3 open", open: 3),
            inbox("Inbox, none open", open: 0),
            inbox("Inbox, 3 open, chosen", open: 3, Pose(chosen: true)),
            inbox("Inbox, 128 open, narrow, hover", open: 128, Pose(width: sidebarLeast, hovered: true)),
            place("right to left", unread, Pose(rightToLeft: true)),
            place("right to left, paused, hover", longPaused, Pose(hovered: true, rightToLeft: true)),
            place("right to left, This Mac", .thisMac(), Pose(chosen: true, rightToLeft: true)),
            inbox("right to left, Inbox, 3 open", open: 3, Pose(rightToLeft: true)),
        ]
    }
}
