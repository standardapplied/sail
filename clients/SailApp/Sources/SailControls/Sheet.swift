import AppKit
import SailLook

/// The library's sheet, attached to a window under its title bar: 440 pt on the pop surface, a
/// Newsreader 18 title and a 13 pt secondary body (none where it is empty), padded 22 / 24 / 18 with
/// 14 between, a field under them where it takes one, which holds the keys, under that a list where it
/// holds one (``Listed``), from edge to edge at the height it names, and a footer under a
/// hairline holding the buttons trailing, 8 pt apart, mirrored right to left. Esc is Cancel, which a
/// question names by its own other answer ("Stop") where nothing is cancelled. Return is the
/// primary, except on a destructive sheet (a destructive or destructive-quiet confirm): its
/// destructive button comes last and never takes Return, and Cancel is the default, so Return
/// cancels, as the kit draws Cancel focused. Esc and ⌘. cancel either way, while Cancel is on.
/// VoiceOver names the sheet by its title. What it says of what was asked (``say(error:remedy:help:)``) is
/// said under its field, in room kept there so nothing moves; a sheet that holds a list keeps no such
/// room over the list and says it in its footer, on the words' column before the buttons, where the list
/// never moves for it.
@MainActor
public final class Sheet: NSObject {
    public static let width = 440.0

    /// A list a sheet holds under its field, the view of it that takes the keys after the field, and how tall it is kept,
    /// whatever it lists.
    public struct Listed {
        public let view: NSView
        public let keys: NSView
        public let tall: Double

        public init(_ view: NSView, keys: NSView, tall: Double) {
            self.view = view
            self.keys = keys
            self.tall = tall
        }
    }

    /// What a sheet says of what was asked: what is wrong, what to do about it, or why nothing can be asked now.
    public struct Said: Equatable {
        public var error: String?
        public var remedy: String?
        public var help: String?

        public init(error: String? = nil, remedy: String? = nil, help: String? = nil) {
            self.error = error
            self.remedy = remedy
            self.help = help
        }
    }

    /// What it says now.
    public private(set) var said = Said()
    /// Where a sheet with a list says it: two lines at most in its footer, cut at their end and whole on hover.
    package let note: NSTextField?

    public let window: NSPanel
    package let title: NSTextField
    package let body: NSTextField
    public let cancel: SailButton
    public let confirm: SailButton
    public let field: SailTextField?
    private var answer: (@MainActor (Bool) -> Void)?
    /// What the confirm button does while the sheet is held up (``hold(on:confirmed:ended:)``).
    private var confirming: (@MainActor () -> Void)?
    private let titleFont: TitleFont

    /// Its look: a new one, as the app's appearance changes while it asks, paints it again.
    public var look: Look {
        didSet {
            guard look != oldValue else { return }
            paint(title: title.stringValue, body: body.stringValue)
            cancel.look = look
            confirm.look = look
            field?.look = look
            say(error: said.error, remedy: said.remedy, help: said.help)
            (window.contentView as? SheetContent)?.look = look
            (window.contentView as? SheetContent)?.realign()
        }
    }

    private func paint(title words: String, body said: String) {
        title.attributedStringValue = TextSetting.title(.heading, titleFont).said(words, look.text)
        body.attributedStringValue = NSAttributedString(string: said, attributes: [
            .font: NSFont.interface(.label), .foregroundColor: NSColor(look.textSecondary),
        ])
    }

