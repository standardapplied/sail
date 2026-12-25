import AppKit
import SailLook

/// A text field with an optional eyebrow label above it and one line under it, help or an error
/// with its mark (`FieldPaint`), the error's remedy under that, from the box's edge, in the
/// secondary ink. The field is a plain `NSTextField` (or `NSSecureTextField`) with its own box,
/// bezel and ring off, inside a box this view draws: focus is the ink's 1 pt edge and its soft 2 pt halo outside it,
/// the halo inside the room the frame keeps. The frame keeps `Look.controlRoom` on every side (the alignment rect is the content), as
/// a button's does. Its editor draws no ground of its own (``GroundlessField``). The caret and the
/// selection are the look's.
/// VoiceOver reads the eyebrow as the field's label and the help or the error as its help, and
/// hears a new error.
@MainActor
public final class SailTextField: NSView {
    public let field: NSTextField
    public let size: FieldSize

    public var look: Look {
        didSet { repaint() }
    }

    public var help: String? {
        didSet { relaid() }
    }

    /// A refusal shown under the field in place of the help, announced when it appears.
    public var error: String? {
        didSet {
            if let error, error != oldValue {
                NSAccessibility.post(
                    element: field, notification: .announcementRequested,
                    userInfo: [.announcement: error, .priority: NSAccessibilityPriorityLevel.high.rawValue]
                )
            }
            relaid()
        }
    }

    /// What to do about the error, said under it; nothing without an error.
    public var remedy: String? {
        didSet { relaid() }
    }

    /// The box's widest, when the line under it may run wider than the box.
    public var boxWidth: Double? {
        didSet { needsLayout = true }
    }

    /// Words drawn inside the box at its left before the text, in the tertiary ink, that the text
    /// follows (`~/workspace/` before a folder's name, in a field left to right as paths read);
    /// never part of the value.
    public var prefix: String? {
        didSet {
            needsLayout = true
            needsDisplay = true
        }
    }

    public var isEnabled: Bool {
        get { field.isEnabled }
        set {
            field.isEnabled = newValue
            repaint()
        }
    }

    /// Drawn as disabled while what it started is under way, though it may still take keys: an
    /// edit then stops what it started.
    public var waits = false {
        didSet { repaint() }
    }

    private let label: String?
    private let placeholder: String
    private let mono: LabelFont
    private var hover: Hover?
    /// The pointer is over its box.
    var hovered: Bool {
        hover?.inside == true
    }
    private lazy var keysWatch = HolderWatch { [weak self] in self?.keysChanged() }

