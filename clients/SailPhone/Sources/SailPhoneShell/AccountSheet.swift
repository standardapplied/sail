import SailAPI
import SailDesign
import SailTouch
import UIKit

/// The account sheet: who is signed in, the control plane, this device, and Sign Out. It says what
/// the kit's flow says of the person; a sign-out the keychain refuses is said under the button.
@MainActor
public final class AccountSheet: UIViewController {
    public static let title = "Account", device = "Device"

    public let signOut: TouchButton
    private let flow: AccountFlow
    private let on: Device
    private let type: TouchType
    private let list: TouchList
    private let refused: UILabel

    public init(flow: AccountFlow, on device: Device, type: TouchType) {
        self.flow = flow
        on = device
        self.type = type
        list = TouchList(type: type)
        signOut = TouchButton(UserMenuContent.Item.signOut.rawValue, .secondary, type: type)
        refused = type.words("", .small) { Tint($0.error) }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("AccountSheet is made in code")
    }

    public var text: [String] {
        list.groups.flatMap { [$0.head].compactMap { $0 } + $0.rows.map { [$0.content.name, $0.content.detail].compactMap { $0 }.joined(separator: " · ") } } + [refused.text].compactMap { $0 }
    }

    override public func viewDidLoad() {
        super.viewDidLoad()
        let heading = type.title(Self.title, .title)
        let foot = UIStackView(arrangedSubviews: [refused, signOut])
        foot.axis = .vertical
        foot.spacing = Look.Space.m
        for each in [heading, list, foot] {
            each.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(each)
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: safe.topAnchor, constant: Look.Space.xxl), heading.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: Look.Space.l),
            heading.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -Look.Space.l),
            list.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: Look.Space.s), list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: view.trailingAnchor), list.bottomAnchor.constraint(equalTo: foot.topAnchor, constant: -Look.Space.m),
            foot.leadingAnchor.constraint(equalTo: heading.leadingAnchor), foot.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
            foot.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -Look.Space.l),
        ])
        signOut.addAction(UIAction { [unowned self] _ in leave() }, for: .touchUpInside)
        refused.isHidden = true
        let said = flow.menuContent
        var person = TouchRow.Content(name: said.name)
        person.strong = true
        person.detail = said.detail
        var plane = TouchRow.Content(name: flow.standing?.controlPlane.named ?? "")
        plane.detail = said.plane == .connected ? nil : AccountPage.unreachable(at: plane.name, on: on).first
        list.show([
            TouchList.Group(rows: [TouchRow(person, type: type)]), TouchList.Group(head: AccountPage.controlPlane, rows: [TouchRow(plane, type: type)]),
            TouchList.Group(head: Self.device, rows: [TouchRow(TouchRow.Content(name: on.thisAtStart), type: type)]),
        ])
    }

    private func leave() {
        guard let refusal = flow.signOut() else { return UINotificationFeedbackGenerator().notificationOccurred(.success) }
        refused.text = refusal.lines(on: on).joined(separator: " ")
        refused.isHidden = false
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
}
