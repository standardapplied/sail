import AppKit
import SailAPI
import SailControls
import SailLook
import SailShell
import SailWorkbench

/// The whole window as the app draws it (``ShellFrame``): the band on the chrome with the window
/// buttons, the labelled rail, the one sheet with its rounded corner and hairline edge, and a
/// section in it made of the section's own parts: Channels with a thread open, the Inbox,
/// Workspaces with a project chosen, and Sessions with its tabs in their row over the sheet, the
/// selected one opening into it.
@MainActor
extension GalleryEntry {
    static let window = GalleryEntry(name: "window", title: "The window", columns: 2, specimens: windows)

    static let windowTall = 740.0

    static func windows(look: Look, mono: LabelFont) -> [Specimen] {
        guard let titles = try? TitleFont(directory: Gallery.fonts) else { return [] }
        let all = Rail.Item.shown(channels: true)
        return [
            windowed("Channels: a thread open", channelsSection(look: look, mono: mono), rail: all, chosen: .channels, place: uploadPlace, look: look, mono: mono),
            windowed("the Inbox", inboxSection(look: look, mono: mono, titles: titles), rail: all, chosen: .inbox, place: [InboxWords.inbox], look: look, mono: mono),
            windowed("Workspaces: a project chosen", workspacesSection(look: look, mono: mono, titles: titles), rail: all, chosen: .workspaces, place: ["Workspaces", "tide"], look: look, mono: mono),
            sessions(look: look, mono: mono),
            windowed(
                "right to left: Channels", channelsSection(look: look, mono: mono), rail: all, chosen: .channels, place: uploadPlace, look: look, mono: mono, rightToLeft: true
            ),
        ]
    }

    /// A window `windowWide` wide showing `section`, `chosen` chosen on a rail of `items`, the
    /// band saying `place`, Back on and Forward off.
    static func windowed(
        _ label: String, _ section: Section, rail items: [Rail.Item], chosen: Rail.Item, place: [String], look: Look, mono: LabelFont, rightToLeft: Bool = false
    ) -> Specimen {
        let rail = Rail(look: look, items: items)
        rail.inboxOpen = 2
        rail.show(chosen)
        return framed(label, ShellFrame(look: look, mono: mono, rail: rail, section: section.view, strip: section.strip), panel: section.panel, place: place, put: section.put, rightToLeft: rightToLeft)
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

    /// Sessions: two tabs in their row over the sheet, Home selected, opening into it; the sheet
    /// the canvas its panes stand on, no pane drawn.
    static func sessions(look: Look, mono: LabelFont) -> Specimen {
        let strip = TabStrip(look: look)
        strip.leading = ShellApp.tabsIn
        strip.show([TabStrip.Item(id: TabID(1), title: "Home", zoomed: false), TabStrip.Item(id: TabID(2), title: "Upload tests", zoomed: false)], selected: TabID(1))
        let section = Section(view: Laid(look: look, ground: Tint(look.canvas), parts: []) { _ in [] }, strip: strip)
        return windowed("Sessions: its tabs in their own row, the selected one joined to the sheet", section, rail: Rail.Item.shown(channels: true), chosen: .sessions, place: ["Sessions", "Home"], look: look, mono: mono)
    }
}

/// A section as the sheet holds it: its view, how wide its panel stands at its leading edge once
/// laid out, what puts it in its state once it stands, and the tab strip over it in Sessions.
@MainActor
struct Section {
    let view: NSView
    var panel: @MainActor () -> Double = { 0 }
    var put: @MainActor () -> Void = {}
    var strip: TabStrip?
}

/// A section's parts on its ground (the surface, or the canvas Sessions' panes stand on), each where `lay` puts it, measured from the leading edge and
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
