import AppKit
import SailAPI
import SailLook

/// The quiet header row of one of a thread's drawers, as tall as the thread's header line so their hairlines meet: the drawer's
/// name (Files, Terminal); on Terminal after it, while it shows one, the session it shows as a quiet menu button (``session``), cut at
/// its end to the room there, its name said on hover, read by VoiceOver as a terminal session button, whose press passes on (``onSessions``); after those, in
/// quiet words, the template version its thread's computer was made from while a newer one is
/// current (``standing``), what that means said on hover, giving way whole where it does not fit; at its end quiet small icon buttons,
/// on Terminal Expand (Collapse while it fills the canvas, ``expanded``), and Close. Where the drawer stands in the conversation's
/// place (``inPlace``) Back to the conversation leads before the name in Close's stead, its chevron pointing against the line. Close
/// and Back each close the drawer (``onClose``), Expand passes on its press (``onExpand``). Its controls stand a group's gap in from
/// its edges, centred in the bar; a hairline runs along its foot. Placed by arithmetic, mirrored right to left.
@MainActor
public final class DrawerHeader: NSView {
    public var look: Look {
        didSet { repaint() }
    }

    public let part: ThreadPart

    /// The drawer stands in the conversation's place, not beside it: Back leads, and Close goes.
    public var inPlace: Bool {
        didSet {
            guard inPlace != oldValue else { return }
            back.isHidden = !inPlace
            close.isHidden = inPlace
            needsLayout = true
        }
    }

    /// The Terminal drawer fills the canvas: its button says Collapse, its corners drawn in, held.
    public var expanded = false {
        didSet {
            guard expanded != oldValue, let expand else { return }
            expand.title = expanded ? ThreadWords.collapseTerminal : ThreadWords.expandTerminal
            expand.icon = expanded ? .collapse : .expand
            expand.tip = expand.title
            expand.held = expanded
            expand.setAccessibilityValue(expanded ? 1 : 0)
        }
    }

    /// Where the thread's computer stands beside its channel's template (rule 16): said only while it was made from an older
    /// version than new threads start from; nil, or on that version, nothing.
    public var standing: TemplateStanding? {
        didSet { if standing != oldValue { showStanding() } }
    }

    /// What Terminal's session button says (the session shown, as a person reads it, or that the person may choose one) and the
    /// session's name, nil with none shown; nil, no button.
    public var session: (said: String, name: String?)? {
        didSet { if session?.said != oldValue?.said || session?.name != oldValue?.name { showSession() } }
    }

    public var onClose: @MainActor () -> Void = {}
    public var onExpand: @MainActor () -> Void = {}
    /// Terminal's session button pressed.
    public var onSessions: @MainActor (SailButton) -> Void = { _ in }

    package let name = NSTextField(labelWithString: "")
    package let close: SailButton
    package let back: SailButton
    /// Terminal's Expand; none on Files.
    package let expand: SailButton?
    /// Terminal's session button; none on Files.
    package let sessions: SailButton?
    /// The words of ``standing``, after the name.
    package let standingWords = NSTextField(labelWithString: "")

