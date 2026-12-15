import AppKit
import SailLook

/// One thing the app is doing for the person, floating over the page in the floating box's drawing
/// turned over to ink (``PopBox``), its words and controls in the look turned over
/// (``Look/turnedOver``): what is happening and, under it, how far, each whole on as many as
/// `ToastMeasure.rows` rows, which the toast grows to hold, and only past them cut, at a word; at its
/// trailing end at most one small action and, where it stays until it is closed, a close button;
/// while the work is under way the progress line along its foot, inside its hairline, at the share
/// done; a failure's first line in the error ink. Mirrored right to left, its words aligned there
/// and each read in its own direction. It never takes the keys,
/// and a click on it is its own: nothing under it hears one. It knows nothing of what it speaks
/// for: it shows what it ``Says``.
@MainActor
public final class Toast: NSView {
    public struct Says: Equatable, Sendable {
        public enum State: Equatable, Sendable {
            /// Under way, at the share done where that is known.
            case working(Double?)
            case done
            case failed
        }

        public let state: State
        /// What is happening.
        public let words: String
        /// How far.
        public let detail: String?
        /// The title of its one action.
        public let action: String?

        public init(_ state: State, words: String, detail: String? = nil, action: String? = nil) {
            self.state = state
            self.words = words
            self.detail = detail
            self.action = action
        }

        var working: Bool {
            if case .working = state { true } else { false }
        }

        /// The share done, where it is under way and that is known.
        var share: Double? {
            if case let .working(share) = state { share } else { nil }
        }
    }

    public var look: Look {
        didSet {
            guard look != oldValue else { return }
            box.look = look
            action.look = look.turnedOver
            close.look = look.turnedOver
            progress?.look = look.turnedOver
            lines.said = said
        }
    }

    public var onAction: @MainActor () -> Void = {}
    public var onClose: @MainActor () -> Void = {}
    public private(set) var says: Says
    /// What whoever stacks it has it say on a quiet line of its own under its words: those it
    /// stands for.
    public var counted: String? {
        didSet {
            guard counted != oldValue else { return }
            lines.said = said
            needsLayout = true
        }
    }

    public let action: SailButton
    public let close: SailButton
    private(set) var progress: ProgressLine?
    let box: PopBox
    /// What it holds, inside its hairline and cut to the hairline's inner corner, so the progress
    /// line never shows under the edge where the corner turns.
    private let face = NSView()
    private let lines = ToastLines()

