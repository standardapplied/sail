import AppKit
import SailControls
import SailLook

/// A channel's header bar over its threads: live and in each word the connection says, its
/// controls in their states, a long name, narrow, right to left.
@MainActor
extension GalleryEntry {
    static let channelHeader = GalleryEntry(name: "channel-header", title: "Channel header", columns: 2, specimens: channelHeaders)

    /// The widths it is shown at: wide, narrow, and the threads column's least, where every word the
    /// connection says is said on hover over the name; between, where Reconnecting's mark stands
    /// alone and where Signed out is said in what is left after the name's least.
    static let headerWide = 640.0, headerNarrow = 360.0, headerLeast = 260.0, headerMark = 300.0, headerWord = 340.0
    static let longChannel = "billing-and-invoicing-platform-reliability-and-on-call-rotation"

    static func channelHeaders(look: Look, mono: LabelFont) -> [Specimen] {
        func bar(_ label: String, name: String = "app", members: ChannelMembers = everyone, connection: ChannelConnection = .live, pose: Pose = Pose(), put: @escaping @MainActor (ChannelHeader) -> Void = { _ in }) -> Specimen {
            header(label, name, members: members, connection, look: look, mono: mono, pose: pose, put: put)
        }
        let off: @MainActor (ChannelHeader) -> Void = { $0.newThread.isEnabled = false }
        return [
            bar("live, at rest"),
            bar("reconnecting", connection: .reconnecting),
            bar("signed out, New Thread disabled", connection: .signedOut, put: off),
            bar("update Sail, New Thread disabled", connection: .needsUpdate, put: off),
            bar("New Thread, hover") { Hover.put(over: $0.newThread, true) },
            bar("New Thread, pressed") {
                Hover.put(over: $0.newThread, true)
                $0.newThread.highlight(true)
            },
            bar("members, hover") { Hover.put(over: $0.members.button, true) },
            bar("members, open") { $0.members.button.held = true },
            bar("just you", members: justYou),
            bar("overflow", name: longChannel),
            bar("overflow, reconnecting", name: longChannel, connection: .reconnecting),
            bar("narrow", name: longChannel, pose: Pose(width: headerNarrow)),
            bar("right to left", name: longChannel, pose: Pose(rightToLeft: true)),
            bar("right to left, reconnecting, narrow", name: longChannel, connection: .reconnecting, pose: Pose(width: headerNarrow, rightToLeft: true)),
            bar("least, live", name: longChannel, pose: Pose(width: headerLeast)),
            bar("least, reconnecting: on hover", name: longChannel, connection: .reconnecting, pose: Pose(width: headerLeast)),
            bar("least, signed out: on hover", name: longChannel, connection: .signedOut, pose: Pose(width: headerLeast)),
            bar("least, right to left, reconnecting", name: longChannel, connection: .reconnecting, pose: Pose(width: headerLeast, rightToLeft: true)),
            bar("reconnecting, its mark alone", name: longChannel, connection: .reconnecting, pose: Pose(width: headerMark)),
            bar("signed out, in what is left", name: longChannel, connection: .signedOut, pose: Pose(width: headerWord)),
        ]
    }

    static func header(
        _ label: String, _ name: String, members: ChannelMembers, _ connection: ChannelConnection, look: Look, mono: LabelFont, pose: Pose,
        put: @escaping @MainActor (ChannelHeader) -> Void
    ) -> Specimen {
        let header = ChannelHeader(name: name, members: members, connection: connection, look: look, mono: mono) {}
        let size = NSSize(width: pose.width ?? headerWide, height: ChannelHeaderMeasure.height)
        header.frame = NSRect(origin: .zero, size: size)
        return Specimen(label: label, view: header, size: size, rightToLeft: pose.rightToLeft) { _ in
            header.layoutSubtreeIfNeeded()
            put(header)
        }
    }
}
