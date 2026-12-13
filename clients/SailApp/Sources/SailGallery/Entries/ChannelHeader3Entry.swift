import AppKit
import SailControls
import SailLook
import SailShell

/// The channel header with its three views, Threads | Board | Environment, as V5 would give it: each chosen, under the
/// pointer, reconnecting, with a long name, from a wide window down to the narrowest the channel's two columns are laid in,
/// right to left; and, narrower than the columns are ever laid, what would break.
@MainActor
extension GalleryEntry {
    static let channelHeader3 = GalleryEntry(name: "channel-header-3", title: "Channel header with three views", columns: 1, specimens: channelHeaders3)

    /// The bar's widths: the two columns beside the sidebar on a wide window, the threads' standard beside the thread's least,
    /// and the least the two columns are ever laid in.
    static let headerThreeWide = 944.0
    static let headerThreeStandard = ChannelsView.threadsWidth.standard + ThreadPane.least
    static let headerThreeLeast = ChannelsView.threadsWidth.least + ThreadPane.least

    static func channelHeaders3(look: Look, mono: LabelFont) -> [Specimen] {
        func bar(
            _ label: String, name: String = "app", connection: ChannelConnection = .live, chosen: ChannelPart = .environment, width: Double = headerThreeWide,
            rightToLeft: Bool = false, put: @escaping @MainActor (ChannelHeader) -> Void = { _ in }
        ) -> Specimen {
            let header = ChannelHeader(name: name, members: everyone, connection: connection, parts: ChannelPart.allCases, chosen: chosen, look: look, mono: mono) {}
            let size = NSSize(width: width, height: ChannelHeaderMeasure.height)
            header.frame = NSRect(origin: .zero, size: size)
            return Specimen(label: label, view: header, size: size, rightToLeft: rightToLeft) { _ in
                header.layoutSubtreeIfNeeded()
                put(header)
            }
        }
        let standard = headerThreeStandard, least = headerThreeLeast
        return [
            bar("wide: Environment chosen"),
            bar("wide: Threads chosen", chosen: .threads),
            bar("wide: Environment under the pointer", chosen: .board) { header in header.parts.map { Hover.put(over: $0, at: NSPoint(x: $0.rects[2].midX, y: $0.rects[2].midY)) } },
            bar("wide: a long name, reconnecting", name: longChannel, connection: .reconnecting),
            bar("standard (\(Int(standard)) pt): a long name cut before the switch", name: longChannel, width: standard),
            bar("least (\(Int(least)) pt): a short name", width: least),
            bar("least (\(Int(least)) pt): a long name", name: longChannel, width: least),
            bar("least (\(Int(least)) pt): a long name, reconnecting", name: longChannel, connection: .reconnecting, width: least),
            bar("never laid this narrow (460 pt), to show what breaks: the name is gone and the members run into the switch", name: longChannel, width: 460),
            bar("never laid this narrow (400 pt): New Thread lies over the switch", name: longChannel, width: 400),
            bar("right to left, standard", name: longChannel, width: standard, rightToLeft: true),
            bar("right to left, least", name: longChannel, width: least, rightToLeft: true),
        ]
    }
}
