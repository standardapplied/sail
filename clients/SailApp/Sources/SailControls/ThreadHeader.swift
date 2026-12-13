import AppKit
import SailAPI
import SailLook

/// A thread's header bar over its conversation (``ThreadHeaderFacts``, ``ThreadHeaderMeasure``): one calm row. It leads with the one
/// state the thread is in (``ThreadStatus``) as its glyph, its word on hover; the glyph's place is kept where there is none, so the
/// title stands where it always does. Then the title, cut at its end and said whole on hover while it is; after it a restricted
/// thread's lock, which says on hover who reads the thread; then, while the thread is on the board, its task as quiet words, its
/// stage and who claimed it (``ThreadTask``), the words of a write of it in their place while one is under way. At its end the
/// owner's Terminal and Files, each opening the pane beside the conversation on its part (``onOpen``), the one open drawn held, both
/// off with why while Sail does not ask the server (``off``), on whatever the thread's computer; and, for a thread read, ⋯, whose
/// menu, hung from its trailing corner as it stands at the bar's end, is what the person may do with its task (``TaskOffer``), off
/// while that is nothing and in flight, a spinner in place of its dots, while a write of it is under way. Laid from its end: ⋯, Files and Terminal a cluster's gap apart; from its start the
/// glyph's place, the title, the lock and the task's words, which give way first, whole, where they and the title whole do not fit;
/// then the title is cut, down to its least. Nothing overlaps down to ``least``. Placed by arithmetic, mirrored right to left. A
/// hairline runs along its foot.
@MainActor
public final class ThreadHeader: NSView {
    public var look: Look {
        didSet { repaint() }
    }

    /// The state its glyph says; nil, none.
    public var status: ThreadStatus? {
        get { glyph.status }
        set { glyph.status = newValue }
    }

    /// The thread's task as it says it and what it offers; nil, a thread not yet read: no words and no ⋯.
    public var task: ThreadTask? {
        didSet { if task != oldValue { showTask() } }
    }

    /// Why its Terminal and Files cannot be opened now: Sail not connected; nil, they can, whatever the thread's computer, whose
    /// state their pane says.
    public var off: ThreadPartsOff? {
        didSet { if off != oldValue { showOpeners() } }
    }

    /// The part open in the pane beside the conversation, whose button is drawn held; nil, none.
    public var open: ThreadPart? {
        didSet { if open != oldValue { showOpeners() } }
    }

    /// What the person chose of ⋯'s menu.
    public var onTask: @MainActor (TaskOffer) -> Void = { _ in }
    /// The person pressed Terminal or Files: the part to open beside the conversation, or to close where it is open.
    public var onOpen: @MainActor (ThreadPart) -> Void = { _ in }

    public let facts: ThreadHeaderFacts
    package let glyph: StatusGlyphView
    package let title = NSTextField(labelWithString: "")
    package let lock: IconMark?
    /// The task's words, its stage and claimant, after the title.
    package let words = NSTextField(labelWithString: "")
    /// The owner's buttons for the parts beside the conversation, Terminal then Files; none for anyone else.
    package let openers: [(part: ThreadPart, button: SailButton)]
    /// ⋯, the task's menu.
    package let more: SailButton

