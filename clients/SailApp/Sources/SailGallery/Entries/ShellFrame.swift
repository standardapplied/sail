import AppKit
import SailControls
import SailLook
import SailShell

/// The window's three buttons as AppKit lays them in the app's window, its compact unified title
/// bar 38 pt tall: measured once in a window of the app's style that is never shown, then drawn as
/// AppKit's own buttons at those frames. The gallery's windows are never in front, so they draw
/// grey, as an inactive window's do.
@MainActor
enum WindowButtons {
    static let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    static let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]

    /// Each button's frame from the window's top leading corner, left to right.
    static let frames: [NSRect] = {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: GalleryEntry.windowWide, height: GalleryEntry.windowTall), styleMask: style, backing: .buffered, defer: true)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbar = NSToolbar(identifier: "gallery.band")
        window.toolbarStyle = .unifiedCompact
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        let height = Double(window.frame.height)
        return kinds.compactMap { kind in
            window.standardWindowButton(kind).map { button in
                let frame = button.convert(button.bounds, to: nil)
                return NSRect(x: Double(frame.minX), y: height - Double(frame.maxY), width: Double(frame.width), height: Double(frame.height))
            }
        }
    }()

    /// The three, made afresh.
    static func made() -> [NSButton] {
        kinds.compactMap { NSWindow.standardWindowButton($0, for: style) }
    }

    /// Where the three stand together, from the window's leading edge.
    static var union: NSRect? {
        frames.dropFirst().reduce(frames.first) { $0?.union($1) }
    }
}

/// A window of the app as ``ShellApp`` lays it, drawn offscreen from its own parts: the chrome; in the title row the window
/// buttons and the band (``WindowBand``) after them, fitted as ``ShellApp/bandFit(buttons:start:width:rightToLeft:)`` fits it, a
/// hairline at its foot; under the band the Company Rail (``Rail``) and beside it a place's content, edge to edge. With no rail it
/// is the title row alone, what stands under it the gallery's surface. The place line is centred over the content past the side
/// panel, ``panel`` wide from the content's leading edge.
@MainActor
final class ShellFrame: NSView {
    let look: Look
    let band: WindowBand
    let buttons = WindowButtons.made()
    let rail: Rail?
    let section: NSView?
    /// How wide the side panel is at the content's leading edge.
    var panel = 0.0 {
        didSet { band.needsLayout = true }
    }

    init(look: Look, mono: LabelFont, rail: Rail? = nil, section: NSView? = nil) {
        self.look = look
        self.rail = rail
        self.section = section
        band = WindowBand(look: look, mono: mono)
        super.init(frame: .zero)
        buttons.forEach(addSubview)
        addSubview(band)
        if let rail {
            addSubview(rail)
            section.map(addSubview)
        }
        band.over = { [weak self] in self?.contentSpan() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    /// The content's frame from the leading edge: under the band, past the rail.
    private var contentBox: NSRect {
        NSRect(x: Rail.width, y: ShellApp.titleRow, width: max(0, Double(bounds.width) - Rail.width), height: max(0, Double(bounds.height) - ShellApp.titleRow))
    }

    /// The content past the panel, in window x, as ``ShellApp/contentSpan()`` says it.
    func contentSpan() -> ClosedRange<Double>? {
        guard window != nil else { return nil }
        let past = contentBox
        let content = convert(reading(NSRect(x: Double(past.minX) + panel, y: 0, width: max(0, Double(past.width) - panel), height: 1)), to: nil)
        return Double(content.minX) ... Double(content.maxX)
    }

    override func layout() {
        super.layout()
        let width = Double(bounds.width), height = Double(bounds.height)
        for (button, frame) in zip(buttons, WindowButtons.frames) {
            button.frame = reading(frame)
        }
        let fit = ShellApp.bandFit(buttons: WindowButtons.union.map(reading), start: 0, width: width, rightToLeft: rightToLeft)
        band.leading = fit.leading
        band.frame = NSRect(x: 0, y: 0, width: fit.end, height: ShellApp.titleRow)
        rail?.frame = reading(NSRect(x: 0, y: ShellApp.titleRow, width: Rail.width, height: max(0, height - ShellApp.titleRow)))
        section?.frame = reading(contentBox)
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.chrome)).setFill()
        NSRect(x: 0, y: 0, width: Double(bounds.width), height: rail == nil ? ShellApp.titleRow : Double(bounds.height)).fill()
        guard rail != nil else { return }
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: ShellApp.bandHeight, width: Double(bounds.width), height: Look.hairline).fill()
    }
}
