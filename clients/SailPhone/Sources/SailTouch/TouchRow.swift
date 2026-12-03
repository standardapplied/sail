import SailDesign
import UIKit

/// The one row: what leads it (a project's letter tile, a disclosure's chevron, or nothing), its
/// name, a detail line under the name, words at its end, and a chevron when a tap goes somewhere.
/// As tall as a finger needs, and taller when the person's text size asks for it: a name wraps and
/// is never cut. Pressed it takes the pressed fill; nothing is filled at rest.
@MainActor
public final class TouchRow: UIControl {
    public nonisolated static let style = RowStyle.touch

    public enum Lead: Equatable, Sendable {
        case none
        /// A disclosure's chevron, turned down while open.
        case disclosure(open: Bool)
        /// The row waits for the person: the state mark in the accent, its soft ring round it.
        case needsYou
        /// Work is under way in it: the spinner.
        case working
    }

    public struct Content: Equatable, Sendable {
        public var name: String
        /// The name at full weight: a group's own row.
        public var strong = false
        public var lead = Lead.none
        /// A project's letter, in its tile.
        public var letter: String?
        public var detail: String?
        /// Words at the row's end: a count, a state.
        public var end: String?
        /// The end's words are a machine's own (a harness's name for a mode): in the code face
        /// and the tertiary ink, as the Mac's menu row sets them.
        public var endIsCode = false
        /// A tap goes somewhere: the chevron at its end.
        public var opens = false
        /// It is the one chosen: an ink check at its end.
        public var checked = false
        /// One level in: under the row that discloses it.
        public var nested = false

        public init(name: String) {
            self.name = name
        }
    }

    public let content: Content
    private let press = UIView()
    private var name: UILabel?

    /// Whether its name is drawn in less room than its words need: cut. A name wraps, so it never is.
    public var cutsItsName: Bool {
        guard let name else { return true }
        return name.sizeThatFits(CGSize(width: name.bounds.width, height: .greatestFiniteMagnitude)).height > name.bounds.height + Look.hairline
    }

    public init(_ content: Content, type: TouchType, tapped: (@MainActor () -> Void)? = nil) {
        self.content = content
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isEnabled = tapped != nil
        if let tapped { addAction(UIAction { _ in tapped() }, for: .touchUpInside) }
        press.isUserInteractionEnabled = false
        press.backgroundColor = .ink { $0.fillPressed }
        press.isHidden = true
        addSubview(press)
        press.fill(self)

        let line = UIStackView()
        line.spacing = Look.Space.m
        line.alignment = .center
        line.isUserInteractionEnabled = false
        switch content.lead {
        case .none: break
        case let .disclosure(open):
            let chevron = Icon(.right, side: RowStyle.disclosure)
            chevron.turned = open
            line.addArrangedSubview(chevron)
        case .needsYou: line.addArrangedSubview(NeedsYouMark())
        case .working: line.addArrangedSubview(Spinner())
        }
        if let letter = content.letter { line.addArrangedSubview(Self.tile(letter, type: type)) }
        let name = type.words(content.name, content.strong ? .body.weighted(.semibold) : .body) { $0.text }
        self.name = name
        let words = UIStackView(arrangedSubviews: [name])
        words.axis = .vertical
        words.spacing = Look.hairline
        if let detail = content.detail { words.addArrangedSubview(type.words(detail, .small) { $0.textSecondary }) }
        line.addArrangedSubview(words)
        if let end = content.end {
            let said = content.endIsCode ? type.code(end) { $0.textTertiary } : type.words(end, .small) { $0.textSecondary }
            said.setContentHuggingPriority(.required, for: .horizontal)
            said.setContentCompressionResistancePriority(.required, for: .horizontal)
            line.addArrangedSubview(said)
        }
        if content.checked { line.addArrangedSubview(Icon(.check, side: ButtonSize.mark) { $0.text }) }
        if content.opens { line.addArrangedSubview(Icon(.right, side: RowStyle.disclosure) { $0.textTertiary }) }
        addSubview(line)
        line.translatesAutoresizingMaskIntoConstraints = false
        let leading = Self.style.leading + (content.nested ? RowStyle.disclosure + Look.Space.m : 0)
        let least = content.detail == nil ? Look.touchTarget : Self.style.height
        let snug = heightAnchor.constraint(equalToConstant: least)
        /// Just under the words' own resistance to being cut: larger text makes it taller.
        snug.priority = UILayoutPriority(UILayoutPriority.defaultHigh.rawValue - 1)
        NSLayoutConstraint.activate([
            snug, heightAnchor.constraint(greaterThanOrEqualToConstant: least),
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leading),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.style.trailing),
            line.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: Look.Space.s),
            line.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -Look.Space.s),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("TouchRow is made in code")
    }

    override public var isHighlighted: Bool {
        didSet { press.isHidden = !isHighlighted }
    }

    private static func tile(_ letter: String, type: TouchType) -> UIView {
        let tile = Box(corner: TilePaint.radius)
        tile.edge = { $0.well.edge }
        let mark = UILabel()
        mark.text = letter
        mark.font = type.font(TilePaint.letter)
        mark.textColor = .ink { $0.well.ink }
        mark.textAlignment = .center
        tile.addSubview(mark)
        mark.fill(tile)
        NSLayoutConstraint.activate([tile.widthAnchor.constraint(equalToConstant: TilePaint.side), tile.heightAnchor.constraint(equalToConstant: TilePaint.side)])
        return tile
    }
}
