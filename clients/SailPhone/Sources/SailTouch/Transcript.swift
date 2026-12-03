import SailChat
import SailDesign
import UIKit

/// The conversation's rows, one under another in a readable column that scrolls. Only the rows in
/// sight, and a screen above and below, have views: every other row is a height
/// (``ConversationHeights``), measured once it was in sight and estimated before, so a chat of
/// two thousand messages opens, streams and scrolls at the cost of a screen of them. Under the
/// rows stands its foot: the messages sending, the working line, what the chat says of itself.
/// It follows its newest line while the person is at its foot; once they scroll up it stays where
/// they read, the first row in sight held in place while the rows above it are measured, and Jump
/// to Latest floats over its foot, raised off the page, until they are back. While a finger holds
/// it, it moves only with the finger. Dragging it down puts the keyboard away.
@MainActor
public final class Transcript: UIView, UIScrollViewDelegate {
    public let scroll = UIScrollView()
    public let jump: TouchButton
    /// The shadow Jump to Latest is raised on, shown with it.
    public let raised = Raised(radius: ButtonSize.small.radius)
    /// Whether it follows its newest line: the person is at its foot, or jumped there.
    public private(set) var pinned = true
    /// How many times a row was measured, and how many times a row in sight was shown again as
    /// it changed: what a streamed word costs.
    public private(set) var measured = 0, shownAgain = 0
    /// What makes its rows' views, and takes back the ones out of sight.
    public let views: RowViews

    private struct Placed {
        let view: UIView, top: NSLayoutConstraint
    }

    /// What the heights were measured for: a width of the column at a size of the text.
    private struct Fit: Equatable {
        var width = 0.0, size = UIContentSizeCategory.unspecified
    }

    private let page = UIView()
    private let column = UILayoutGuide()
    private let tall: NSLayoutConstraint
    private var jumpFoot = NSLayoutConstraint()
    private var model: [ChatModel.Row] = []
    private var heights = ConversationHeights()
    private var live: [Int: Placed] = [:]
    private var under: [Placed] = []
    private var fit = Fit()
    private var holding: Int?
    private var settling = false
    private var held = false
    /// The room the bars and the keyboard left at the last layout.
    private var insets = UIEdgeInsets.zero