    public init(
        title: String, body: String, field: SailTextField? = nil, list: Listed? = nil, confirm: String, cancel: String = "Cancel", kind: ButtonKind, look: Look,
        titleFont: TitleFont
    ) {
        let destructive = kind == .destructivePrimary || kind == .destructive
        self.title = Words.wrapping(title)
        self.body = Words.wrapping(body)
        self.cancel = SailButton(cancel, kind: .secondary, look: look, target: nil, action: nil)
        self.confirm = SailButton(confirm, kind: kind, look: look, target: nil, action: nil)
        self.field = field
        note = list.map { _ in Words.wrapping() }
        note?.maximumNumberOfLines = 2
        note?.cell?.truncatesLastVisibleLine = true
        let panel = SheetPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 160), styleMask: [.titled], backing: .buffered, defer: true)
        panel.title = title
        window = panel
        self.titleFont = titleFont
        self.look = look
        super.init()
        // A field's own help is what the sheet says from the start, where it says it under the field: so it reads as shown, and a
        // new look, which says again what is said, keeps it.
        if note == nil { said.help = field?.help }
        paint(title: title, body: body)
        self.cancel.target = self
        self.cancel.action = #selector(cancelled(_:))
        self.cancel.isDefault = destructive
        if !destructive { self.cancel.keyEquivalent = "\u{1b}" }
        self.confirm.target = self
        self.confirm.action = #selector(confirmed(_:))
        self.confirm.isDefault = !destructive
        panel.cancels = { [weak self] in
            guard let self, self.cancel.isEnabled else { return }
            end(false)
        }
        window.contentView = SheetContent(title: self.title, body: self.body, field: field, list: list, note: note, cancel: self.cancel, confirm: self.confirm, look: look)
        window.initialFirstResponder = field?.field ?? (destructive ? self.cancel : self.confirm)
        let keys: [NSView] = [field?.field, list?.keys, self.cancel, self.confirm].compactMap(\.self)
        for (at, view) in keys.enumerated() { view.nextKeyView = keys[(at + 1) % keys.count] }
    }

    /// Its content laid out at its size, for a gallery that shows it outside a sheet.
    package func laidOut() -> NSView {
        let content = window.contentView as? SheetContent
        content?.fit()
        content?.layoutSubtreeIfNeeded()
        return window.contentView ?? NSView()
    }

    /// Shows the sheet on `parent`; `answer` hears true for the confirm button, false for Cancel.
    public func ask(on parent: NSWindow, _ answer: @escaping @MainActor (Bool) -> Void) {
        self.answer = answer
        (window.contentView as? SheetContent)?.fit()
        parent.beginSheet(window)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// Shows the sheet on `parent` and keeps it up as its confirm button is pressed, which `confirmed` hears each time: what it
    /// takes is done, or refused in its field, while it shows. Cancel, Esc and ``withdraw()`` end it, which `ended` hears.
    public func hold(on parent: NSWindow, confirmed: @escaping @MainActor () -> Void, ended: @escaping @MainActor () -> Void) {
        confirming = confirmed
        ask(on: parent) { _ in ended() }
    }

    /// The width of a sheet's field, its control room round its box.
    public static let fieldWidth = width - 2 * SheetMeasure.padding + 2 * Look.controlRoom

    /// The height kept for `field` and what it says under it: its box, and two lines of the small style under that.
    public static func room(of field: SailTextField) -> Double {
        Double(field.box.maxY) - Look.controlRoom + FieldSize.gap + 2 * TextStyle<TextFace.Sans>.small.lineHeight
    }

    /// Says `error`, `remedy` under it, or `help`: under its field, the error cut at a word to the room the sheet keeps for it and
    /// whole on hover; in a sheet with a list, in its footer, where a new error is announced as a field's is.
    public func say(error: String?, remedy: String?, help: String?) {
        let before = said.error
        said = Said(error: error, remedy: remedy, help: help)
        guard let note else { return sayUnderTheField() }
        let lines = [error.map { ($0, Tint(look.error)) }, (error == nil ? help : remedy).map { ($0, look.textSecondary) }].compactMap(\.self)
        let words = NSMutableAttributedString()
        for (line, ink) in lines {
            if words.length > 0 { words.append(NSAttributedString(string: "\n")) }
            words.append(Draw.text(line.trimmingCharacters(in: .whitespaces), .interface(.small), ink))
        }
        note.attributedStringValue = words
        note.tipWhenCut(lines.isEmpty ? nil : lines.map { $0.0.trimmingCharacters(in: .whitespaces) }.joined(separator: " "))
        (window.contentView as? SheetContent)?.realign()
        if let error, error != before {
            NSAccessibility.post(element: note, notification: .announcementRequested, userInfo: [.announcement: error, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    private func sayUnderTheField() {
        guard let field else { return }
        field.help = said.help
        field.remedy = said.remedy
        field.error = said.error
        field.tip = nil
        guard let whole = said.error, field.height(forWidth: Self.fieldWidth) > Self.room(of: field) else { return }
        var words = whole.split(separator: " ")
        while words.count > 1, field.height(forWidth: Self.fieldWidth) > Self.room(of: field) {
            words.removeLast()
            field.error = words.joined(separator: " ") + "\u{2026}"
        }
        field.tip = whole
    }

    /// The content laid out again for what its field says under it now.
    public func refit() {
        (window.contentView as? SheetContent)?.fit()
    }

    /// Ends the sheet unanswered, as Cancel does, when what it asks has gone or is done; nothing once it ended.
    public func withdraw() {
        end(false)
    }

    @objc private func cancelled(_: Any?) {
        end(false)
    }

    @objc private func confirmed(_: Any?) {
        guard let confirming else { return end(true) }
        confirming()
    }

    private func end(_ confirmed: Bool) {
        let answer = self.answer
        self.answer = nil
        window.sheetParent?.endSheet(window)
        answer?(confirmed)
    }
}

/// The sheet's window: Esc and ⌘. cancel it whichever button holds Return.
@MainActor
final class SheetPanel: NSPanel {
    var cancels: () -> Void = {}

    override func cancelOperation(_: Any?) {
        cancels()
    }
}

/// A sheet's own measures (clients/DESIGN.md): its padding, the room between its parts, its
/// footer's padding and the room between its buttons. A sheet a screen still builds takes them too.
package enum SheetMeasure {
    package static let padding = Look.Space.xxl, gap = Look.Space.l, footer = Look.Space.l, buttonGap = Look.Space.s
}

/// The sheet's content: the words, then the footer under its hairline. It holds the views it lays
/// out, not the sheet: shown in a gallery, it outlives the sheet that made it.
@MainActor
final class SheetContent: NSView {

    var look: Look {
        didSet { needsDisplay = true }
    }

    private let title: NSTextField, body: NSTextField, field: SailTextField?, list: Sheet.Listed?, note: NSTextField?, cancel: SailButton, confirm: SailButton

    init(title: NSTextField, body: NSTextField, field: SailTextField?, list: Sheet.Listed?, note: NSTextField?, cancel: SailButton, confirm: SailButton, look: Look) {
        self.title = title
        self.body = body
        self.field = field
        self.list = list
        self.note = note
        self.cancel = cancel
        self.confirm = confirm
        self.look = look
        super.init(frame: NSRect(x: 0, y: 0, width: Sheet.width, height: 160))
        body.isHidden = body.stringValue.isEmpty
        for view in [title, body, field, list?.view, note, cancel, confirm].compactMap(\.self) as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// Its words set to the trailing edge's side as it is turned to read right to left.
    override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { realign() }
    }

    /// Its words set again to the side their direction reads from, after they were painted anew.
    func realign() {
        for words in [title, body, note].compactMap(\.self) { words.attributedStringValue = Self.aligned(words.attributedStringValue, right: userInterfaceLayoutDirection == .rightToLeft) }
    }

    /// `words` set to the right edge, or the left.
    private static func aligned(_ words: NSAttributedString, right: Bool) -> NSAttributedString {
        let set = NSMutableAttributedString(attributedString: words), whole = NSRange(location: 0, length: set.length)
        let style = (set.length > 0 ? set.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle : nil)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        style.alignment = right ? .right : .left
        set.addAttribute(.paragraphStyle, value: style, range: whole)
        return set
    }

    /// The words' column wide, the window as tall as its content. The field keeps room for a line under it and the remedy under
    /// that (``Sheet/room(of:)``), so nothing moves as it says what is wrong and stops; over a list it keeps none, as what is wrong
    /// is said in the footer.
    func fit() {
        if let field { fieldRoom = list == nil ? Sheet.room(of: field) : Double(field.box.maxY) - Look.controlRoom }
        window?.setContentSize(NSSize(width: Sheet.width, height: tops.footer + 2 * SheetMeasure.footer + Double(confirm.intrinsicContentSize.height)))
        needsLayout = true
    }

    private static let column = Sheet.width - 2 * SheetMeasure.padding, fieldWidth = Sheet.fieldWidth
    /// The height kept for the field and what it says under it.
    private var fieldRoom: Double?

    /// The tops of the body, the field and the list, each with the gap before it where it shows, and the footer's: under the
    /// sheet's padding, or straight under a list, which runs to its edges.
    private var tops: (body: Double, field: Double, list: Double, footer: Double) {
        let bodyTop = SheetMeasure.padding + Self.height(title, Self.column) + SheetMeasure.gap
        let fieldTop = bodyTop + (body.isHidden ? 0 : Self.height(body, Self.column) + SheetMeasure.gap)
        let fieldHeight = field == nil ? -SheetMeasure.gap : fieldRoom ?? 0
        let listTop = fieldTop + fieldHeight + SheetMeasure.gap
        return (bodyTop, fieldTop, listTop, list.map { listTop + $0.tall } ?? fieldTop + fieldHeight + SheetMeasure.padding)
    }

    /// A label's height as it draws its words at `width` (its cell, not the string's bounding rect,
    /// which wraps differently and lost a last line in the empty state).
    private static func height(_ label: NSTextField, _ width: Double) -> Double {
        let inset = NSTextField.labelPadding, cell = label.cell
        return Double(ceil(cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width + 2 * inset, height: .greatestFiniteMagnitude)).height ?? 0))
    }

    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let column = Self.column, inset = NSTextField.labelPadding, tops = tops
        title.frame = NSRect(x: SheetMeasure.padding - inset, y: SheetMeasure.padding, width: column + 2 * inset, height: Self.height(title, column))
        body.frame = NSRect(x: SheetMeasure.padding - inset, y: tops.body, width: column + 2 * inset, height: body.isHidden ? 0 : Self.height(body, column))
        if let field {
            let room = Look.controlRoom
            field.frame = NSRect(x: SheetMeasure.padding - room, y: tops.field - room, width: Self.fieldWidth, height: field.height(forWidth: Self.fieldWidth) + 2 * room)
        }
        list?.view.frame = NSRect(x: 0, y: tops.list, width: Double(bounds.width), height: list?.tall ?? 0)
        var trailing = Double(bounds.width) - SheetMeasure.footer
        for button in [confirm, cancel] {
            let size = button.intrinsicContentSize
            let box = NSRect(x: trailing - Double(size.width), y: tops.footer + SheetMeasure.footer, width: Double(size.width), height: Double(size.height))
            button.frame = button.frame(forAlignmentRect: mirrored(box))
            trailing = Double(box.minX) - SheetMeasure.buttonGap
        }
        if let note {
            let tall = 2 * TextStyle<TextFace.Sans>.small.lineHeight, row = Double(confirm.intrinsicContentSize.height)
            let wide = max(trailing - SheetMeasure.gap + SheetMeasure.buttonGap - SheetMeasure.padding, 0)
            note.frame = mirrored(NSRect(x: SheetMeasure.padding - inset, y: tops.footer + SheetMeasure.footer + ((row - tall) / 2).rounded(.down), width: wide + 2 * inset, height: tall))
        }
    }

    /// `rect`, laid out left to right, turned about the sheet's middle right to left.
    private func mirrored(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.surfacePop)).setFill()
        bounds.fill()
        let footerTop = Double(confirm.alignmentRect(forFrame: confirm.frame).minY) - SheetMeasure.footer
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: footerTop, width: Double(bounds.width), height: Look.hairline).fill()
    }
}
