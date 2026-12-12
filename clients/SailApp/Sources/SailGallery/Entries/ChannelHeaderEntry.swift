import AppKit
import SailControls
import SailLook

/// A channel's header bar over its views: live and in each word the connection says, its
/// controls in their states, the switch between its threads and its board, a long name, narrow,
/// right to left.
@MainActor
extension GalleryEntry {
    static let channelHeader = GalleryEntry(name: "channel-header", title: "Channel header", columns: 2, specimens: channelHeaders)

    /// The widths it is shown at: wide, narrow, and the threads column's least, where every word the
    /// connection says is said on hover over the name; between, where Reconnecting's mark stands
    /// alone and where Signed out is said in what is left after the name's least.
    static let headerWide = 640.0, headerNarrow = 360.0, headerLeast = 260.0, headerMark = 300.0, headerWord = 340.0
    /// The width a header with the switch is shown narrow at: the threads' least and the thread's beside them, where it spans both.
    static let headerViews = 420.0
    static let longChannel = "billing-and-invoicing-platform-reliability-and-on-call-rotation"

    static func channelHeaders(look: Look, mono: LabelFont) -> [Specimen] {
        func bar(
            _ label: String, name: String = "app", members: ChannelMembers = everyone, connection: ChannelConnection = .live, parts: [ChannelPart] = [], chosen: ChannelPart = .threads,
            pose: Pose = Pose(), put: @escaping @MainActor (ChannelHeader) -> Void = { _ in }
        ) -> Specimen {
            let header = ChannelHeader(name: name, members: members, connection: connection, parts: parts, chosen: chosen, look: look, mono: mono) {}
            let size = NSSize(width: pose.width ?? headerWide, height: ChannelHeaderMeasure.height)
            header.frame = NSRect(origin: .zero, size: size)
            return Specimen(label: label, view: header, size: size, rightToLeft: pose.rightToLeft) { _ in
                header.layoutSubtreeIfNeeded()
                put(header)
            }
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
            bar("its views: Threads", parts: ChannelPart.allCases),
            bar("its views: Board", parts: ChannelPart.allCases, chosen: .board),
            bar("its views, Board under the pointer", parts: ChannelPart.allCases) { header in header.parts.map { Hover.put(over: $0, at: NSPoint(x: $0.rects[1].midX, y: $0.rects[1].midY)) } },
            bar("its views, reconnecting", name: longChannel, connection: .reconnecting, parts: ChannelPart.allCases, chosen: .board),
            bar("its views, narrow: the name cut before them", name: longChannel, parts: ChannelPart.allCases, pose: Pose(width: headerViews)),
            bar("its views, right to left", name: longChannel, connection: .reconnecting, parts: ChannelPart.allCases, chosen: .board, pose: Pose(rightToLeft: true)),
        ]
    }
}
