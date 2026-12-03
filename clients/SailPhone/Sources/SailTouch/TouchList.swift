import SailDesign
import UIKit

/// The one list: groups, each under its eyebrow, of rows in a frame with a hairline between them,
/// or of plain words where a group has something to say and nothing to list. It scrolls, and pulls
/// to refresh when it is given how. On a wide screen it keeps a readable width, centred.
@MainActor
public final class TouchList: UIScrollView {
    public struct Group {
        public var head: String?
        public var rows: [TouchRow]
        /// Said under the head, in place of rows or after them: nothing here, what failed, what is old.
        public var words: [String]

        public init(head: String? = nil, rows: [TouchRow] = [], words: [String] = []) {
            self.head = head
            self.rows = rows
            self.words = words
        }
    }

    private let column = UIStackView()
    private let type: TouchType

    public init(type: TouchType) {
        self.type = type
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        alwaysBounceVertical = true
        column.axis = .vertical
        column.spacing = Look.Space.s
        column.isLayoutMarginsRelativeArrangement = true
        column.directionalLayoutMargins = NSDirectionalEdgeInsets(top: Look.Space.s, leading: Look.Space.l, bottom: Look.Space.xxl, trailing: Look.Space.l)
        addSubview(column)
        column.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor), column.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor),
            contentLayoutGuide.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor),
        ])
        column.keepReadable(in: contentLayoutGuide)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("TouchList is made in code")
    }

    /// Asked when the person pulls the list down; the list springs back once it returns.
    public var onRefresh: (@MainActor () async -> Void)? {
        didSet {
            guard onRefresh != nil, refreshControl == nil else { return }
            let control = UIRefreshControl()
            control.tintColor = .ink { $0.textTertiary }
            control.addAction(UIAction { [unowned self] _ in refresh() }, for: .valueChanged)
            refreshControl = control
        }
    }

    /// The refresh a pull began, or the last one: what a drive awaits.
    public private(set) var refreshing: Task<Void, Never>?

    public func refresh() {
        refreshing = Task { [weak self] in
            await self?.onRefresh?()
            self?.refreshControl?.endRefreshing()
        }
    }

    public private(set) var groups: [Group] = []

    /// How tall everything it lists is in `width`, whether or not it has been laid out there.
    public func height(in width: Double) -> Double {
        Double(column.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height)
    }

    public func show(_ groups: [Group]) {
        self.groups = groups
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for group in groups {
            if let head = group.head {
                let eyebrow = type.eyebrow(head)
                column.addArrangedSubview(eyebrow)
                column.setCustomSpacing(Look.Space.s, after: eyebrow)
            }
            if !group.rows.isEmpty { column.addArrangedSubview(Self.frame(group.rows)) }
            for words in group.words { column.addArrangedSubview(type.words(words, .small) { $0.textSecondary }) }
            if let last = column.arrangedSubviews.last { column.setCustomSpacing(Look.Space.xxl, after: last) }
        }
    }

    private static func frame(_ rows: [TouchRow]) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let rule = UIView()
                rule.backgroundColor = .ink { $0.gridLine }
                rule.heightAnchor.constraint(equalToConstant: Look.hairline).isActive = true
                stack.addArrangedSubview(rule)
            }
            stack.addArrangedSubview(row)
        }
        let box = Box(corner: Look.Corner.panel)
        box.isUserInteractionEnabled = true
        box.fill = { Tint($0.surface) }
        box.edge = { $0.separator }
        box.addSubview(stack)
        stack.fill(box)
        return box
    }
}
