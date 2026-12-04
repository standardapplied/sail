import AppKit
import SailChat
import SailControls
import SailLook
import SailTerminalView

/// A chat's sign-in (frames A and D2): a sheet on the window, as wide as its terminal's 80
/// columns need or the window less 12 pt each side. Its title names the harness, one line in the server's words says what to do there, and a
/// small terminal, the design's 12 pt type in its 232 pt well, runs the
/// harness's own sign-in, holding the keyboard, so ⌘V pastes the code straight into the harness's
/// prompt; Cancel on the left, and one primary on the right: Open Sign-In Page, off until a link
/// was printed, or Try Again once the sign-in ended unsigned. Neither answers Return, which is the
/// terminal's. Every frame is set by ``show(_:)``; it follows a change of look while it is up.
@MainActor
package final class SignInSheet: NSPanel {
    static let inset = Look.Space.m, terminalHeight = 232.0, points = 12.0
    /// The columns its terminal shows: the width a command line lays its sign-in out for.
    static let columns = 80, wellInset = Look.Space.s
    static let lineGap = Look.Space.xs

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

    /// The sheet's width about `terminal`: its columns, then the well's inset and the sheet's
    /// padding either side.
    static func width(about terminal: TerminalView) -> Double {
        terminal.width(columns: columns) + 2 * (wellInset + SheetMeasure.padding)
    }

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
        well.layer?.cornerRadius = Look.Corner.panel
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
        let width = sheetWidth, inner = width - 2 * SheetMeasure.padding, x = SheetMeasure.padding
        let layout = SheetLayout(width: width, direction: .leftToRight, look: look, titleFont: titleFont)
        heading.attributedStringValue = layout.titled(ChatWords.signInTitle(sheet.display))
        var y = layout.place(heading, x: x, y: SheetMeasure.padding, width: inner) + Self.lineGap
        line.attributedStringValue = layout.text(sheet.signIn.lineSaid ?? "", .small, look.textSecondary, wraps: true)
        y = layout.place(line, x: x, y: y, width: inner) + SheetMeasure.gap
        well.frame = NSRect(x: x, y: y, width: inner, height: Self.terminalHeight)
        well.layer?.borderColor = NSColor(look.separator).cgColor
        well.layer?.backgroundColor = NSColor(look.palette.background).cgColor
        terminal.frame = well.bounds.insetBy(dx: Self.wellInset, dy: Self.wellInset)
        y += Self.terminalHeight + SheetMeasure.footer
        let failed = if case .failed = sheet.stage { true } else { false }
        primary.title = failed ? ChatWords.tryAgain : ChatWords.openSignInPage
        primary.isEnabled = failed || sheet.link != nil
        let primarySize = primary.intrinsicContentSize, cancelSize = cancel.intrinsicContentSize
        primary.frame = NSRect(x: width - SheetMeasure.padding - Double(primarySize.width), y: y, width: Double(primarySize.width), height: Double(primarySize.height))
            .insetBy(dx: -Look.controlRoom, dy: -Look.controlRoom)
        cancel.frame = NSRect(x: x, y: y, width: Double(cancelSize.width), height: Double(cancelSize.height)).insetBy(dx: -Look.controlRoom, dy: -Look.controlRoom)
        let height = y + Double(max(primarySize.height, cancelSize.height)) + SheetMeasure.footer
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
