import SailChat
import SailDesign
import UIKit

/// The conversation's rows, one under another in a readable column that scrolls. It follows its
/// newest line while the person is at its foot; once they scroll up it stays where they read, and
/// Jump to Latest floats over its foot, raised off the page, until they are back. While a finger
/// holds it, it moves only with the finger. Dragging it down puts the keyboard away.
@MainActor
public final class Transcript: UIView, UIScrollViewDelegate {
    public let scroll = UIScrollView()
    public let jump: TouchButton
    /// The shadow Jump to Latest is raised on, shown with it.
    public let raised = Raised(radius: ButtonSize.small.radius)
    /// Whether it follows its newest line: the person is at its foot, or jumped there.
    public private(set) var pinned = true
    private let column = UIStackView()

    public init(type: TouchType) {
        jump = TouchButton(ChatWords.jump, .secondary, size: .small, icon: .down, type: type)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        scroll.delegate = self
        column.axis = .vertical
        column.isLayoutMarginsRelativeArrangement = true
        column.directionalLayoutMargins = NSDirectionalEdgeInsets(top: Look.Space.l, leading: ChatColumn.narrowMargin, bottom: Look.Space.l, trailing: ChatColumn.narrowMargin)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        scroll.fill(self)
        scroll.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor), column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        ])
        column.keepReadable(in: scroll.contentLayoutGuide)
        jump.addAction(UIAction { [unowned self] _ in follow() }, for: .touchUpInside)
        addSubview(raised)
        addSubview(jump)
        raised.fill(jump)
        offer(false)
        NSLayoutConstraint.activate([jump.centerXAnchor.constraint(equalTo: centerXAnchor), jump.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -Look.Space.l)])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Transcript is made in code")
    }

    /// The rows it shows, top to bottom.
    public var rows: [UIView] {
        column.arrangedSubviews
    }

    /// Shows `rows` in order, each `gaps` apart from the next; a row it already shows keeps its
    /// view and its place on screen. The rows it shows already, from the top, are passed over:
    /// what a new line costs does not grow with the rows above it.
    public func show(_ rows: [UIView], gaps: [Double]) {
        let kept = zip(column.arrangedSubviews, rows).prefix { $0 === $1 }.count
        for (index, row) in rows.enumerated().dropFirst(kept) {
            column.insertArrangedSubview(row, at: index)
        }
        for stale in column.arrangedSubviews.dropFirst(rows.count) {
            stale.removeFromSuperview()
        }
        for (row, gap) in zip(rows, gaps).dropFirst(max(0, kept - 1)) {
            column.setCustomSpacing(gap, after: row)
        }
        setNeedsLayout()
    }

    /// Back to the newest line, and following it again.
    public func follow() {
        pinned = true
        offer(false)
        setNeedsLayout()
        layoutIfNeeded()
    }

    private func offer(_ jumping: Bool) {
        jump.isHidden = !jumping
        raised.isHidden = !jumping
    }

    /// Where the scroll stands when its newest line is in sight.
    public var foot: Double {
        max(-scroll.adjustedContentInset.top, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
    }

    /// While it follows and no finger holds it, each layout ends at the foot: rows that came or
    /// grew are in sight. What the layout itself moves is no scroll of the person's.
    override public func layoutSubviews() {
        super.layoutSubviews()
        settling = true
        scroll.layoutIfNeeded()
        if pinned, !held { scroll.contentOffset = CGPoint(x: 0, y: foot) }
        insets = scroll.adjustedContentInset
        settling = false
    }

    /// A scroll the system makes as the bars or the keyboard change the room is laid out again,
    /// not followed. Any other scroll is the person's: a drag, a flick, a tap on the status bar.
    /// It follows while that leaves them at the foot, and always while every row is in sight.
    public func scrollViewDidScroll(_ scroll: UIScrollView) {
        guard !settling else { return }
        guard scroll.adjustedContentInset == insets else { return setNeedsLayout() }
        place()
    }

    /// A finger on it: from here to its lift, a reply that streams moves nothing under it, however
    /// slowly it drags and however far past the foot it pulls.
    public func scrollViewWillBeginDragging(_: UIScrollView) {
        held = true
    }

    /// The finger lifted: it follows again if that left the person at the foot.
    public func scrollViewDidEndDragging(_: UIScrollView, willDecelerate _: Bool) {
        held = false
        place()
    }

    private func place() {
        let fits = scroll.contentSize.height + insets.top + insets.bottom <= scroll.bounds.height
        pinned = fits || scroll.contentOffset.y >= foot - Look.Space.s
        offer(!pinned)
    }

    private var settling = false
    private var held = false
    /// The room the bars and the keyboard left at the last layout.
    private var insets = UIEdgeInsets.zero
}
