import SailDesign
import UIKit

/// The kit's picker as a sheet: a title, then rows to choose among, the one in force with an ink
/// check, and under them what there is to say (why nothing can be chosen now). It rises as tall
/// as what it lists, to the whole screen where that is more, and goes with a swipe down, or once
/// a row is chosen.
@MainActor
public final class PickerSheet: UIViewController, PartingSheet {
    public let list: TouchList
    /// The row at this place was chosen, and the sheet has gone.
    public var onPick: @MainActor (Int) -> Void = { _ in }
    public var onGone: @MainActor () -> Void = {}

    private let heading: UILabel
    private let type: TouchType
    private var rows: [TouchRow.Content] = []
    private var words: [String] = []
    private var offered = true
    private var apart = 0

    public init(title: String, type: TouchType) {
        self.type = type
        heading = type.title(title, .title)
        list = TouchList(type: type)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("PickerSheet is made in code")
    }

    /// Everything it says, a line each, as a drive reads it.
    public var text: [String] {
        [heading.text ?? ""] + list.groups.flatMap { $0.rows.map { [$0.content.name, $0.content.end, $0.content.detail].compactMap { $0 }.joined(separator: " · ") } + $0.words }
    }

    /// `rows` to choose among while `offered`, `words` under them; the last `apart` of them stand
    /// in a frame of their own: what the sheet does, after what it lists.
    public func show(_ rows: [TouchRow.Content], words: [String] = [], offered: Bool = true, apart: Int = 0) {
        guard rows != self.rows || words != self.words || offered != self.offered || apart != self.apart || list.groups.isEmpty else { return }
        (self.rows, self.words, self.offered, self.apart) = (rows, words, offered, apart)
        let made = rows.enumerated().map { index, content -> TouchRow in
            var tapped: (@MainActor () -> Void)?
            if offered { tapped = { [unowned self] in pick(index) } }
            return TouchRow(content, type: type, tapped: tapped)
        }
        let listed = Array(made.dropLast(apart)), acts = Array(made.suffix(apart))
        list.show([TouchList.Group(rows: listed, words: words)] + (acts.isEmpty ? [] : [TouchList.Group(rows: acts)]))
        viewIfLoaded?.setNeedsLayout()
    }

    override public func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        onGone()
    }

    /// The pick is told once the sheet has gone, so what it opens is not put under a sheet on
    /// its way out.
    private func pick(_ index: Int) {
        guard !isBeingDismissed else { return }
        guard presentingViewController != nil else { return onPick(index) }
        dismiss(animated: true) { [onPick] in onPick(index) }
    }

    /// How tall its title and rows are in the width it has, the room over and under them
    /// included: what its sheet rises to. Measured at each layout, from the words themselves, so
    /// it is right before the list has scrolled or drawn anything.
    public private(set) var height = 0.0

    /// As tall as what it lists, and the whole screen where the person's text asks for more.
    override public func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let sheet = sheetPresentationController, view.bounds.width > 0 else { return }
        let width = Double(view.bounds.width), words = CGSize(width: width - 2 * Look.Space.l, height: 0)
        let title = Double(heading.systemLayoutSizeFitting(words, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height)
        let measured = Look.Space.xxl + title + Look.Space.s + list.height(in: width)
        guard measured != height else { return }
        height = measured
        let fitted = UISheetPresentationController.Detent.custom(identifier: Self.fitted) { [weak self] context in
            self.map { min($0.height, context.maximumDetentValue) }
        }
        sheet.animateChanges {
            sheet.detents = [fitted, .large()]
            sheet.invalidateDetents()
        }
    }

    private static let fitted = UISheetPresentationController.Detent.Identifier("fitted")

    override public func viewDidLoad() {
        super.viewDidLoad()
        heading.translatesAutoresizingMaskIntoConstraints = false
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (sheet: PickerSheet, _) in sheet.view.setNeedsLayout() }
        view.addSubview(heading)
        view.addSubview(list)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: safe.topAnchor, constant: Look.Space.xxl), heading.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: Look.Space.l),
            heading.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -Look.Space.l),
            list.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: Look.Space.s), list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: view.trailingAnchor), list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
}
