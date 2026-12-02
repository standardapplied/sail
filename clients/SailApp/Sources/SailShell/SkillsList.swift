import AppKit
import SailChat
import SailControls
import SailLook

/// The / list (4h): the session's skills, then its other commands, under their eyebrows, the row
/// chosen on a list row's chosen tile, the one under the pointer on its hover fill, also as the
/// list scrolls under a still pointer; ↑↓ move, ⏎ or a click picks, and past eight rows it scrolls.
/// It floats over the conversation on the pop surface and shadow; the field keeps the keys.
@MainActor
final class SkillsList: NSView {
    static let row = 28.0, head = 26.0, pad = 5.0, width = 360.0, most = 8.0

    let raised: PopShadowView
    let box = FlippedView()
    let scroll: QuietScrollView
    let document = FlippedView()
    private(set) var listed: [ChatCommand] = []
    private(set) var chosen = 0
    private(set) var rows: [FlippedView] = []
    private var heads: [NSTextField] = []
    private var tops: [Double] = []
    private var contentHeight = 0.0
    private let ink: ChatInk
    private var hover: Hover?
    var onPick: @MainActor (ChatCommand) -> Void = { _ in }

    /// The row under the pointer, nil over none.
    var pointed: Int? {
        hover?.point.flatMap { row(at: document.convert($0, from: self)) }
    }

    init(ink: ChatInk) {
        self.ink = ink
        raised = PopShadowView(look: ink.look)
        raised.radius = Look.Corner.panel
        scroll = QuietScrollView(look: ink.look)
        super.init(frame: .zero)
        box.wantsLayer = true
        box.layer?.cornerRadius = Look.Corner.panel
        box.layer?.borderWidth = Look.hairline
        box.layer?.borderColor = NSColor(ink.look.separatorStrong).cgColor
        box.layer?.backgroundColor = NSColor(ink.look.surfacePop).cgColor
        box.layer?.masksToBounds = true
        scroll.documentView = document
        scroll.drawsBackground = false
        box.addSubview(scroll)
        addSubview(raised)
        addSubview(box)
        isHidden = true
        hover = Hover(over: self, moves: true) { [weak self] in self?.paintFills() }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    @objc private func scrolled() {
        paintFills()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// Lists `commands`, the first chosen; hidden when there are none.
    func show(_ commands: [ChatCommand]) {
        isHidden = commands.isEmpty
        guard commands != listed else { return }
        listed = commands
        chosen = 0
        (rows as [NSView] + heads).forEach { $0.removeFromSuperview() }
        (rows, heads, tops) = ([], [], [])
        var y = Self.pad
        for (index, command) in commands.enumerated() {
            if index == 0 || command.skill != commands[index - 1].skill {
                let head = NSTextField(labelWithAttributedString: Draw.text(command.skill ? "Skills" : "Commands", ink.mono.font(Look.Step.caption.points) as NSFont, ink.look.textTertiary, tracking: Look.Tracking.eyebrow, upper: true))
                head.frame.origin = NSPoint(x: Self.pad + 6, y: y + 9)
                head.sizeToFit()
                document.addSubview(head)
                heads.append(head)
                y += Self.head
            }
            let row = FlippedView()
            row.wantsLayer = true
            row.layer?.cornerRadius = Look.Corner.control
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingTail
            row.addSubview(label)
            document.addSubview(row)
            rows.append(row)
            tops.append(y)
            y += Self.row
        }
        contentHeight = y + Self.pad
        paintChosen()
        needsLayout = true
    }

    /// Its height on screen: every row up to eight, past which it scrolls.
    var height: Double {
        min(contentHeight, Self.most * Self.row + 2 * Self.head + 2 * Self.pad)
    }

    func move(_ by: Int) {
        guard !listed.isEmpty else { return }
        chosen = min(max(0, chosen + by), listed.count - 1)
        paintChosen()
        document.scrollToVisible(NSRect(x: 0, y: tops[chosen] - (chosen == 0 ? Self.head + Self.pad : 0), width: 1, height: Self.row + (chosen == listed.count - 1 ? Self.pad : 0)))
    }

    func pick() {
        guard listed.indices.contains(chosen) else { return }
        onPick(listed[chosen])
    }

    /// Each row's slash and name in ink.
    private func paintChosen() {
        for (index, row) in rows.enumerated() {
            let said = NSMutableAttributedString(string: "/  ", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(ink.look.textTertiary)])
            said.append(NSAttributedString(string: listed[index].name, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(ink.look.text)]))
            (row.subviews.first as? NSTextField)?.attributedStringValue = said
        }
        paintFills()
    }

    /// A list row's fills: the chosen row on the chosen tile, the one under the pointer on the hover
    /// fill.
    private func paintFills() {
        let pointed = pointed
        for (index, row) in rows.enumerated() {
            let fill = RowPaint(RowState(chosen: index == chosen, hovered: index == pointed)).fill(ink.look)
            row.layer?.backgroundColor = fill.map { NSColor($0).cgColor }
        }
    }

    /// The row at `point` in the document, nil between or past the rows.
    private func row(at point: NSPoint) -> Int? {
        guard let index = tops.lastIndex(where: { $0 <= Double(point.y) }), Double(point.y) < tops[index] + Self.row else { return nil }
        return index
    }

    /// Clicks are the list's while it shows, a row's picking it; the wheel scrolls it. Hidden, it
    /// takes none: this replaces AppKit's own hit test, which is what passes over a hidden view.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        return self
    }

    override func scrollWheel(with event: NSEvent) {
        scroll.scrollWheel(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard let index = row(at: document.convert(event.locationInWindow, from: nil)) else { return }
        chosen = index
        pick()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func layout() {
        super.layout()
        raised.frame = bounds
        box.frame = bounds
        scroll.frame = box.bounds
        let width = Double(bounds.width)
        document.frame = NSRect(x: 0, y: 0, width: width, height: contentHeight)
        for (row, top) in zip(rows, tops) {
            row.frame = NSRect(x: Self.pad, y: top, width: width - 2 * Self.pad, height: Self.row)
            guard let label = row.subviews.first else { continue }
            let height = Double(label.fittingSize.height)
            label.frame = NSRect(x: 8, y: (Self.row - height) / 2, width: width - 2 * Self.pad - 16, height: height)
        }
    }
}
