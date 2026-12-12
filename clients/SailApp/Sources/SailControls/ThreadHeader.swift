import AppKit
import SailLook

/// A thread's header bar over its pane (``ThreadHeaderFacts``, ``ThreadHeaderMeasure``): its title,
/// cut at its end and said whole on hover while it is; after the title a restricted thread's lock,
/// which says on hover who reads the thread; at its end the switch between the thread's parts
/// (``Segments``, the pane's), only where it offers more than one; before that the thread's state
/// (``ThreadStateLabel``) at a place of its own, so it moves with nothing else; before the state,
/// where it is given one, the thread's task (``TaskChip``): Add to Board off the board, else its
/// stage and claimant on a small pop-up button whose menu is what the person may do with it. A
/// hairline runs along its foot. Laid from its end: the switch, then the state, then the task, then
/// the title, which keeps at least ``ThreadHeaderMeasure/titleLeast``; where the state's word would
/// take that, its mark stands alone and says its word on hover (``Fit``); the task is cut at its end
/// to what the title whole leaves it, or to a few letters past the title's least, and gives way
/// below those. Nothing overlaps down to ``least``. Placed by arithmetic, mirrored right to left.
@MainActor
public final class ThreadHeader: NSView {
    public var look: Look {
        didSet { repaint() }
    }

    public var state: ThreadState {
        didSet {
            guard state != oldValue else { return }
            stateLabel.state = state
            needsLayout = true
        }
    }

    /// The thread's task as the chip says it; nil, no chip.
    public var chip: TaskChip? {
        didSet { if chip != oldValue { makeTask() } }
    }

    /// What the person chose of the chip: Add to Board, or an item of its menu.
    public var onTask: @MainActor (TaskOffer) -> Void = { _ in }

    public let facts: ThreadHeaderFacts
    /// The chip's button, while there is a chip.
    package private(set) var task: SailButton?
    package let title = NSTextField(labelWithString: "")
    package let lock: IconMark?
    package let stateLabel: ThreadStateLabel
    package let parts: Segments<ThreadPart>?

