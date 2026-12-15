import AppKit
import SailAPI
import SailControls
import SailLook
import SailShell

/// The whole window as the app draws it (``ShellFrame``): the band on the chrome with the window buttons, the Company Rail, and
/// beside it the side panel and the place it chose, edge to edge at single hairlines, each made of the place's own parts: a
/// channel with a thread open, the Inbox, Terminals, and no channel yet.
@MainActor
extension GalleryEntry {
    static let window = GalleryEntry(name: "window", title: "The window", columns: 2, specimens: windows)

    static let windowTall = 740.0

    /// The company the gallery's windows are signed in to.
    static let company = Company.of(named: "sail.standard-applied.com")

    static func windows(look: Look, mono: LabelFont) -> [Specimen] {
        guard let titles = try? TitleFont(directory: Gallery.fonts) else { return [] }
        return [
            windowed("a channel: a thread open", channelsSection(look: look, mono: mono), place: uploadPlace, look: look, mono: mono),
            windowed("the Inbox", inboxSection(look: look, mono: mono, titles: titles), place: [InboxWords.inbox], look: look, mono: mono),
            windowed("Terminals: this Mac's, the chosen one filling the canvas", terminalsSection(look: look, mono: mono), place: ["Terminals", "zsh"], look: look, mono: mono),
            windowed("no channel yet: one empty state across the canvas", noChannelsSection(look: look, mono: mono, titles: titles), place: [], look: look, mono: mono),
            windowed("right to left: a channel", channelsSection(look: look, mono: mono), place: uploadPlace, look: look, mono: mono, rightToLeft: true),
        ]
    }

    /// A window `windowWide` wide showing `section` beside the Company Rail, the band saying `place`, Back on and Forward off.
    static func windowed(_ label: String, _ section: Section, place: [String], look: Look, mono: LabelFont, rightToLeft: Bool = false) -> Specimen {
        let rail = Rail(look: look)
        rail.company = company
        rail.avatar = .initial("A")
        return framed(label, ShellFrame(look: look, mono: mono, rail: rail, section: section.view), panel: section.panel, place: place, put: section.put, rightToLeft: rightToLeft)
    }

    /// `frame` as a specimen, the band saying `place` over the content past `panel`.
    static func framed(_ label: String, _ frame: ShellFrame, panel: @escaping @MainActor () -> Double, place: [String], put: @escaping @MainActor () -> Void, rightToLeft: Bool) -> Specimen {
        frame.band.line.parts = place
        frame.band.forward.isEnabled = false
        let size = NSSize(width: windowWide, height: windowTall)
        frame.frame = NSRect(origin: .zero, size: size)
        return Specimen(label: label, view: frame, size: size, rightToLeft: rightToLeft) { _ in
            frame.panel = panel()
            frame.layoutSubtreeIfNeeded()
            put()
            frame.needsLayout = true
            frame.layoutSubtreeIfNeeded()
        }
    }
}

/// A place's content beside the rail: its view, how wide its side panel stands at its leading edge once laid out, and what puts
/// it in its state once it stands.
@MainActor
struct Section {
    let view: NSView
    var panel: @MainActor () -> Double = { 0 }
    var put: @MainActor () -> Void = {}
}

/// A section's parts on its ground (the surface, or the terminal's canvas), each where `lay` puts it, measured from the leading edge and
/// mirrored right to left; `rules` the hairlines down it at its size, by their leading x.
@MainActor
final class Laid: NSView {
    let look: Look
    let ground: Tint
    let lay: @MainActor (NSSize) -> [(NSView, NSRect)]
    let rules: @MainActor (NSSize) -> [Double]

    init(look: Look, ground: Tint? = nil, parts: [NSView], rules: @escaping @MainActor (NSSize) -> [Double] = { _ in [] }, lay: @escaping @MainActor (NSSize) -> [(NSView, NSRect)]) {
        self.look = look
        self.ground = ground ?? Tint(look.surface)
        self.lay = lay
        self.rules = rules
        super.init(frame: .zero)
        parts.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    private func reading(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override func layout() {
        super.layout()
        for (view, rect) in lay(bounds.size) {
            view.frame = reading(rect)
        }
    }

    override func draw(_: NSRect) {
        NSColor(ground).setFill()
        bounds.fill()
        NSColor(look.separator).setFill()
        for x in rules(bounds.size) {
            reading(NSRect(x: x, y: 0, width: Look.hairline, height: Double(bounds.height))).fill()
        }
    }
}
