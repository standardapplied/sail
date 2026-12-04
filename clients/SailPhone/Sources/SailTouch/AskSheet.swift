import SailDesign
import UIKit

/// A sheet asking to confirm an action: the question, what it means, the action and Cancel under
/// it where the thumb is. Swiped away it is cancelled. It answers once. Shown by ``TouchSheet``.
@MainActor
public final class AskSheet: UIViewController, PartingSheet {
    public static let cancel = "Cancel"

    public var onGone: @MainActor () -> Void = {}
    public let confirm: TouchButton
    public let cancel: TouchButton
    private let question: UILabel
    private let detail: UILabel
    private var answer: (@MainActor (Bool) -> Void)?

    public init(_ question: String, detail: String, action: String, type: TouchType, answer: @escaping @MainActor (Bool) -> Void) {
        self.question = type.title(question, .title)
        self.detail = type.words(detail, .body) { $0.textSecondary }
        confirm = TouchButton(action, .primary, type: type)
        cancel = TouchButton(Self.cancel, .quiet, type: type)
        self.answer = answer
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("AskSheet is made in code")
    }

    /// Everything it says, a line each, as a drive reads it.
    public var text: [String] {
        [question.text, detail.text, confirm.title, cancel.title].compactMap(\.self)
    }

    override public func viewDidLoad() {
        super.viewDidLoad()
        let column = UIStackView(arrangedSubviews: [question, detail, confirm, cancel])
        column.axis = .vertical
        column.spacing = Look.Space.m
        column.setCustomSpacing(Look.Space.xxl, after: detail)
        column.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(column)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: safe.topAnchor, constant: Look.Space.xxl), column.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: Look.Space.l),
            column.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -Look.Space.l),
        ])
        confirm.addAction(UIAction { [unowned self] _ in give(true) }, for: .touchUpInside)
        cancel.addAction(UIAction { [unowned self] _ in give(false) }, for: .touchUpInside)
    }

    override public func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        give(false)
        onGone()
    }

    private func give(_ confirmed: Bool) {
        guard let answer else { return }
        self.answer = nil
        answer(confirmed)
        if presentingViewController != nil, !isBeingDismissed { dismiss(animated: true) }
    }
}