    public init(_ facts: ThreadHeaderFacts, state: ThreadState = .quiet, chosen: ThreadPart = .conversation, look: Look, onChoose: @escaping @MainActor (ThreadPart) -> Void) {
        self.facts = facts
        self.state = state
        self.look = look
        lock = facts.restricted ? IconMark(.lock, look: look) : nil
        stateLabel = ThreadStateLabel(state, style: ThreadHeaderMeasure.state, look: look)
        parts = facts.switches ? Segments(facts.parts, chosen: chosen, height: ThreadHeaderMeasure.parts, look: look, said: \.said) : nil
        super.init(frame: .zero)
        parts?.onChoose = onChoose
        lock?.tip = ThreadWords.restricted
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.tipWhenCut(facts.title)
        for view: NSView in [title, lock, stateLabel, parts].compactMap(\.self) {
            addSubview(view)
        }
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

    private func repaint() {
        title.attributedStringValue = Draw.text(facts.title, .interface(ThreadHeaderMeasure.title), look.text).cut(.byTruncatingTail)
        lock?.look = look
        stateLabel.look = look
        parts?.look = look
        task?.look = look
        if let chip, chip.said != nil, chip.busy == nil { task?.menu = menu(chip) }
        needsLayout = true
        needsDisplay = true
    }

    /// The chip's button made again for ``chip``: Add to Board, which puts the thread on the board, or the task's words opening its
    /// menu, off while it offers nothing; in flight under its word, with no menu, while a write of the task is under way.
    private func makeTask() {
        task?.removeFromSuperview()
        task = chip.map { chip in
            let made: SailButton
            if let said = chip.said {
                made = SailButton(said, kind: .secondary, size: ChannelHeaderMeasure.control, popUp: true, look: look, target: MenuOpener.shared, action: #selector(MenuOpener.open(_:)))
                made.menu = chip.busy == nil ? menu(chip) : nil
            } else {
                made = SailButton(TaskOffer.addToBoard.title, kind: .secondary, size: ChannelHeaderMeasure.control, look: look, target: self, action: #selector(addToBoard(_:)))
            }
            made.isEnabled = !chip.offers.isEmpty
            made.fly(chip.busy)
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made)
            return made
        }
        needsLayout = true
    }

    /// The chip's menu in the look: what the person may do with the task.
    private func menu(_ chip: TaskChip) -> RowMenu {
        RowMenu(TaskOffer.actions(chip.offers) { [weak self] in self?.onTask($0) }, look: look)
    }

    @objc private func addToBoard(_: Any?) {
        onTask(.addToBoard)
    }

    /// How the state is said: its word whole, or its mark alone with its word on hover, where the
    /// word would take the title's least.
    package enum Fit: Equatable {
        case word, mark
    }

    /// The room the lock takes after the title, its gap before it; none where the thread is not
    /// restricted.
    private static func lockRoom(_ facts: ThreadHeaderFacts) -> Double {
        facts.restricted ? ThreadHeaderMeasure.lockGap + ThreadHeaderMeasure.lock : 0
    }

    /// The least width at which nothing in it overlaps, whatever its state: the title's least, the
    /// lock, the widest state mark (one with its ring) and the switch, each its gap apart.
    package var least: Double {
        let mark = StateMarkPaint.side + 2 * StateMarkPaint.ringReach, switched = parts.map { ThreadHeaderMeasure.gap + Double($0.fittingSize.width) } ?? 0
        return ThreadHeaderMeasure.leading + ThreadHeaderMeasure.titleLeast + Self.lockRoom(facts) + ThreadHeaderMeasure.gap + mark + switched + ThreadHeaderMeasure.trailing
    }

    /// Where its parts stand from the leading edge, each centred in the bar: the title's room, the
    /// lock, the task's chip, the state, the switch; how the state is said; and the room the chip is
    /// given, beyond the title's least and the lock.
    package var arrangement: (title: NSRect, lock: NSRect, task: NSRect, state: NSRect, parts: NSRect, fit: Fit, taskRoom: Double) {
        let width = Double(bounds.width), height = Double(bounds.height), gap = ThreadHeaderMeasure.gap
        func box(_ wide: Double, endingAt end: Double, tall: Double) -> NSRect {
            NSRect(x: end - wide, y: ((height - tall) / 2).rounded(.down), width: wide, height: tall)
        }
        let switched = parts.map { box(Double($0.fittingSize.width), endingAt: width - ThreadHeaderMeasure.trailing, tall: ThreadHeaderMeasure.parts) }
        let stateEnd = switched.map { Double($0.minX) - gap } ?? width - ThreadHeaderMeasure.trailing
        let start = ThreadHeaderMeasure.leading, lockRoom = Self.lockRoom(facts)
        let mark = state.mark(look)?.room ?? 0, word = stateLabel.fittingWidth.rounded(.up)
        let fit: Fit = stateEnd - start - word - gap >= ThreadHeaderMeasure.titleLeast + lockRoom ? .word : .mark
        let said = fit == .word ? word : mark
        let stated = box(said, endingAt: stateEnd, tall: ThreadHeaderMeasure.state.lineHeight)
        let taskEnd = said > 0 ? Double(stated.minX) - gap : stateEnd
        let taskRoom = taskEnd - start - ThreadHeaderMeasure.titleLeast - lockRoom - gap
        let tasked = task.flatMap { task in
            task.isHidden ? nil : box(Double(task.intrinsicContentSize.width), endingAt: taskEnd, tall: ChannelHeaderMeasure.control.height)
        }
        let titleEnd = (tasked.map { Double($0.minX) - gap } ?? taskEnd) - lockRoom
        let named = min(Self.fitting(title).width, max(0, titleEnd - start))
        let titled = box(named, endingAt: start + named, tall: Self.fitting(title).height)
        let locked = box(lockRoom > 0 ? ThreadHeaderMeasure.lock : 0, endingAt: Double(titled.maxX) + lockRoom, tall: ThreadHeaderMeasure.lock)
        return (titled, locked, tasked ?? .zero, stated, switched ?? .zero, fit, taskRoom)
    }

    /// The task's chip given `room` beyond the title's least: what the title whole leaves it, or at least a few letters, cut to
    /// that; hidden where the room is under those.
    private func fitTask(_ room: Double) {
        guard let task else { return }
        let least = ChannelHeaderMeasure.control.width(label: ThreadHeaderMeasure.titleLeast, mark: task.busyWord != nil, hint: ButtonSize.chevron)
        let titleBeyond = max(0, Self.fitting(title).width - ThreadHeaderMeasure.titleLeast)
        task.widest = min(room, max(least, room - titleBeyond))
        task.isHidden = room < least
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
        fitTask(arrangement.taskRoom)
        let laid = arrangement
        title.frame = reading(laid.title)
        lock?.frame = reading(laid.lock)
        if let task, !task.isHidden { task.frame = task.frame(forAlignmentRect: reading(laid.task)) }
        stateLabel.frame = reading(laid.state)
        let hovered = laid.fit == .mark ? state.said : nil
        if stateLabel.tip != hovered { stateLabel.tip = hovered }
        if let parts { parts.frame = reading(laid.parts) }
    }

    override public func draw(_: NSRect) {
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: Double(bounds.height) - Look.hairline, width: Double(bounds.width), height: Look.hairline).fill()
    }
}

/// A thread's task as its header's chip says it: its stage and who claimed it, nil while the thread is off the board (the chip is
/// then Add to Board); what the person may do with it (``TaskOffer``); and the word of a write of it under way.
public struct TaskChip: Equatable, Sendable {
    public let said: String?
    public let offers: [TaskOffer]
    public let busy: String?

    public init(said: String?, offers: [TaskOffer], busy: String? = nil) {
        self.said = said
        self.offers = offers
        self.busy = busy
    }
}