    public init(label: String?, placeholder: String, help: String? = nil, size: FieldSize = .regular, secure: Bool = false, look: Look, mono: LabelFont) {
        field = secure ? NSSecureTextField() : GroundlessField()
        self.label = label
        self.placeholder = placeholder
        self.help = help
        self.size = size
        self.look = look
        self.mono = mono
        super.init(frame: .zero)
        clipsToBounds = false
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .interface(size.text)
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(label ?? placeholder)
        field.setAccessibilityHelp(help)
        addSubview(field)
        hover = Hover(over: self, area: { [weak self] in self?.box ?? .zero }) { [weak self] in self?.needsDisplay = true }
        repaint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    var state: FieldState {
        FieldState(enabled: isEnabled && !waits, hovered: hovered, editing: field.currentEditor() != nil && window?.isKeyWindow == true, failed: error != nil)
    }

    var paint: FieldPaint {
        FieldPaint(size, state, look: look)
    }

    override public var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: Look.controlRoom, left: Look.controlRoom, bottom: Look.controlRoom, right: Look.controlRoom)
    }

    /// The eyebrow's line, as tall as its size (line height 1), the gap under it, then the box.
    package var box: NSRect {
        let top = Look.controlRoom + (label == nil ? 0 : TextStyle.eyebrow.size + FieldSize.gap)
        let room = max(Double(bounds.width) - 2 * Look.controlRoom, 0), width = min(boxWidth ?? room, room)
        return NSRect(x: rightToLeft ? Look.controlRoom + room - width : Look.controlRoom, y: top, width: width, height: size.height)
    }

    /// The text cell's own inset before its first glyph, taken off so the text starts at the inset.

    private var eyebrow: NSAttributedString? {
        label.map { Draw.eyebrow($0, mono: mono, ink: paint.label) }
    }

    /// The help, or the error after its mark.
    var lineText: NSAttributedString? {
        (error ?? help).map { words($0, error == nil ? look.textTertiary : Tint(look.error)) }
    }

    /// The error's remedy, under it from the box's edge.
    var remedyText: NSAttributedString? {
        error == nil ? nil : remedy.map { words($0, look.textSecondary) }
    }

    private func words(_ text: String, _ ink: Tint) -> NSAttributedString {
        let small = TextSetting.interface(.small), font = small.font
        var attributes = small.attributes(ink, alignment: rightToLeft ? .right : .left)
        attributes[.baselineOffset] = TextLine.centring(lineHeight: small.lineHeight, ascent: Double(font.ascender), descent: -Double(font.descender))
        return NSAttributedString(string: text, attributes: attributes)
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// Its placeholder and lines aligned again, and its box placed, when it is turned to read the
    /// other way after it was made.
    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            guard userInterfaceLayoutDirection != oldValue else { return }
            repaint()
            needsLayout = true
        }
    }

    /// Where the line under the box is drawn, from the box's edge, wrapped to the width.
    func lineRect(width: Double) -> NSRect? {
        guard let lineText else { return nil }
        return Self.rect(lineText, x: Look.controlRoom, y: Double(box.maxY) + FieldSize.gap, room: width - 2 * Look.controlRoom)
    }

    /// Where the remedy is drawn: under the error's line, from the box's edge, wrapped to the width.
    func remedyRect(width: Double) -> NSRect? {
        guard let remedyText, let line = lineRect(width: width) else { return nil }
        return Self.rect(remedyText, x: Look.controlRoom, y: Double(line.maxY), room: width - 2 * Look.controlRoom)
    }

    private static func rect(_ text: NSAttributedString, x: Double, y: Double, room: Double) -> NSRect {
        let room = max(room, 1)
        let height = Double(ceil(text.boundingRect(with: NSSize(width: room, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height))
        return NSRect(x: x, y: y, width: room, height: height)
    }

    /// Its content's height when its frame is `width` wide: the box, and the lines under it wrapped
    /// to that width. Reads nothing of its frame, so a row can measure it without sizing it.
    public func height(forWidth width: Double) -> Double {
        Double(remedyRect(width: width)?.maxY ?? lineRect(width: width)?.maxY ?? box.maxY) - Look.controlRoom
    }

    override public var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height(forWidth: bounds.width > 0 ? Double(bounds.width) : 10000))
    }

    /// A size it already has dirties nothing: a caller that sets the same frame on every pass of its
    /// own layout would otherwise ask for another pass of this one each time.
    override public func setFrameSize(_ newSize: NSSize) {
        let resized = newSize != frame.size, widened = newSize.width != frame.width
        super.setFrameSize(newSize)
        if resized { needsLayout = true }
        if widened { invalidateIntrinsicContentSize() }
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let box = self.box, height = Double(ceil(field.intrinsicContentSize.height)), padding = NSTextField.labelPadding
        let lead = prefixText.map { ceil(Double($0.size().width)) } ?? 0, width = Double(box.width) - 2 * size.textInset + 2 * padding - lead
        let frame = NSRect(
            x: Double(box.minX) + size.textInset - padding + lead, y: (Double(box.midY) - height / 2).rounded(), width: max(width, 0), height: height
        )
        if field.frame != frame { field.frame = frame }
    }

    private var prefixText: NSAttributedString? {
        prefix.map { NSAttributedString(string: $0, attributes: [.font: field.font ?? NSFont.interface(size.text), .foregroundColor: NSColor(look.textTertiary)]) }
    }

    override public func draw(_: NSRect) {
        let paint = self.paint
        if let eyebrow {
            let x = rightToLeft ? Double(box.maxX - eyebrow.size().width) : Double(box.minX), points = TextStyle.eyebrow.size
            Draw.line(eyebrow, x: x, baseline: TextLine.baseline(top: Look.controlRoom, points: points, lineHeight: points))
        }
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.setAlpha(paint.boxOpacity)
            Draw.box(box, radius: Look.Corner.control, fill: paint.fill, edge: paint.edge)
            if let halo = paint.halo { Draw.fieldHalo(halo, around: box, radius: Look.Corner.control) }
            if let prefixText {
                let height = Double(prefixText.size().height)
                prefixText.draw(at: NSPoint(x: Double(box.minX) + size.textInset, y: Double(field.frame.midY) - height / 2))
            }
            context.restoreGState()
        }
        guard let lineText, let line = lineRect(width: Double(bounds.width)) else { return }
        lineText.draw(with: line, options: [.usesLineFragmentOrigin])
        if let remedyText, let under = remedyRect(width: Double(bounds.width)) { remedyText.draw(with: under, options: [.usesLineFragmentOrigin]) }
    }

    private func relaid() {
        field.setAccessibilityHelp(error.map { [$0, remedy].compactMap { $0 }.joined(separator: " ") } ?? help)
        invalidateIntrinsicContentSize()
        repaint()
    }

    private func repaint() {
        field.textColor = NSColor(look.text)
        field.alphaValue = paint.boxOpacity
        field.alignment = .natural
        let style = NSMutableParagraphStyle()
        style.alignment = rightToLeft ? .right : .left
        style.baseWritingDirection = rightToLeft ? .rightToLeft : .leftToRight
        field.placeholder(placeholder, font: .interface(size.text), style: style) { [weak self] in self?.look.textTertiary ?? Look.light.textTertiary }
        if let editor = field.currentEditor() as? NSTextView {
            editor.paintSelection(look)
            editor.insertionPointColor = NSColor(look.text)
        }
        needsDisplay = true
    }

    /// Hidden, it gives up the keys, which no one sees it take.
    override public func viewDidHide() {
        super.viewDidHide()
        if KeyHolder.isFirst(field) { window?.makeFirstResponder(nil) }
    }

    override public func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        keysWatch.watch(newWindow)
    }

    /// How many times what holds its window's keys changed while it was there.
    private(set) var keyChanges = 0

    private func keysChanged() {
        keyChanges += 1
        repaint()
    }

}