    public init(_ facts: ThreadHeaderFacts, status: ThreadStatus? = nil, look: Look, mono: LabelFont) {
        self.facts = facts
        self.look = look
        glyph = StatusGlyphView(status, look: look)
        lock = facts.restricted ? IconMark(.lock, look: look) : nil
        openers = facts.beside.compactMap { part in
            part.icon.map { (part, SailButton(icon: $0, label: part.said, kind: .quiet, size: ThreadHeaderMeasure.control, look: look, target: nil, action: nil)) }
        }
        more = SailButton(icon: .more, label: "More", kind: .quiet, size: ThreadHeaderMeasure.control, look: look, target: nil, action: nil)
        super.init(frame: .zero)
        lock?.tip = ThreadWords.restricted
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.tipWhenCut(facts.title)
        words.maximumNumberOfLines = 1
        words.isHidden = true
        more.isHidden = true
        more.target = self
        more.action = #selector(openMore(_:))
        for (part, button) in openers {
            button.target = self
            button.action = #selector(opened(_:))
            button.setAccessibilitySubrole(.toggle)
            if let keys = part.keys { button.says(menuKey: keys.said, mono: mono) }
        }
        for view: NSView in [glyph, title, lock, words].compactMap(\.self) + openers.map(\.button) + [more] {
            addSubview(view)
        }
        showOpeners()
        repaint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    override public var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: ThreadHeaderMeasure.height)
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
        title.attributedStringValue = Draw.text(facts.title, .interface(ThreadHeaderMeasure.title), look.text).cut(.byTruncatingTail)
        words.attributedStringValue = Draw.text(taskWords, .interface(ThreadHeaderMeasure.task), look.textSecondary)
        glyph.look = look
        lock?.look = look
        for button in openers.map(\.button) + [more] {
            button.look = look
        }
        if let task { more.menu = menu(task) }
        needsLayout = true
        needsDisplay = true
    }

    /// What the task's words say: the write under way's word while one is, else its stage and claimant; nothing off the board.
    private var taskWords: String {
        task.flatMap { $0.busy ?? $0.said } ?? ""
    }

    /// The task said again: its words, shown while it is on the board or a write of it is under way; ⋯ shown for a thread read, off
    /// while it offers nothing, in flight with no menu while a write of it is under way.
    private func showTask() {
        words.attributedStringValue = Draw.text(taskWords, .interface(ThreadHeaderMeasure.task), look.textSecondary)
        more.isHidden = task == nil
        more.menu = task.flatMap(menu)
        more.isEnabled = task.map { !$0.offers.isEmpty } ?? false
        if more.busyWord != task?.busy { more.fly(task?.busy) }
        needsLayout = true
    }

    /// ⋯'s menu in the look: what the person may do with the task; none while a write of it is under way or it offers nothing.
    private func menu(_ task: ThreadTask) -> RowMenu? {
        guard task.busy == nil, !task.offers.isEmpty else { return nil }
        return RowMenu(TaskOffer.actions(task.offers) { [weak self] in self?.onTask($0) }, look: look)
    }

    /// Terminal and Files as the thread's computer, the connection and the pane beside the conversation stand: on with their key on
    /// hover while they can be opened, else off with why, but the open one, which closes; the open one held, and said to VoiceOver as
    /// on.
    private func showOpeners() {
        for (part, button) in openers {
            button.isEnabled = off == nil || open == part
            button.why = button.isEnabled ? nil : off?.said(part)
            button.held = open == part
            button.setAccessibilityValue(open == part ? 1 : 0)
        }
    }

    /// ⋯ pressed: its menu hung from its trailing corner, as a button at a bar's end hangs one, so it never runs past the window.
    @objc private func openMore(_ sender: SailButton) {
        guard let menu = sender.menu else { return }
        MenuOpener.open(menu, fromTrailingCornerOf: sender)
    }

    @objc private func opened(_ sender: SailButton) {
        guard let part = openers.first(where: { $0.button === sender })?.part else { return }
        onOpen(part)
    }

    /// The room the lock takes after the title, its gap before it; none where the thread is not restricted.
    private var lockRoom: Double {
        facts.restricted ? ThreadHeaderMeasure.lockGap + ThreadHeaderMeasure.lock : 0
    }

    /// Where the title starts: after the glyph's place, kept whether or not it shows.
    private static let titleStart = ThreadHeaderMeasure.leading + ThreadHeaderMeasure.glyph + ThreadHeaderMeasure.glyphGap

    /// How many buttons stand at its end: Terminal and Files where it offers them, and ⋯.
    private var buttons: Int {
        openers.count + 1
    }

    /// How wide its buttons stand together, a cluster's gap apart.
    private var buttonsWidth: Double {
        Double(buttons) * ThreadHeaderMeasure.control.height + Double(buttons - 1) * ThreadHeaderMeasure.controlGap
    }

    /// The least width at which nothing in it overlaps, whatever it says: the glyph's place, the title's least, the lock, and the
    /// buttons, a group's gap after the title.
    package var least: Double {
        Self.titleStart + ThreadHeaderMeasure.titleLeast + lockRoom + ThreadHeaderMeasure.gap + buttonsWidth + ThreadHeaderMeasure.trailing
    }

    /// Where its parts stand from the leading edge, each centred in the bar: the glyph, the title's room, the lock, the task's
    /// words (zero where they give way), and the buttons in order, each its box without the room round it.
    package var arrangement: (glyph: NSRect, title: NSRect, lock: NSRect, words: NSRect, buttons: [NSRect]) {
        let width = Double(bounds.width), height = Double(bounds.height), side = ThreadHeaderMeasure.control.height
        func box(_ wide: Double, at x: Double, tall: Double) -> NSRect {
            NSRect(x: x, y: ((height - tall) / 2).rounded(.down), width: wide, height: tall)
        }
        let first = width - ThreadHeaderMeasure.trailing - buttonsWidth
        let buttons = (0 ..< buttons).map { box(side, at: first + Double($0) * (side + ThreadHeaderMeasure.controlGap), tall: side) }
        let end = first - ThreadHeaderMeasure.gap, start = Self.titleStart
        let named = Self.fitting(title), said = words.stringValue.isEmpty ? nil : Self.fitting(words)
        let wordsRoom = said.map { ThreadHeaderMeasure.gap + $0.width } ?? 0
        let whole = start + named.width + lockRoom + wordsRoom <= end
        let titleWidth = min(named.width, max(0, end - start - lockRoom))
        let titled = box(titleWidth, at: start, tall: named.height)
        let locked = box(lockRoom > 0 ? ThreadHeaderMeasure.lock : 0, at: Double(titled.maxX) + ThreadHeaderMeasure.lockGap, tall: ThreadHeaderMeasure.lock)
        let worded = said.map { whole ? box($0.width, at: Double(titled.maxX) + lockRoom + ThreadHeaderMeasure.gap, tall: $0.height) : .zero } ?? .zero
        let glyph = box(ThreadHeaderMeasure.glyph, at: ThreadHeaderMeasure.leading, tall: ThreadHeaderMeasure.glyph)
        return (glyph, titled, locked, worded, buttons)
    }

    /// The size that shows all of `label`'s words on its line, in whole points.
    private static func fitting(_ label: NSTextField) -> (width: Double, height: Double) {
        let size = label.cell?.cellSize ?? .zero
        return (Double(size.width).rounded(.up), Double(size.height).rounded(.up))
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let laid = arrangement
        glyph.frame = reading(laid.glyph)
        title.frame = reading(laid.title)
        lock?.frame = reading(laid.lock)
        words.isHidden = laid.words.isEmpty
        if !words.isHidden { words.frame = reading(laid.words) }
        for (button, box) in zip(openers.map(\.button) + [more], laid.buttons) {
            button.frame = button.frame(forAlignmentRect: reading(box))
        }
    }

    override public func draw(_: NSRect) {
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: Double(bounds.height) - Look.hairline, width: Double(bounds.width), height: Look.hairline).fill()
    }
}

/// A thread's task as its header says it: its stage and who claimed it, nil while the thread is off the board or its stage is one
/// the app does not know; what the person may do with it (``TaskOffer``), on ⋯'s menu; and the word of a write of it under way.
public struct ThreadTask: Equatable, Sendable {
    public let said: String?
    public let offers: [TaskOffer]
    public let busy: String?

    public init(said: String?, offers: [TaskOffer], busy: String? = nil) {
        self.said = said
        self.offers = offers
        self.busy = busy
    }
}

extension ThreadPart {
    /// Its button's icon in a thread's header: the terminal's, and the folder for Files; none for the conversation, which always
    /// shows.
    package var icon: LineIcon? {
        switch self {
        case .conversation: nil
        case .terminal: .terminal
        case .files: .folder
        }
    }

    /// The key that opens or closes it beside the conversation, View ▸ Show Terminal and Show Files: ⌥⌘T and ⌥⌘F; and how it is
    /// said.
    package var keys: (key: String, modifiers: NSEvent.ModifierFlags, said: String)? {
        let key: String
        switch self {
        case .conversation: return nil
        case .terminal: key = "t"
        case .files: key = "f"
        }
        return (key, [.option, .command], Shortcut.said(key, option: true, command: true) ?? "")
    }
}
