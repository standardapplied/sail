import AppKit
import SailLook

/// One quiet line floating over the foot of a tab's content, across its width, shown only while
/// something the person began there is under way, has just ended, or went wrong: its words on one
/// line, cut at their end, in the secondary ink, or the error ink when they say what went wrong; at
/// its trailing end at most one small action and a close button, mirrored right to left. It is a
/// thing over the page, so it takes no room from the content under it: the ground of what floats,
/// a floating thing's edge along its top, and on that the progress line at the share done while
/// work is under way. It knows nothing of
/// what it speaks for: it shows the ``Line`` it is given.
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
    static let leading = Look.Space.l, trailing = Look.Space.m, gap = Look.Space.s

    public var look: Look {
        didSet {
            guard look != oldValue else { return }
            action.look = look
            close.look = look
            progress?.look = look
            needsDisplay = true
        }
    }

    public var onAction: @MainActor () -> Void = {}
    public var onClose: @MainActor () -> Void = {}
    public private(set) var line: Line?
    public let action: SailButton
    public let close: SailButton
    private(set) var progress: ProgressLine?

    public init(look: Look) {
        self.look = look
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

    /// Says `line`, or nothing: hidden then.
    public func show(_ line: Line?) {
        guard line != self.line else { return }
        self.line = line
        isHidden = line == nil
        action.isHidden = line?.action == nil
        if let title = line?.action, action.title != title { action.title = title }
        close.isHidden = line?.closes != true
        if (progress == nil) == (line?.progress == nil) { progress?.fraction = line?.progress } else { renewProgress() }
        setAccessibilityLabel(line?.words)
        needsLayout = true
        needsDisplay = true
    }

    /// The progress line, while the line said has a share done.
    private func renewProgress() {
        progress?.removeFromSuperview()
        progress = line?.progress.map { share in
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
        let ink = line?.wrong == true ? Tint(look.error) : look.textSecondary
        return NSAttributedString(string: line?.words ?? "", attributes: [.font: NSFont.interface(.small), .foregroundColor: NSColor(ink), .paragraphStyle: style])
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

    @objc private func acted(_: Any?) {
        onAction()
    }

    @objc private func closed(_: Any?) {
        onClose()
    }
}
