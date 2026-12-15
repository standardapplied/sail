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
/// buttons and the band (``WindowBand``) after them, fitted as ``ShellApp/bandFit(buttons:start:width:rightToLeft:)`` fits it,
/// its search line centred on the window; under the band the rail (``Rail``) and beside it the card (``ShellCard``) holding a
/// place's content. With no rail it is the title row alone, what stands under it the gallery's surface.
@MainActor
final class ShellFrame: NSView {
    let look: Look
    let band: WindowBand
    let buttons = WindowButtons.made()
    let rail: Rail?
    let card: ShellCard

    init(look: Look, mono: LabelFont, rail: Rail? = nil, section: NSView? = nil) {
        self.look = look
        self.rail = rail
        band = WindowBand(look: look, mono: mono)
        card = ShellCard(look: look)
        super.init(frame: .zero)
        buttons.forEach(addSubview)
        addSubview(band)
        if let rail {
            addSubview(rail)
            addSubview(card)
            section.map(card.hold)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { card.userInterfaceLayoutDirection = userInterfaceLayoutDirection }
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override func layout() {
        super.layout()
        let width = Double(bounds.width), height = Double(bounds.height), top = ShellApp.bandHeight
        for (button, frame) in zip(buttons, WindowButtons.frames) {
            button.frame = reading(frame)
        }
        let fit = ShellApp.bandFit(buttons: WindowButtons.union.map(reading), start: 0, width: width, rightToLeft: rightToLeft)
        band.leading = fit.leading
        band.frame = NSRect(x: 0, y: 0, width: fit.end, height: ShellApp.titleRow)
        rail?.frame = reading(NSRect(x: 0, y: top, width: Rail.width, height: max(0, height - top)))
        card.frame = reading(NSRect(x: Rail.width, y: top, width: max(0, width - Rail.width), height: max(0, height - top)))
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.chrome)).setFill()
        NSRect(x: 0, y: 0, width: Double(bounds.width), height: rail == nil ? ShellApp.titleRow : Double(bounds.height)).fill()
    }
}
