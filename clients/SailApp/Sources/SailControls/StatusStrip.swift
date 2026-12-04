import AppKit
import SailLook

/// One quiet line floating over the foot of a tab's content, across its width, shown only while
/// something the person began there is under way, has just ended, or went wrong: its words on one
/// line, cut at their end, in the secondary ink, or the error ink when they say what went wrong; at
/// its trailing end at most one small action and a close button, mirrored right to left. It is a
/// thing over the page, so it takes no room from the content under it and nothing under it moves
/// as it comes or goes: the ground of what floats, a floating thing's edge along its top, its
/// shadow (``raised``) behind it, and on its edge the progress line at the share done while work is under
/// way. It comes fading in as it rises ``rise`` from its foot and leaves the way it came, over
/// `Look.Timing.fade`; at once while motion is reduced. It knows nothing of what it speaks for:
/// it shows the ``Line`` it is given.
@MainActor
public final class StatusStrip: NSView {
    public struct Line: Equatable, Sendable {
        public let words: String
        public let wrong: Bool
        /// The share of the work done, while it is under way.
        public let progress: Double?
        /// The title of its one action.
        public let action: String?
        public let closes: Bool

        public init(words: String, wrong: Bool = false, progress: Double? = nil, action: String? = nil, closes: Bool = false) {
            self.words = words
            self.wrong = wrong
            self.progress = progress
            self.action = action
            self.closes = closes
        }
    }

    public static let height = Look.Size.strip
    /// How far under its place it starts as it comes, and ends as it leaves: a tooltip's rise.
    static let rise = TooltipStyle.rise
    /// The key of its fade and rise, on its layer and its shadow's.
    package static let moveKey = "move"
    static let leading = Look.Space.l, trailing = Look.Space.m, gap = Look.Space.s

    public var look: Look {
        didSet {
            guard look != oldValue else { return }
            action.look = look
            close.look = look
            progress?.look = look
            raised.look = look
            needsDisplay = true
        }
    }

    public var onAction: @MainActor () -> Void = {}
    public var onClose: @MainActor () -> Void = {}
    /// The line it says; nil once it has none, while it leaves too.
    public private(set) var line: Line?
    /// The line on screen: the one it says, its last while it leaves, none once it is gone.
    package private(set) var drawn: Line?
    /// Its shadow, which its host sets behind it at its frame: shown, hidden and moved with it.
    public let raised: ShadowView
    public let action: SailButton
    public let close: SailButton
    private(set) var progress: ProgressLine?

    public init(look: Look) {
        self.look = look
        raised = ShadowView(.raised, look: look)
        action = SailButton("", kind: .secondary, size: .small, look: look, target: nil, action: nil)
        close = SailButton(icon: .close, label: "Close", size: .row, look: look, target: nil, action: nil)
        super.init(frame: .zero)
        action.target = self
        action.action = #selector(acted(_:))
        close.target = self
        close.action = #selector(closed(_:))
        addSubview(action)
        addSubview(close)
        isHidden = true
        raised.isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// Says `line`, or nothing: it comes where it said nothing, leaves where it says nothing now,
    /// and between two lines changes where it stands.
    public func show(_ line: Line?) {
        guard line != self.line else { return }
        let came = self.line == nil
        self.line = line
        setAccessibilityLabel(line?.words)
        guard let line else { return move(shown: false) }
        drawn = line
        action.isHidden = line.action == nil
        if let title = line.action, action.title != title { action.title = title }
        close.isHidden = !line.closes
        if (progress == nil) == (line.progress == nil) { progress?.fraction = line.progress } else { renewProgress() }
        needsLayout = true
        needsDisplay = true
        if came { move(shown: true) }
    }

    /// It and its shadow fading in as they rise, or fading out as they sink and hidden at the
    /// end (``settle()``); there or gone at once while motion is reduced or it has no layer.
    private func move(shown: Bool) {
        let layers = [layer, raised.layer].compactMap(\.self)
        layers.forEach { $0.removeAnimation(forKey: Self.moveKey) }
        isHidden = false
        raised.isHidden = false
        guard !Motion.shared.reduced, layer != nil else { return settle() }
        let fade = CABasicAnimation(keyPath: "opacity"), rise = CABasicAnimation(keyPath: "transform.translation.y")
        let under = superview?.isFlipped == false ? -Self.rise : Self.rise
        (fade.fromValue, fade.toValue) = shown ? (0, 1) : (1, 0)
        (rise.fromValue, rise.toValue) = shown ? (under, 0) : (0, under)
        let move = CAAnimationGroup()
        move.animations = [fade, rise]
        move.duration = Look.Timing.fade
        move.timingFunction = CAMediaTimingFunction(name: shown ? .easeOut : .easeIn)
        move.fillMode = .forwards
        move.isRemovedOnCompletion = shown
        CATransaction.begin()
        if !shown { CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { self?.settle() } } }
        layers.forEach { $0.add(move, forKey: Self.moveKey) }
        CATransaction.commit()
    }

    /// At rest: hidden with its shadow once it says nothing, its leaving over. A line said again
    /// while it left keeps it, and its coming, as they are.
    package func settle() {
        guard line == nil else { return }
        [layer, raised.layer].forEach { $0?.removeAnimation(forKey: Self.moveKey) }
        drawn = nil
        isHidden = true
        raised.isHidden = true
    }

    /// The progress line, while the line said has a share done.
    private func renewProgress() {
        progress?.removeFromSuperview()
        progress = drawn?.progress.map { share in
            let made = ProgressLine(look: look)
            made.fraction = share
            addSubview(made)
            return made
        }
        needsLayout = true
    }

    var words: NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        let ink = drawn?.wrong == true ? Tint(look.error) : look.textSecondary
        return NSAttributedString(string: drawn?.words ?? "", attributes: [.font: NSFont.interface(.small), .foregroundColor: NSColor(ink), .paragraphStyle: style])
    }

    /// Where the words end: before the controls shown, a gap before each.
    private var controlsWidth: Double {
        [action, close].filter { !$0.isHidden }.reduce(0) { $0 + Double($1.intrinsicContentSize.width) + Self.gap }
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft, width = Double(bounds.width), height = Double(bounds.height)
        progress?.frame = NSRect(x: 0, y: 0, width: width, height: ProgressLine.height)
        var end = width - Self.trailing
        for control in [close, action] where !control.isHidden {
            let size = control.intrinsicContentSize, x = end - Double(size.width)
            control.frame = NSRect(x: rightToLeft ? width - x - Double(size.width) : x, y: (height - Double(size.height)) / 2, width: Double(size.width), height: Double(size.height))
            end = x - Self.gap
        }
    }

    override public func draw(_: NSRect) {
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft, width = Double(bounds.width)
        NSColor(Tint(look.surfacePop)).setFill()
        bounds.fill()
        NSColor(look.separatorStrong).setFill()
        NSRect(x: 0, y: 0, width: width, height: Look.hairline).fill()
        let words = self.words, room = max(width - Self.leading - Self.trailing - controlsWidth, 0), tall = Double(words.size().height)
        let box = NSRect(x: rightToLeft ? width - Self.leading - room : Self.leading, y: (Double(bounds.height) - tall) / 2, width: room, height: tall)
        words.draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// A button pressed while it leaves does nothing: what it spoke for is over.
    @objc private func acted(_: Any?) {
        if line != nil { onAction() }
    }

    @objc private func closed(_: Any?) {
        if line != nil { onClose() }
    }
}