/// A field whose editor draws no ground of its own. A list turns on the ground of an editor in one
/// of its rows, the system's text background (a lighter rectangle over the box's fill in the dark
/// look, and over the box's bottom edge: the name box "cut off at the bottom", owner, 1 Dec), as
/// the editor takes the keys and after every other watch of the window's keys is told: so it is
/// taken off here, once the keys are the editor's. A secure field is never in a list.
private final class GroundlessField: NSTextField {
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        (currentEditor() as? NSTextView)?.drawsBackground = false
        return became
    }
}

extension SailTextField: Marked {
    /// Its focus edge while it holds the keys; its error edge and sentence when refused.
    package var drawnMarks: [Mark] {
        look.marks(line: paint.edge) + look.marks(focus: paint.halo == look.focusSoft) + (error == nil ? [] : [.errorInk])
    }
}

public extension NSTextField {
    /// `words` its placeholder, in `font` and laid by `style`, drawn in the ink `ink` gives when it is drawn: a change of look only
    /// draws it again. Setting a placeholder ends the edit under way and begins it again (AppKit's `_restartEditingWithTextView:`,
    /// the delegate told the edit ended), so a placeholder set for each look would take an edit from the field holding the keys; it
    /// is set only when its words, font or lines change.
    func placeholder(_ words: String, font: NSFont, style: NSParagraphStyle? = nil, ink: @escaping @MainActor () -> Tint) {
        if let shown = placeholderAttributedString, shown.string == words, shown.length > 0,
           shown.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == font, shown.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle == style {
            needsDisplay = true
            return
        }
        let drawn = NSColor(name: nil) { _ in MainActor.assumeIsolated { NSColor(ink()) } }
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: drawn]
        if let style { attributes[.paragraphStyle] = style }
        placeholderAttributedString = NSAttributedString(string: words, attributes: attributes)
    }
}
