import AppKit
import SailChat
import SailControls
import SailLook

/// A chat's sign-in (frames A and D2): a sheet on the window, 640 pt or the window less 12 pt each
/// side. Its title names the harness, one line says what to do, and a small terminal runs the
/// harness's own sign-in, holding the keyboard, so ⌘V pastes the code straight into the harness's
/// prompt; Cancel on the left, and one primary on the right: Open Sign-In Page, off until a link
/// was printed, or Try Again once the sign-in ended unsigned. Neither answers Return, which is the
/// terminal's. Every frame is set by ``show(_:)``; it follows a change of look while it is up.
@MainActor
package final class SignInSheet: NSPanel {
    static let width = 640.0, inset = 12.0, terminalHeight = 208.0
    /// The small terminal's type, small enough that a sign-in's whole link stays in sight.
    static let points = 11.0
    static let padding = (top: 20.0, sides: 22.0), gap = 12.0, lineGap = 4.0, footer = 14.0

    var look: Look {
        didSet {
            guard look != oldValue else { return }
            terminal.look = look
            cancel.look = look
            primary.look = look
            ground.look = look
            show(shown)
        }
    }

    var onCancel: @MainActor () -> Void = {}
    var onOpen: @MainActor () -> Void = {}
    var onRetry: @MainActor () -> Void = {}

    package private(set) var terminal: TerminalPane
    package let cancel: SailButton
    package let primary: SailButton
    private let heading = Words.wrapping()
    private let line = Words.wrapping()
    private let well = NSView()
    private let ground: SheetGround
    private let titleFont: TitleFont
    private let sheetWidth: Double
    private var shown: SignInFlow.Sheet

    /// The sheet for `sheet`, `width` wide, its terminal `terminal`, not yet begun.
    init(_ sheet: SignInFlow.Sheet, terminal: TerminalPane, width: Double, look: Look, titleFont: TitleFont) {
        shown = sheet
        self.terminal = terminal
        self.look = look
        self.titleFont = titleFont
        sheetWidth = width
        cancel = SailButton(ChatWords.cancel, kind: .secondary, look: look, target: nil, action: nil)
        primary = SailButton(ChatWords.openSignInPage, kind: .primary, look: look, target: nil, action: nil)
        ground = SheetGround(look: look)
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 360), styleMask: [.titled], backing: .buffered, defer: true)
        contentView = ground
        cancel.target = self
        cancel.action = #selector(cancelled)
        primary.target = self
        primary.action = #selector(pressed)
        for button in [cancel, primary] {
            button.keyEquivalent = ""
        }
        well.wantsLayer = true
        well.layer?.cornerRadius = Look.contentRadius
        well.layer?.borderWidth = Look.hairline
        well.layer?.masksToBounds = true
        for view in [heading, line, well, cancel, primary] as [NSView] {
            ground.addSubview(view)
        }
        well.addSubview(terminal)
        initialFirstResponder = terminal.terminal
        show(sheet)
    }

    /// Which run of the sign-in its terminal runs.
    var run: Int {
        shown.run
    }

    /// The words it shows, its terminal's included: what a test and the drive read.
    package var words: [String] {
        [heading.stringValue, line.stringValue, cancel.title, primary.title, terminal.terminal.visibleText]
    }

    /// Draws `sheet`: the primary as its stage says, every frame set here.
    func show(_ sheet: SignInFlow.Sheet) {
        shown = sheet
        let width = sheetWidth, inner = width - 2 * Self.padding.sides, x = Self.padding.sides
        let layout = SheetLayout(width: width, direction: .leftToRight, look: look, titleFont: titleFont)
        heading.attributedStringValue = layout.titled(ChatWords.signInTitle(sheet.display))
        var y = layout.place(heading, x: x, y: Self.padding.top, width: inner) + Self.lineGap
        line.attributedStringValue = layout.text(ChatWords.signInLine, .footnote, look.textSecondary, wraps: true)
        y = layout.place(line, x: x, y: y, width: inner) + Self.gap
        well.frame = NSRect(x: x, y: y, width: inner, height: Self.terminalHeight)
        well.layer?.borderColor = NSColor(look.separator).cgColor
        well.layer?.backgroundColor = NSColor(look.palette.background).cgColor
        terminal.frame = well.bounds.insetBy(dx: Look.Space.s, dy: Look.Space.s)
        y += Self.terminalHeight + Self.footer
        let failed = if case .failed = sheet.stage { true } else { false }
        primary.title = failed ? ChatWords.tryAgain : ChatWords.openSignInPage
        primary.isEnabled = failed || sheet.link != nil
        let primarySize = primary.intrinsicContentSize, cancelSize = cancel.intrinsicContentSize
        primary.frame = NSRect(x: width - Self.padding.sides - Double(primarySize.width), y: y, width: Double(primarySize.width), height: Double(primarySize.height))
            .insetBy(dx: -Look.haloRoom, dy: -Look.haloRoom)
        cancel.frame = NSRect(x: x, y: y, width: Double(cancelSize.width), height: Double(cancelSize.height)).insetBy(dx: -Look.haloRoom, dy: -Look.haloRoom)
        let height = y + Double(max(primarySize.height, cancelSize.height)) + Self.footer
        setContentSize(NSSize(width: width, height: height))
        ground.frame = NSRect(x: 0, y: 0, width: width, height: height)
        ground.needsDisplay = true
    }

    /// Try Again's new terminal in place of the ended one, which is let go; it takes the keyboard.
    func replace(_ next: TerminalPane) {
        terminal.removeFromSuperview()
        terminal = next
        well.addSubview(next)
        show(shown)
        makeFirstResponder(next.terminal)
    }

    @objc private func cancelled() {
        onCancel()
    }

    @objc private func pressed() {
        if case .failed = shown.stage { onRetry() } else { onOpen() }
    }
}
