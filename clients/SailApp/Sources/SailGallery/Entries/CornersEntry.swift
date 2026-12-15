import AppKit
import SailControls
import SailLook

/// The one corner family (clients/DESIGN.md, Corners): its three corners, then one thing of each
/// use drawn by its own component: pressed or chosen at a control's 6, a box at a panel's 10, a
/// mark inside a line of text at a mark's 4.
@MainActor
extension GalleryEntry {
    static let family = GalleryEntry(name: "corners", title: "Corners: 6 pressed or chosen, 10 a box, 4 in text", columns: 3, specimens: cornerSpecimens)

    static func cornerSpecimens(look: Look, mono: LabelFont) -> [Specimen] {
        let ink = ChatInk(look: look, mono: mono)
        let more = SailButton(icon: .more, label: "More", size: .row, look: look, target: nil, action: nil)
        let segments = Segments(["Day", "Week", "Month"], chosen: "Week", height: ButtonSize.small.height, look: look) { $0 }
        let said = SaidCard(ink: ink)
        said.say("Move the staging bucket to eu-west-1, beside production.", alignment: .left)
        let check = ChoiceRow(label: "Integration tests", about: nil, multiple: true, ink: ink)
        check.show(chosen: true, words: "")
        return [
            swatch("control, 6", Look.Corner.control, height: ButtonSize.small.height, look: look),
            swatch("panel, 10", Look.Corner.panel, height: Look.Size.rowTwoLine, look: look),
            swatch("mark, 4", Look.Corner.mark, height: Keycap.height, look: look),
            alone("pressed: a button", SailButton("Deploy", kind: .secondary, size: .small, look: look, target: nil, action: nil)),
            alone("pressed: a row's ⋯ under the pointer", more) { _ in Hover.put(over: more, true) },
            alone("chosen: segments and their thumb", segments, size: NSSize(width: 220, height: ButtonSize.small.height)),
            fitted("a box: a person's message", said, width: 420),
            fitted("a box in a message: a code block", CodeBlock(language: "swift", text: "let bucket = \"eu-west-1\"", ink: ink), width: 420),
            banner("a box: a banner, its command inline code (4)", look: look, mono: mono),
            alone("in text: a keycap", Keycap("⌘K", look: look, mono: mono)),
            fitted("in text: a check box", check, width: 260),
        ]
    }

    /// A box of `height` in `corner`, on the pop surface in the strong hairline.
    static func swatch(_ label: String, _ corner: Double, height: Double, look: Look) -> Specimen {
        let size = NSSize(width: 120, height: height)
        return Specimen(label: label, view: CornerTile(corner: corner, look: look), size: size)
    }

    /// `view` at its own size, or `size`; put in its state once it stands.
    static func alone(_ label: String, _ view: NSView, size: NSSize? = nil, put: @escaping @MainActor (NSWindow) -> Void = { _ in }) -> Specimen {
        let size = size ?? view.fittingSize
        return Specimen(label: label, view: view, size: size, put: put)
    }

    /// `view` fitted to `width`.
    static func fitted(_ label: String, _ view: Fitted, width: Double) -> Specimen {
        let size = NSSize(width: width, height: view.fit(width))
        return Specimen(label: label, view: view, size: size)
    }

    static func banner(_ label: String, look: Look, mono: LabelFont) -> Specimen {
        let banner = Banner(.error, title: "The deploy stopped.", line: "Run sail deploy --retry to start it again.", command: "sail deploy --retry", mono: mono, look: look)
        let width = 420.0, size = NSSize(width: width, height: banner.height(width: width))
        return Specimen(label: label, view: banner, size: size)
    }
}

/// A box in one corner of the family, on the pop surface in the strong hairline.
@MainActor
final class CornerTile: NSView {
    let corner: Double, look: Look

    init(corner: Double, look: Look) {
        self.corner = corner
        self.look = look
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_: NSRect) {
        Draw.box(bounds, radius: corner, fill: Tint(look.surfacePop), edge: look.separatorStrong)
    }
}