    public init(views: RowViews, type: TouchType) {
        self.views = views
        jump = TouchButton(ChatWords.jump, .secondary, size: .small, icon: .down, type: type)
        tall = page.heightAnchor.constraint(equalToConstant: 0)
        super.init(frame: .zero)
        jumpFoot = jump.bottomAnchor.constraint(equalTo: bottomAnchor)
        translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        scroll.topEdgeEffect.style = .hard
        scroll.delegate = self
        addSubview(scroll)
        scroll.fill(self)
        page.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(page)
        page.addLayoutGuide(column)
        let content = scroll.contentLayoutGuide
        let whole = column.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -2 * ChatColumn.narrowMargin)
        whole.priority = UILayoutPriority(UILayoutPriority.required.rawValue - 1)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: content.topAnchor), page.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            page.leadingAnchor.constraint(equalTo: content.leadingAnchor), page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tall, page.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            column.centerXAnchor.constraint(equalTo: page.centerXAnchor), column.widthAnchor.constraint(lessThanOrEqualToConstant: Look.readableWidth), whole,
        ])
        jump.addAction(UIAction { [unowned self] _ in follow() }, for: .touchUpInside)
        addSubview(raised)
        addSubview(jump)
        raised.fill(jump)
        offer(false)
        NSLayoutConstraint.activate([jump.centerXAnchor.constraint(equalTo: centerXAnchor), jumpFoot])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (transcript: Transcript, _) in transcript.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Transcript is made in code")
    }

    /// The views it holds, top to bottom: the rows in sight and a screen each side, then its foot.
    public var rows: [UIView] {
        live.sorted { $0.key < $1.key }.map(\.value.view) + under.map(\.view)
    }

    /// The view of the conversation's row `index`, while it is near what is in sight.
    public func view(of index: Int) -> UIView? {
        live[index]?.view
    }

    /// Shows `rows`, the conversation's own from its first: those come since it last showed are
    /// heights until they are near what is in sight, and of those it showed only the ones at
    /// `changed` are looked at, each shown again in the view it has. The row at `holding` takes no
    /// room: the open call the working line speaks for. `foot` stands under the rows.
    public func show(_ rows: [ChatModel.Row], changed: Set<Int> = [], holding: Int? = nil, foot: [UIView] = []) {
        if rows.count < heights.count { forget() }
        model = rows
        self.holding = holding
        for index in changed where index < heights.count {
            heights.forget(index, listed: rows[index].kind.listed)
            guard let had = live[index] else { continue }
            shownAgain += 1
            let view = views.view(of: rows[index], in: had.view)
            if view !== had.view {
                live[index] = place(view)
                retire(had.view)
            }
        }
        keep(foot)
        setNeedsLayout()
    }

    /// Row `index` is as tall as its view lays out now: a card the person opened a fold of, or
    /// chose Other on. What they read stays where it is.
    public func remeasure(_ index: Int) {
        guard index < heights.count, model.indices.contains(index) else { return }
        heights.forget(index, listed: model[index].kind.listed)
        setNeedsLayout()
    }

    /// In a window, its rows are laid out for the room it has there: out of one a paragraph
    /// measures a line tall, and nothing measured then would be measured again.
    override public func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    /// Another conversation's rows: nothing of the one before is kept.
    private func forget() {
        live.keys.forEach(release)
        heights = ConversationHeights()
    }

    /// Back to the newest line, and following it again, whatever flick was still carrying it.
    public func follow() {
        scroll.setContentOffset(scroll.contentOffset, animated: false)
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
        max(top, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
    }

    /// Where the scroll stands when its first line is in sight.
    private var top: Double {
        -scroll.adjustedContentInset.top
    }

    /// Whether each layout ends at the foot: it follows, and neither a finger nor a flick of the
    /// person's is moving it.
    private var following: Bool {
        pinned && !held && !scroll.isDecelerating
    }

    /// How many times at most one layout measures and stands its rows again: each time only rows
    /// never measured are, so it ends sooner unless the estimates are far out.
    private static let passes = 4
    /// The least the row the person reads must have moved for the scroll to go after it: under
    /// it nothing was measured above, and a pull past either end is the finger's alone.
    private static let shift = 0.5

    /// Rows come since the last layout are estimated, and every row anew when the column's width
    /// or the text's size changed. The rows near what is in sight get their views and are measured
    /// where they never were, or changed; every row then stands where the heights say. While it
    /// follows, the layout ends at the foot: rows that came or grew are in sight. Else the first
    /// row in sight stays where it was, whatever was measured above it. What the layout itself
    /// moves is no scroll of the person's.
    override public func layoutSubviews() {
        super.layoutSubviews()
        settling = true
        defer { settling = false }
        scroll.layoutIfNeeded()
        let now = Fit(width: column.layoutFrame.width, size: traitCollection.preferredContentSizeCategory)
        guard window != nil, now.width > 0 else { return }
        jumpFoot.constant = -(scroll.adjustedContentInset.bottom + Look.Space.l)
        let reading = following ? nil : heights.anchor(at: scroll.contentOffset.y - top - Look.Space.l)
        if now != fit {
            fit = now
            heights = ConversationHeights()
        }
        let scale = UIFontMetrics.default.scaledValue(for: 1, compatibleWith: traitCollection)
        for row in model.dropFirst(heights.count) {
            heights.append(row.estimate(width: fit.width, scale: scale), listed: row.kind.listed)
        }
        heights.held = holding
        var passes = 0
        repeat {
            stand(reading)
            passes += 1
        } while realize() && passes < Self.passes
        stand(reading)
        insets = scroll.adjustedContentInset
    }

    /// Every row with a view where the heights now say, the foot under them, and the scroll at
    /// the foot while it follows, else where `reading`'s row, the one under the bar's lower edge
    /// when the layout began, is under it still.
    private func stand(_ reading: ConversationHeights.Anchor?) {
        heights.sum()
        for (index, row) in live {
            row.top.constant = Look.Space.l + heights.tops[index]
        }
        page.layoutIfNeeded()
        var y = Look.Space.l + heights.height
        for line in under {
            y += y > Look.Space.l ? ConversationMeasure.gap : 0
            line.top.constant = y
            y += line.view.bounds.height
        }
        tall.constant = y + Look.Space.l
        scroll.layoutIfNeeded()
        if following {
            scroll.contentOffset.y = foot
        } else if let reading, let place = heights.place(of: reading).map({ top + Look.Space.l + $0 }), abs(place - scroll.contentOffset.y) >= Self.shift {
            scroll.contentOffset.y = min(max(top, place), foot)
        }
    }

    /// The rows a screen above and below what is in sight have views; the rest give theirs back.
    /// A row whose view is new, or which is to be measured, is as tall as its view lays out.
    /// Whether any was measured: the rows may stand elsewhere now.
    private func realize() -> Bool {
        let shown = scroll.bounds, reach = shown.height
        let wanted = following ? heights.rowsFromTheEnd(covering: shown.height + reach) : heights.rows(from: shown.minY - reach - Look.Space.l, to: shown.maxY + reach - Look.Space.l)
        for (index, row) in live where (!wanted.contains(index) || index == heights.held) && !views.keeps(row.view) {
            release(index)
        }
        var fresh: [Int] = []
        for index in wanted where index != heights.held {
            if live[index] == nil { live[index] = place(views.view(of: model[index])) } else if !heights.unmeasured(index) { continue }
            fresh.append(index)
        }
        guard !fresh.isEmpty else { return false }
        page.layoutIfNeeded()
        for index in fresh {
            heights.measure(index, as: Double(live[index]?.view.bounds.height ?? 0))
        }
        measured += fresh.count
        return true
    }

    /// `view` in the column, as tall as what it shows; where it stands is the layout's to say.
    private func place(_ view: UIView) -> Placed {
        page.addSubview(view)
        let placed = Placed(view: view, top: view.topAnchor.constraint(equalTo: page.topAnchor))
        NSLayoutConstraint.activate([placed.top, view.leadingAnchor.constraint(equalTo: column.leadingAnchor), view.trailingAnchor.constraint(equalTo: column.trailingAnchor)])
        return placed
    }

    private func release(_ index: Int) {
        live.removeValue(forKey: index).map { retire($0.view) }
    }

    /// `view` leaves the page, its row already without it or with another: a card that goes
    /// holding the keys lets them go, the keyboard's going lays the page out there and then, and
    /// a row found with no view at that moment would be given a second one.
    private func retire(_ view: UIView) {
        view.removeFromSuperview()
        views.give(view)
    }

    /// `lines` are the foot: one it holds already keeps its place in the page.
    private func keep(_ lines: [UIView]) {
        for line in under where !lines.contains(where: { $0 === line.view }) {
            line.view.removeFromSuperview()
        }
        under = lines.map { view in under.first { $0.view === view } ?? place(view) }
    }

    /// A scroll the system makes as the bars or the keyboard change the room is laid out again,
    /// not followed. Any other scroll is the person's: a drag, a flick, a tap on the status bar.
    /// It follows while that leaves them at the foot, and always while every row is in sight; the
    /// rows that came near are given their views.
    public func scrollViewDidScroll(_ scroll: UIScrollView) {
        guard !settling else { return }
        if scroll.adjustedContentInset == insets { settle() }
        setNeedsLayout()
    }

    /// The bars or the keyboard changed the room: the newest line stays above them while it
    /// follows, and Jump to Latest above them.
    public func scrollViewDidChangeAdjustedContentInset(_: UIScrollView) {
        setNeedsLayout()
    }

    /// A finger on it: from here to its lift, a reply that streams moves nothing under it, however
    /// slowly it drags and however far past the foot it pulls.
    public func scrollViewWillBeginDragging(_: UIScrollView) {
        held = true
    }

    /// The finger lifted: it follows again if that left the person at the foot.
    public func scrollViewDidEndDragging(_: UIScrollView, willDecelerate _: Bool) {
        held = false
        settle()
    }

    /// The flick ran out: it follows again if that left the person at the foot.
    public func scrollViewDidEndDecelerating(_: UIScrollView) {
        settle()
        setNeedsLayout()
    }

    private func settle() {
        let fits = scroll.contentSize.height + insets.top + insets.bottom <= scroll.bounds.height
        pinned = fits || scroll.contentOffset.y >= foot - Look.Space.s
        offer(!pinned)
    }
}