    public init(_ says: Says, look: Look) {
        self.says = says
        self.look = look
        box = PopBox(look: look, inverse: true)
        action = SailButton("", kind: .secondary, size: .small, look: look.turnedOver, target: nil, action: nil)
        close = SailButton(icon: .close, label: "Close", size: .row, look: look.turnedOver, target: nil, action: nil)
        super.init(frame: .zero)
        wantsLayer = true
        action.target = self
        action.action = #selector(acted(_:))
        close.target = self
        close.action = #selector(closed(_:))
        face.wantsLayer = true
        face.layer?.cornerRadius = Look.Corner.inside(Look.Corner.panel, inset: Look.hairline)
        face.layer?.masksToBounds = true
        box.autoresizingMask = [.width, .height]
        addSubview(box)
        box.inside.addSubview(face)
        for view: NSView in [lines, action, close] {
            face.addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        show()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Says `says` where it stands.
    public func say(_ says: Says) {
        guard says != self.says else { return }
        self.says = says
        show()
    }

    private func show() {
        action.isHidden = says.action == nil
        if let title = says.action, action.title != title { action.title = title }
        close.isHidden = says.working
        if says.working, let progress { progress.fraction = says.share } else { renewProgress() }
        lines.said = said
        setAccessibilityLabel([says.words, says.detail].compactMap(\.self).joined(separator: ", "))
        needsLayout = true
    }

    /// The progress line, while the work is under way.
    private func renewProgress() {
        progress?.removeFromSuperview()
        progress = says.working ? ProgressLine(look: look.turnedOver) : nil
        guard let progress else { return }
        progress.fraction = says.share
        progress.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        face.addSubview(progress)
    }

    /// Its words and its progress line read the way it is told to.
    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            guard userInterfaceLayoutDirection != oldValue else { return }
            progress?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            lines.said = said
            needsLayout = true
        }
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// Its lines as set: what is happening, then how far, then those it stands for. Each is
    /// aligned to the side reading starts from and keeps its own writing direction, so words of
    /// a left to right language read as written in a right to left layout.
    var said: [NSAttributedString] {
        let ink = look.turnedOver
        var set = [(says.words, TextSetting.interface(ToastMeasure.words), says.state == .failed ? Tint(ink.error) : ink.text)]
        for quiet in [says.detail, counted].compactMap(\.self) {
            set.append((quiet, .interface(ToastMeasure.detail), ink.textTertiary))
        }
        return set.map { words, setting, ink in
            NSAttributedString(string: words, attributes: setting.attributes(ink, alignment: rightToLeft ? .right : .left))
        }
    }

    private var controls: [SailButton] {
        [close, action].filter { !$0.isHidden }
    }

    /// How wide its words stand in a toast `width` wide: what its controls and its padding leave.
    private func room(in width: Double) -> Double {
        let taken = controls.reduce(0) { $0 + Double($1.intrinsicContentSize.width) + ToastMeasure.gap }
        return max(width - 2 * (Look.hairline + ToastMeasure.beside) - taken, 0)
    }

    /// How tall it stands `width` wide: as its lines there or the taller control it shows, inside
    /// its padding and its hairline.
    public func height(at width: Double) -> Double {
        let tallest = controls.map { Double($0.intrinsicContentSize.height) }.max() ?? 0
        return 2 * (Look.hairline + ToastMeasure.over) + max(ToastLines.height(of: said, at: room(in: width)), tallest)
    }

    override public func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    /// `rect` of its face as it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard rightToLeft else { return rect }
        return NSRect(x: Double(face.bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let around = bounds.insetBy(dx: Look.hairline, dy: Look.hairline)
        if face.frame != around { face.frame = around }
        let width = Double(around.width), height = Double(around.height)
        var end = width - ToastMeasure.beside
        for control in controls {
            let size = control.intrinsicContentSize, x = end - Double(size.width)
            control.frame = control.frame(forAlignmentRect: reading(NSRect(x: x, y: (height - Double(size.height)) / 2, width: Double(size.width), height: Double(size.height))))
            end = x - ToastMeasure.gap
        }
        let room = max(end - ToastMeasure.beside, 0), tall = ToastLines.height(of: lines.said, at: room)
        lines.frame = reading(NSRect(x: ToastMeasure.beside, y: (height - tall) / 2, width: room, height: tall))
        progress?.frame = NSRect(x: 0, y: 0, width: width, height: ProgressLine.height)
    }

    /// A click on it goes no further: what is under it is not what the person clicked.
    override public func mouseDown(with _: NSEvent) {}

    @objc private func acted(_: Any?) {
        onAction()
    }

    @objc private func closed(_: Any?) {
        onClose()
    }
}

/// A toast's lines, one under another from its top: each whole on as many rows as it wraps to,
/// `ToastMeasure.rows` at most, and one longer than that cut after the last word that leaves it
/// there with the mark that says so.
@MainActor
final class ToastLines: NSView {
    var said: [NSAttributedString] = [] {
        didSet { if said != oldValue { needsDisplay = true } }
    }

    static func height(of said: [NSAttributedString], at width: Double) -> Double {
        said.reduce(0) { $0 + tall($1, at: width) }
    }

    /// How tall one row of `line` is: what its style says.
    private static func row(_ line: NSAttributedString) -> Double {
        guard line.length > 0, let style = line.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle else { return 0 }
        return Double(style.maximumLineHeight)
    }

    /// How many rows `line` wraps to `width` wide.
    static func rows(_ line: NSAttributedString, at width: Double) -> Int {
        let row = row(line)
        guard row > 0, width > 0 else { return 1 }
        let whole = Double(line.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin).height)
        return max(Int((whole / row).rounded()), 1)
    }

    private static func tall(_ line: NSAttributedString, at width: Double) -> Double {
        row(line) * Double(min(rows(line, at: width), ToastMeasure.rows))
    }

    /// `line` as it is drawn `width` wide: itself where its rows hold it, else its words up to
    /// the last with which it and "…" stand in them. One word too long for that is cut by the
    /// drawing, at a letter.
    static func cut(_ line: NSAttributedString, at width: Double) -> NSAttributedString {
        guard rows(line, at: width) > ToastMeasure.rows else { return line }
        var words = line.string.split(separator: " ")
        while words.count > 1 {
            words.removeLast()
            let shorter = NSAttributedString(string: words.joined(separator: " ") + "…", attributes: line.attributes(at: 0, effectiveRange: nil))
            if rows(shorter, at: width) <= ToastMeasure.rows { return shorter }
        }
        return line
    }

    /// Its lines as drawn at its width.
    var drawn: [NSAttributedString] {
        said.map { Self.cut($0, at: Double(bounds.width)) }
    }

    override var isFlipped: Bool {
        true
    }

    override func setFrameSize(_ size: NSSize) {
        let resized = size != frame.size
        super.setFrameSize(size)
        if resized { needsDisplay = true }
    }

    override func draw(_: NSRect) {
        var top = 0.0
        let width = Double(bounds.width)
        for line in drawn {
            let tall = Self.tall(line, at: width)
            line.draw(with: NSRect(x: 0, y: top, width: width, height: tall), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            top += tall
        }
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}
