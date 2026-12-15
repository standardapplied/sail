import AppKit
import SailAPI
import SailControls
import SailLook
import SailShell

/// The whole window as the app draws it (``ShellFrame``): the band and the rail on the chrome with the window buttons, and beside
/// the rail the card holding the destination chosen, each made of the place's own parts: Home with a thread open, the Inbox with no
/// side panel, Terminals, and no channel yet.
@MainActor
extension GalleryEntry {
    static let window = GalleryEntry(name: "window", title: "The window", columns: 2, specimens: windows)

    static let windowTall = 740.0

    /// The company the gallery's windows are signed in to.
    static let company = Company.named("Standard Applied")

    static func windows(look: Look, mono: LabelFont) -> [Specimen] {
        guard let titles = try? TitleFont(directory: Gallery.fonts) else { return [] }
        return [
            windowed("Home: a thread open", channelsSection(look: look, mono: mono), chosen: .home, look: look, mono: mono),
            windowed("the Inbox, taking the card", inboxSection(look: look, mono: mono, titles: titles), chosen: .inbox, look: look, mono: mono),
            windowed("Terminals: this Mac's, the chosen one filling the canvas", terminalsSection(look: look, mono: mono), chosen: .terminals, look: look, mono: mono),
            windowed("no channel yet: one empty state across the canvas", noChannelsSection(look: look, mono: mono, titles: titles), chosen: .home, look: look, mono: mono),
            windowed("right to left: Home", channelsSection(look: look, mono: mono), chosen: .home, look: look, mono: mono, rightToLeft: true),
        ]
    }

    /// A window `windowWide` wide showing `section` in the card beside the rail, `chosen` chosen on it, Back on and Forward off.
    static func windowed(_ label: String, _ section: Section, chosen: Destination, look: Look, mono: LabelFont, rightToLeft: Bool = false) -> Specimen {
        let rail = Rail(look: look)
        rail.show(Rail.Facts(company: company, destinations: Destination.allCases, chosen: chosen, counts: [.inbox: 2]))
        rail.avatar = .initial("A")
        let frame = ShellFrame(look: look, mono: mono, rail: rail, section: section.view)
        frame.band.line.company = company.name
        frame.band.forward.isEnabled = false
        let size = NSSize(width: windowWide, height: windowTall)
        frame.frame = NSRect(origin: .zero, size: size)
        return Specimen(label: label, view: frame, size: size, rightToLeft: rightToLeft) { _ in
            frame.layoutSubtreeIfNeeded()
            section.put()
            frame.needsLayout = true
            frame.layoutSubtreeIfNeeded()
        }
    }
}

/// A place's content in the card: its view, and what puts it in its state once it stands.
@MainActor
struct Section {
    let view: NSView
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