    public init(_ part: ThreadPart, inPlace: Bool = false, look: Look) {
        self.part = part
        self.inPlace = inPlace
        self.look = look
        close = SailButton(icon: .close, label: ThreadWords.close, kind: .quiet, size: ThreadHeaderMeasure.control, look: look, target: nil, action: nil)
        back = SailButton(icon: .back, label: ThreadWords.backToConversation, kind: .quiet, size: ThreadHeaderMeasure.control, look: look, target: nil, action: nil)
        expand = part == .terminal ? SailButton(icon: .expand, label: ThreadWords.expandTerminal, kind: .quiet, size: ThreadHeaderMeasure.control, look: look, target: nil, action: nil) : nil
        sessions = part == .terminal ? SailButton("", kind: .quiet, size: ThreadHeaderMeasure.control, popUp: true, look: look, target: nil, action: nil) : nil
        super.init(frame: .zero)
        for button in [close, back] {
            button.target = self
            button.action = #selector(closed(_:))
        }
        expand?.target = self
        expand?.action = #selector(expanded(_:))
        expand?.setAccessibilitySubrole(.toggle)
        expand?.setAccessibilityValue(0)
        if let mono = TooltipChip.mono { expand?.says(menuKey: Keys.said(.expandTerminal, in: [.thread]), mono: mono) }
        sessions?.target = self
        sessions?.action = #selector(sessionsPressed(_:))
        sessions?.setAccessibilityRole(.menuButton)
        sessions?.isHidden = true
        back.isHidden = !inPlace
        close.isHidden = inPlace
        name.maximumNumberOfLines = 1
        name.lineBreakMode = .byTruncatingTail
        standingWords.maximumNumberOfLines = 1
        standingWords.isHidden = true
        for view: NSView in [back, name, sessions, standingWords, expand, close].compactMap(\.self) {
            addSubview(view)
        }
        setAccessibilityElement(false)
        repaint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            for view in subviews {
                view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            }
            needsLayout = true
        }
    }

    private func repaint() {
        name.attributedStringValue = Draw.text(part.said, .interface(ThreadHeaderMeasure.name), look.text)
        for button in [close, back, expand, sessions].compactMap(\.self) {
            button.look = look
        }
        showStanding()
        needsDisplay = true
    }

    /// ``standing`` said again in the look: its words, and what they mean on hover; none on the current version. Laid out again
    /// only where its words changed: a new look sets the same words in its ink and moves nothing.
    private func showStanding() {
        let said = standing?.said, before = standingWords.stringValue
        standingWords.attributedStringValue = Draw.text(said?.words ?? "", .interface(ThreadHeaderMeasure.standing), look.textSecondary)
        standingWords.tip = said?.meant
        if said == nil { standingWords.isHidden = true }
        if standingWords.stringValue != before { needsLayout = true }
    }

    /// ``session`` on its button: its words, which VoiceOver reads as the value of a terminal session button, and its name on hover
    /// alone, taken back from the help a tooltip gives VoiceOver; hidden with none.
    private func showSession() {
        guard let sessions else { return }
        if session == nil { sessions.isHidden = true }
        sessions.title = session?.said ?? ""
        sessions.tip = session?.name
        sessions.setAccessibilityHelp(nil)
        sessions.setAccessibilityLabel(ThreadWords.terminalSession)
        sessions.setAccessibilityValue(session?.said)
        needsLayout = true
    }

    @objc private func sessionsPressed(_ sender: SailButton) {
        onSessions(sender)
    }

    @objc private func closed(_: Any?) {
        onClose()
    }

    @objc private func expanded(_: Any?) {
        onExpand()
    }

    /// Where its parts stand from the leading edge, centred in the bar: Back while in place, the name after it, the session button a
    /// group's gap after the name, as wide as its words cut to the room left before the buttons (``sessionRoom``; zero with no
    /// session, or where even its chevron does not fit), the standing's
    /// words a group's gap after those (zero where there are none, or where they do not fit whole before the buttons), and at the end
    /// Expand and Close (Close zero while in place), a cluster's gap apart; each button its box without the room round it.
    package var arrangement: (back: NSRect, name: NSRect, session: NSRect, standing: NSRect, expand: NSRect, close: NSRect, sessionRoom: Double) {
        let width = Double(bounds.width), height = Double(bounds.height), side = ThreadHeaderMeasure.control.height, inset = ThreadHeaderMeasure.sideInset
        func box(_ wide: Double, at x: Double, tall: Double = side) -> NSRect {
            NSRect(x: x, y: ((height - tall) / 2).rounded(.down), width: wide, height: tall)
        }
        let close = inPlace ? NSRect.zero : box(side, at: width - inset - side)
        let expandEnd = inPlace ? width - inset : Double(close.minX) - ThreadHeaderMeasure.controlGap
        let expand = self.expand == nil ? NSRect.zero : box(side, at: expandEnd - side)
        let end = (self.expand == nil ? expandEnd + (inPlace ? 0 : ThreadHeaderMeasure.controlGap) : Double(expand.minX)) - ThreadHeaderMeasure.gap
        let back = inPlace ? box(side, at: inset) : .zero
        let start = inPlace ? inset + side + ThreadHeaderMeasure.controlGap : inset
        let named = name.cell?.cellSize ?? .zero
        let nameBox = box(min(Double(named.width).rounded(.up), max(0, end - start)), at: start, tall: Double(named.height).rounded(.up))
        let afterName = Double(nameBox.maxX) + ThreadHeaderMeasure.gap
        let session = sessions.flatMap { button -> NSRect? in
            let wide = Double(button.intrinsicContentSize.width)
            return self.session != nil && wide <= end - afterName ? box(wide, at: afterName) : nil
        } ?? .zero
        let words = standingWords.stringValue.isEmpty ? nil : standingWords.cell?.cellSize
        let after = session.isEmpty ? afterName : Double(session.maxX) + ThreadHeaderMeasure.gap
        let standing = words.map { size -> NSRect in
            let wide = Double(size.width).rounded(.up)
            return after + wide <= end ? box(wide, at: after, tall: Double(size.height).rounded(.up)) : .zero
        } ?? .zero
        return (back, nameBox, session, standing, expand, close, end - afterName)
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        sessions?.widest = max(0, arrangement.sessionRoom)
        let laid = arrangement
        name.frame = reading(laid.name)
        standingWords.isHidden = laid.standing.isEmpty
        if !standingWords.isHidden { standingWords.frame = reading(laid.standing) }
        if let expand { expand.frame = expand.frame(forAlignmentRect: reading(laid.expand)) }
        if let sessions {
            sessions.isHidden = laid.session.isEmpty
            if !sessions.isHidden { sessions.frame = sessions.frame(forAlignmentRect: reading(laid.session)) }
        }
        if inPlace { back.frame = back.frame(forAlignmentRect: reading(laid.back)) } else { close.frame = close.frame(forAlignmentRect: reading(laid.close)) }
    }

    override public func draw(_: NSRect) {
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: Double(bounds.height) - Look.hairline, width: Double(bounds.width), height: Look.hairline).fill()
    }
}

extension TemplateStanding {
    /// What a drawer of a thread's says of its computer made from an older version of its channel's template (rule 16), "v4 · v5 is
    /// current", and what that means, said on hover; nil on the version new threads start from.
    package var said: (words: String, meant: String)? {
        guard case let .behind(own, current) = self else { return nil }
        return ("\(own) · \(current) is current", "This thread’s computer was made from \(own). " + EnvironmentWords.newThreadsStart(current))
    }
}
